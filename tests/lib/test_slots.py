"""Unit tests of the host-wide slot limiter (tests/lib/slots.py, with_slots.py). Pure Python, about 10 s.

Run: python3 -m unittest discover -s tests/lib      (part of `make -f build.mk check`, i.e. of `make test`)
Every test uses its own TWX_SLOT_DIR in a temp directory, so it never touches or waits for the real slots.
"""
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
try:
    import slots  # noqa: E402
except ImportError:      # no fcntl (Windows runner): the limiter is for the Linux docker hosts
    raise unittest.SkipTest('SKIPPED: slots.py needs fcntl (not available on this OS)')

PY = sys.executable

# child: acquire K slots, report on stdout, hold until a line arrives on stdin (or HOLD seconds)
HOLDER = r'''
import sys, time
sys.path.insert(0, %r)
import slots
k = int(sys.argv[1]); hold = float(sys.argv[2]); tag = sys.argv[3]
h = slots.acquire(k, tag, quiet=True)
sys.stdout.write("GOT %%s %%.3f\n" %% (tag, time.time())); sys.stdout.flush()
if hold < 0:
    sys.stdin.readline()
else:
    time.sleep(hold)
sys.stdout.write("DONE %%s %%.3f\n" %% (tag, time.time())); sys.stdout.flush()
''' % HERE


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix='twx-slots-test-')
        self.env = dict(os.environ, TWX_SLOT_DIR=self.dir, TWX_MAX_SLOTS='4')
        self.env.pop('TWX_SLOTS_HELD', None)
        self.procs = []
        self._old = {k: os.environ.get(k) for k in ('TWX_SLOT_DIR', 'TWX_MAX_SLOTS', 'TWX_SLOTS_HELD')}
        os.environ.update(TWX_SLOT_DIR=self.dir, TWX_MAX_SLOTS='4')
        os.environ.pop('TWX_SLOTS_HELD', None)

    def tearDown(self):
        for p in self.procs:
            if p.poll() is None:
                p.kill()
            p.wait()
            for f in (p.stdin, p.stdout):
                if f:
                    f.close()
        for k, v in self._old.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        shutil.rmtree(self.dir, ignore_errors=True)

    def holder(self, k, hold, tag, limit=None):
        env = dict(self.env)
        if limit:
            env['TWX_MAX_SLOTS'] = str(limit)
        p = subprocess.Popen([PY, '-c', HOLDER, str(k), str(hold), tag], env=env, text=True,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.procs.append(p)
        return p

    def line(self, p, prefix, timeout=15):
        t0 = time.time()
        while time.time() - t0 < timeout:
            ln = p.stdout.readline()
            if ln.startswith(prefix):
                return ln.split()
            if not ln:
                break
        self.fail('no %r line from the child' % prefix)

    def in_use(self):
        return slots._in_use(self.dir, 4)


class TestLimiter(Base):
    def test_never_more_than_n(self):
        ps = [self.holder(1, 0.4, 'h%d' % i) for i in range(7)]       # N+3 acquirers, N=4
        spans = []
        for p in ps:
            got = float(self.line(p, 'GOT')[2])
            done = float(self.line(p, 'DONE')[2])
            spans.append((got, done))
        events = sorted([(s, 1) for s, _ in spans] + [(e, -1) for _, e in spans], key=lambda x: (x[0], x[1]))
        cur = peak = 0
        for _, d in events:
            cur += d
            peak = max(peak, cur)
        self.assertLessEqual(peak, 4)
        self.assertEqual(peak, 4, 'the first four should have run together')

    def test_k_slots_atomic_and_fifo_behind_a_wide_request(self):
        a = self.holder(3, -1, 'a')                    # holds 3 of 4
        self.line(a, 'GOT')
        b = self.holder(2, 0.2, 'b')                   # needs 2: only 1 free -> waits, and must hold nothing meanwhile
        time.sleep(0.6)
        c = self.holder(1, 0.2, 'c')                   # 1 IS free, but b is ahead: c must not overtake b
        time.sleep(0.8)
        self.assertEqual(self.in_use(), 3, 'a waiting request must not hold part of its slots')
        self.assertIsNone(b.poll())
        a.stdin.write('go\n')
        a.stdin.flush()
        tb = float(self.line(b, 'GOT')[2])
        tc = float(self.line(c, 'GOT')[2])
        self.assertLessEqual(tb, tc)   # GOT times have 1 ms resolution

    def test_fifo(self):
        first = self.holder(4, -1, 'first')
        self.line(first, 'GOT')
        ws = []
        for i in range(5):
            ws.append(self.holder(4, 0.1, 'w%d' % i))
            time.sleep(0.4)
        first.stdin.write('go\n')
        first.stdin.flush()
        times = [float(self.line(w, 'GOT')[2]) for w in ws]
        self.assertEqual(times, sorted(times))

    def test_sigkill_of_holder_frees_slots(self):
        a = self.holder(4, -1, 'victim')
        self.line(a, 'GOT')
        self.assertEqual(self.in_use(), 4)
        b = self.holder(2, 0.1, 'waiter')
        time.sleep(0.5)
        self.assertIsNone(b.poll())
        a.send_signal(signal.SIGKILL)
        a.wait()
        t0 = time.time()
        self.line(b, 'GOT')
        self.assertLess(time.time() - t0, 5)

    def test_sigkill_of_a_waiter_does_not_block_the_queue(self):
        a = self.holder(4, -1, 'a')
        self.line(a, 'GOT')
        dead = self.holder(1, 0.1, 'dead')
        time.sleep(0.4)
        live = self.holder(1, 0.1, 'live')
        time.sleep(0.4)
        dead.send_signal(signal.SIGKILL)
        dead.wait()
        a.stdin.write('go\n')
        a.stdin.flush()
        self.line(live, 'GOT')

    def test_more_than_limit_fails_clearly(self):
        with self.assertRaises(slots.SlotError) as cm:
            slots.acquire(5, 'too big')
        self.assertIn('TWX_MAX_SLOTS is 4', str(cm.exception))
        r = subprocess.run([PY, os.path.join(HERE, 'with_slots.py'), '5', '--', 'true'], env=self.env,
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 3)
        self.assertIn('needs 5 slots', r.stderr)

    def test_wait_messages(self):
        a = self.holder(4, 0.8, 'a')
        self.line(a, 'GOT')
        r = subprocess.run([PY, os.path.join(HERE, 'with_slots.py'), '1', '--label', 'msgtest', '--', 'true'], env=self.env,
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 0)
        lines = r.stderr.strip().splitlines()
        self.assertEqual(len(lines), 2, r.stderr)
        self.assertIn('waiting for 1 slot', lines[0])
        self.assertRegex(lines[1], r'got 1 slot\(s\) after waiting \d+\.\ds')

    def test_no_message_without_wait(self):
        r = subprocess.run([PY, os.path.join(HERE, 'with_slots.py'), '1', '--', 'true'], env=self.env, capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stderr), (0, ''))


class TestWithSlots(Base):
    def test_exit_status_and_env(self):
        w = os.path.join(HERE, 'with_slots.py')
        r = subprocess.run([PY, w, '2', '--', 'sh', '-c', 'echo $TWX_SLOTS_HELD; exit 7'], env=self.env, capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stdout.strip()), (7, '2'))
        self.assertEqual(self.in_use(), 0, 'released after the command')

    def test_nested_request_is_covered(self):
        w = os.path.join(HERE, 'with_slots.py')
        inner = 'import sys; sys.path.insert(0, %r); import slots; slots.acquire(2, "inner"); print("ok")' % HERE
        r = subprocess.run([PY, w, '4', '--', PY, '-c', inner], env=self.env, capture_output=True, text=True, timeout=20)
        self.assertEqual((r.returncode, r.stdout.strip(), r.stderr), (0, 'ok', ''))

    def test_killing_the_wrapper_frees_the_slots(self):
        p = subprocess.Popen([PY, os.path.join(HERE, 'with_slots.py'), '3', '--', 'sleep', '60'], env=self.env)
        self.procs.append(p)
        for _ in range(50):
            if self.in_use() == 3:
                break
            time.sleep(0.1)
        self.assertEqual(self.in_use(), 3)
        p.send_signal(signal.SIGKILL)
        p.wait()
        time.sleep(0.3)
        self.assertEqual(self.in_use(), 0)

    def test_status(self):
        a = self.holder(2, -1, 'statuslabel')
        self.line(a, 'GOT')
        r = subprocess.run([PY, os.path.join(HERE, 'slots.py'), 'status'], env=self.env, capture_output=True, text=True)
        self.assertIn('limit    : 4', r.stdout)
        self.assertIn('in use   : 2', r.stdout)
        self.assertIn('statuslabel', r.stdout)
        self.assertIn('pid %d' % a.pid, r.stdout)


if __name__ == '__main__':
    unittest.main()
