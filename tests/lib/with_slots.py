#!/usr/bin/env python3
"""with_slots.py N [--label TEXT] -- CMD [ARGS...]

Wait until N host-wide test slots are free (see tests/lib/slots.py), run CMD while holding them, release them when it
ends. The exit status is CMD's (128+signal if it was killed by one). SIGINT/SIGTERM/SIGHUP are forwarded to CMD; if this
wrapper itself dies (even SIGKILL) CMD gets SIGTERM (Linux) and the kernel frees the slots.
CMD runs with TWX_SLOTS_HELD=N, so a launcher it starts that asks for <= N slots does not queue a second time.
Any timeout the caller puts around CMD must be inside this wrapper (i.e. in CMD), so that it starts after the wait.
"""
import os
import signal
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import slots  # noqa: E402


def _pdeathsig():
    try:
        import ctypes
        ctypes.CDLL(None, use_errno=True).prctl(1, signal.SIGTERM)    # PR_SET_PDEATHSIG
    except Exception:      # noqa: BLE001 - not Linux
        pass


def main(argv):
    a = argv[1:]
    if '--' not in a or not a or not a[0].isdigit():
        sys.stderr.write(__doc__)
        return 2
    n = int(a[0])
    label = None
    rest = a[1:a.index('--')]
    if rest[:1] == ['--label'] and len(rest) == 2:
        label = rest[1]
    elif rest:
        sys.stderr.write(__doc__)
        return 2
    cmd = a[a.index('--') + 1:]
    if not cmd:
        sys.stderr.write(__doc__)
        return 2
    if label is None:
        label = ' '.join(cmd)[:80]
    try:
        held = slots.acquire(n, label)
    except slots.SlotError as e:
        sys.stderr.write('[slots] %s\n' % e)
        return 3
    env = dict(os.environ, TWX_SLOTS_HELD=str(max(n, int(os.environ.get('TWX_SLOTS_HELD') or 0))))
    try:
        p = subprocess.Popen(cmd, env=env, preexec_fn=_pdeathsig)
    except OSError as e:
        sys.stderr.write('[slots] cannot run %s: %s\n' % (cmd[0], e))
        held.release()
        return 127
    for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(s, lambda sig, _f: p.poll() is None and p.send_signal(sig))
    while True:
        try:
            rc = p.wait()
            break
        except KeyboardInterrupt:
            continue
    held.release()
    return 128 - rc if rc < 0 else rc


if __name__ == '__main__':
    sys.exit(main(sys.argv))
