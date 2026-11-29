#!/usr/bin/env python3
"""Host-wide counting semaphore for the heavy test containers (stdlib only, Linux/macOS).

One slot = one container that runs Wine or Xvfb+GUI (the game server TWGS runs under Wine too). Every launcher of such
containers in this repo goes through this module, so ALL test runs of this user on the host (any worktree, any make
invocation, any JOBS) together never run more than the limit at once.

  python3 tests/lib/slots.py status                  limit, slots in use (pid, label, age), waiters
  tests/lib/with_slots.py N [--label L] -- CMD...    run CMD holding N slots (shell scripts and make recipes)

  from slots import acquire
  with acquire(2, 'live stack'):                     # blocks until 2 slots are free AT ONCE
      ...

Limit: $TWX_MAX_SLOTS, default max(4, cores // 3). State directory: ${TWX_SLOT_DIR:-${XDG_RUNTIME_DIR:-/tmp}/twx-test-slots}
(outside the repo, shared by all worktrees). Everything is an flock(2) lock file, so the kernel releases the slots and
the queue places of a process that dies, even by SIGKILL: there is nothing to clean up.

Algorithm (no deadlock, FIFO, all-or-nothing):
  * a request takes a ticket (number from a counter file, under a short mutex) and creates a queue file w-<ticket>
    that it keeps flock'ed while it waits (a queue file nobody holds belongs to a dead process and is removed);
  * only the request with the lowest live ticket looks at the slots: it tries to flock k of the slot files
    slot-0..slot-(L-1) without blocking; if it gets all k it is done, otherwise it releases what it got and polls again.
    A waiter therefore never holds slots while waiting for others, and later requests cannot overtake it;
  * k > L fails at once with SlotError (it could never be satisfied).
Waiting prints one line to stderr when it starts and one when it ends. A process that already runs under
with_slots (env TWX_SLOTS_HELD=n) is covered by that holder: its own acquire(k <= n) is a no-op.
"""
from __future__ import annotations

import os
import sys
import tempfile
import time
from contextlib import contextmanager

try:
    import fcntl
except ImportError:  # Windows: importable, but no containers to limit there
    fcntl = None

POLL = 0.2


class SlotError(RuntimeError):
    pass


def default_limit() -> int:
    return max(4, (os.cpu_count() or 4) // 3)


def max_slots() -> int:
    v = os.environ.get('TWX_MAX_SLOTS', '').strip()
    if v:
        try:
            n = int(v)
        except ValueError:
            raise SlotError('TWX_MAX_SLOTS=%r is not an integer' % v)
        if n < 1:
            raise SlotError('TWX_MAX_SLOTS must be at least 1 (got %d)' % n)
        return n
    return default_limit()


def slot_dir() -> str:
    d = os.environ.get('TWX_SLOT_DIR')
    cands = [d] if d else [os.path.join(os.environ.get('XDG_RUNTIME_DIR') or '/tmp', 'twx-test-slots'),
                           os.path.join(tempfile.gettempdir(), 'twx-test-slots-%d' % os.getuid())]
    err = None
    for c in cands:
        try:
            os.makedirs(c, mode=0o700, exist_ok=True)
            if os.access(c, os.R_OK | os.W_OK | os.X_OK):
                return c
        except OSError as e:
            err = e
    raise SlotError('no usable slot directory (%s): %s' % (', '.join(cands), err))


def _label(label):
    s = label or os.path.basename(sys.argv[0] or 'python')
    return s.replace('\n', ' ')[:100]


def _ticket(d: str, info: str):
    """New queue place: returns (ticket number, open fd of its flock'ed queue file)."""
    lk = os.open(os.path.join(d, 'ticket.lock'), os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(lk, fcntl.LOCK_EX)
        cnt = os.path.join(d, 'ticket.counter')
        try:
            with open(cnt) as f:
                n = int(f.read().strip() or 0)
        except (OSError, ValueError):
            n = 0
        n += 1
        with open(cnt, 'w') as f:
            f.write(str(n))
        tmp = os.path.join(d, 'tmp-%d-%d' % (os.getpid(), n))
        fd = os.open(tmp, os.O_RDWR | os.O_CREAT | os.O_TRUNC, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        os.pwrite(fd, info.encode(), 0)
        os.replace(tmp, os.path.join(d, 'w-%012d' % n))    # same inode, the lock stays: never visible unlocked
        return n, fd
    finally:
        os.close(lk)                                         # releases the mutex


def _live_queue(d: str):
    """Tickets of the live waiters (dead ones are removed), ascending."""
    out = []
    for name in sorted(os.listdir(d)):
        if not name.startswith('w-'):
            continue
        p = os.path.join(d, name)
        try:
            fd = os.open(p, os.O_RDWR)
        except OSError:
            continue
        try:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                out.append(int(name[2:]))                    # held: alive
            else:
                try:
                    os.unlink(p)                             # nobody holds it: its owner died
                except OSError:
                    pass
        finally:
            os.close(fd)
    return out


def _try_take(d: str, k: int, limit: int, info: str):
    fds = []
    for i in range(limit):
        fd = os.open(os.path.join(d, 'slot-%d' % i), os.O_RDWR | os.O_CREAT, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            os.close(fd)
            continue
        fds.append(fd)
        if len(fds) == k:
            for f in fds:
                os.ftruncate(f, 0)
                os.pwrite(f, info.encode(), 0)
            return fds
    for f in fds:
        os.close(f)
    return None


def _in_use(d: str, limit: int) -> int:
    n = 0
    for i in range(limit):
        p = os.path.join(d, 'slot-%d' % i)
        if not os.path.exists(p):
            continue
        fd = os.open(p, os.O_RDWR)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            n += 1
        finally:
            os.close(fd)
    return n


class Held:
    def __init__(self, fds, k, waited):
        self.fds, self.k, self.waited = fds, k, waited

    def release(self):
        fds, self.fds = self.fds, []
        for fd in fds:
            try:
                os.ftruncate(fd, 0)
            except OSError:
                pass
            os.close(fd)

    def __enter__(self):
        return self

    def __exit__(self, *a):
        self.release()

    def __del__(self):
        try:
            self.release()
        except Exception:      # noqa: BLE001 - interpreter shutdown
            pass


def acquire(k: int = 1, label: str | None = None, quiet: bool = False) -> Held:
    if fcntl is None:
        raise SlotError('test slots need a Unix host (no fcntl here)')
    """Block until k slots are free at once and hold them until release() or the end of the process."""
    if k < 0:
        raise SlotError('cannot acquire %d slots' % k)
    if k == 0:
        return Held([], 0, 0.0)                              # `slots(1 if heavy else 0)`: light containers are not counted
    try:
        held = int(os.environ.get('TWX_SLOTS_HELD', '0'))
    except ValueError:
        held = 0
    if held >= k:
        return Held([], k, 0.0)                              # covered by the with_slots holder above this process
    limit = max_slots()
    if k > limit:
        raise SlotError('this needs %d slots but the machine-wide limit TWX_MAX_SLOTS is %d, so it can never run. '
                        'Raise TWX_MAX_SLOTS (only if the machine can take it) or run a smaller configuration.' % (k, limit))
    d = slot_dir()
    lab = _label(label)
    ticket, qfd = _ticket(d, '%d %s\nx%d\n' % (os.getpid(), lab, k))
    t0 = time.time()
    announced = False
    try:
        while True:
            q = _live_queue(d)
            if not q or q[0] >= ticket:
                fds = _try_take(d, k, limit, '%d %s\nx%d since %d\n' % (os.getpid(), lab, k, int(time.time())))
                if fds:
                    break
            if not announced:
                announced = True
                if not quiet:
                    sys.stderr.write('[slots] waiting for %d slot(s) (limit %d, %d in use, %d queued ahead): %s\n' % (
                        k, limit, _in_use(d, limit), len([t for t in q if t < ticket]), lab))
                    sys.stderr.flush()
            time.sleep(POLL)
    finally:
        try:
            os.unlink(os.path.join(d, 'w-%012d' % ticket))
        except OSError:
            pass
        os.close(qfd)
    waited = time.time() - t0
    if announced and not quiet:
        sys.stderr.write('[slots] got %d slot(s) after waiting %.1fs: %s\n' % (k, waited, lab))
        sys.stderr.flush()
    return Held(fds, k, waited)


@contextmanager
def slots(k: int = 1, label: str | None = None):
    h = acquire(k, label)
    try:
        yield h
    finally:
        h.release()


def status(out=sys.stdout) -> int:
    try:
        limit, d = max_slots(), slot_dir()
    except SlotError as e:
        print('slots: %s' % e, file=out)
        return 2
    rows, used = [], 0
    for i in range(limit):
        p = os.path.join(d, 'slot-%d' % i)
        if not os.path.exists(p):
            continue
        fd = os.open(p, os.O_RDWR)
        try:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                used += 1
                txt = os.pread(fd, 400, 0).decode(errors='replace').split('\n')
                pid, _, lab = (txt[0] if txt else '').partition(' ')
                since = txt[1].rpartition(' ')[2] if len(txt) > 1 else ''
                age = '%ds' % (time.time() - int(since)) if since.isdigit() else '?'
                rows.append('  slot-%-3d pid %-8s held %-7s %s' % (i, pid or '?', age, lab))
        finally:
            os.close(fd)
    print('slot dir : %s' % d, file=out)
    print('limit    : %d  (TWX_MAX_SLOTS; default max(4, cores//3) = %d here)' % (limit, default_limit()), file=out)
    print('in use   : %d' % used, file=out)
    for r in rows:
        print(r, file=out)
    waiters = _live_queue(d)
    print('waiting  : %d' % len(waiters), file=out)
    for t in waiters:
        try:
            with open(os.path.join(d, 'w-%012d' % t)) as f:
                txt = f.read().split('\n')
            pid, _, lab = txt[0].partition(' ')
            print('  #%-5d pid %-8s needs %-3s %s' % (t, pid, txt[1][1:] if len(txt) > 1 else '?', lab), file=out)
        except OSError:
            pass
    return 0


def hold(n: int, label: str) -> int:
    """For shell scripts (tests/lib/slots.sh): acquire n slots, print ACQUIRED, keep them until stdin reaches EOF."""
    try:
        h = acquire(n, label)
    except SlotError as e:
        sys.stderr.write('[slots] %s\n' % e)
        print('FAILED', flush=True)
        return 3
    print('ACQUIRED', flush=True)
    try:
        sys.stdin.read()
    finally:
        h.release()
    return 0


def main(argv):
    if len(argv) >= 2 and argv[1] == 'status':
        return status()
    if len(argv) >= 4 and argv[1] == 'hold' and argv[2].isdigit():
        return hold(int(argv[2]), argv[3])
    sys.stderr.write('usage: slots.py status | hold N LABEL\n(see the module docstring; run commands under a slot with with_slots.py)\n')
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
