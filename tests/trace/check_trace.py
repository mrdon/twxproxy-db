#!/usr/bin/env python3
"""Trace check: run twxpd with --trace against the replay tests' fake game server (tests/gui/fake_server.py)
and assert that the server bytes in the trace are exactly the bytes the fake server sent.

    python3 tests/trace/check_trace.py [--twxpd out/bin/linux-x86_64/twxpd] [--out DIR] [--redact]

How: the fake server (its own handle(), wrapped to record what it sends) sends a banner and echoes ('ECHO:' + data) every chunk it receives. A terminal
connects to twxpd, types a few lines (with NUL, 0xFF and ESC in them), waiting for each echo. The bytes the
fake server sent are recorded as it sends them; the trace's `net.recv` records of
role "server" (hex) must concatenate to exactly that. Also checked: the trace's `net.send` of role
"server" is exactly what the fake server logged as received, every line is JSON, seq strictly increases,
and with trace off no trace file appears. Stdlib only; about 10 seconds.
"""
import argparse
import importlib.util
import threading
import json
import os
import shutil
import socket
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
FAKE = os.path.join(REPO, 'tests', 'gui', 'fake_server.py')
BANNER = b"FAKE GAME SERVER READY\r\n"

spec = importlib.util.spec_from_file_location('fake_server', FAKE)
fake_server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fake_server)


class RecordingConn:
    """the fake server's connection, remembering every byte it sends (the fake server's own handle() runs on it)"""
    def __init__(self, conn, sent):
        self.conn, self.sent = conn, sent

    def sendall(self, data):
        self.sent.append(bytes(data))
        self.conn.sendall(data)

    def __getattr__(self, name):
        return getattr(self.conn, name)


def serve(listener, log, sent):
    conn, _ = listener.accept()
    fake_server.handle(RecordingConn(conn, sent), log)


def free_port():
    s = socket.socket()
    s.bind(('127.0.0.1', 0))
    p = s.getsockname()[1]
    s.close()
    return p


def read_until(sock, want, timeout=8.0):
    """read from the terminal until `want` (bytes) is in what came; returns everything read so far"""
    got = b''
    t0 = time.time()
    sock.settimeout(0.2)
    while want not in got and time.time() - t0 < timeout:
        try:
            d = sock.recv(65536)
            if not d:
                break
            got += d
        except socket.timeout:
            pass
    return got


def wait_for(fn, timeout=8.0):
    t0 = time.time()
    while time.time() - t0 < timeout:
        r = fn()
        if r:
            return r
        time.sleep(0.05)
    return None


DEMO_SCRIPT = '''setTextTrigger 1 :got "ECHO:"
send "hello*"
pause
:got
echo "the demo script saw the echo*"
getInput $x "Type something"
send $x "*"
halt
'''


def run(twxpd, out, trace_on, redact=False, quick=False, demo=False):
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    sport, lport = free_port(), free_port()
    srvlog = os.path.join(out, 'server-received.raw')
    listener = socket.socket()
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(('127.0.0.1', sport))
    listener.listen(5)
    sent = []
    threading.Thread(target=serve, args=(listener, srvlog, sent), daemon=True).start()
    d = os.path.join(out, 'prog')
    os.makedirs(d)
    args = [twxpd, '--dir', d, '--db', 'trace', '--create', '--server-host', '127.0.0.1',
            '--server-port', str(sport), '--listen-port', str(lport), '--sectors', '100']
    if demo:
        os.makedirs(os.path.join(d, 'scripts'))
        open(os.path.join(d, 'scripts', 'demo.ts'), 'w').write(DEMO_SCRIPT)
        args += ['demo.ts']
    if trace_on:
        args += ['--trace', 'trace.jsonl']
    if redact:
        args += ['--trace-redact']
    env = dict(os.environ)
    env.pop('TWXP_TRACE', None)
    env.pop('TWXP_TRACE_REDACT', None)
    err = open(os.path.join(out, 'twxpd.stderr'), 'wb')
    proc = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=open(os.path.join(out, 'twxpd.stdout'), 'wb'),
                            stderr=err, env=env)
    typed = [b'first line\r', b'bytes \x00\xff\x1b[1m end\r', b'last\r'][:1 if quick else 3]
    term = None
    try:
        def try_connect():
            try:
                return socket.create_connection(('127.0.0.1', lport), timeout=1)
            except OSError:
                return None
        term = wait_for(try_connect)
        if term is None:
            raise SystemExit('FAIL: twxpd did not listen on %d' % lport)
        # the proxy connects to the game server when asked: `$` opens the terminal menu, `C` is Connect
        read_until(term, b'terminal menu')
        term.sendall(b'$')
        time.sleep(0.3)
        term.sendall(b'C')
        got = read_until(term, b'FAKE GAME SERVER READY')
        if b'FAKE GAME SERVER READY' not in got:
            raise SystemExit('FAIL: the banner never reached the terminal: %r' % got[-200:])
        seen = 0
        for t in typed:
            term.sendall(t)

            def new_log():
                try:
                    return os.path.getsize(srvlog) > seen
                except OSError:
                    return False
            if wait_for(new_log) is None:
                raise SystemExit('FAIL: the fake server got nothing for %r' % t)
            time.sleep(0.3)
            seen = os.path.getsize(srvlog)
            read_until(term, b'ECHO:', 1.0)
        time.sleep(0.3)
    finally:
        if term:
            term.close()
        time.sleep(0.3)
        proc.terminate()
        try:
            proc.wait(5)
        except subprocess.TimeoutExpired:
            proc.kill()
        listener.close()
    return d, srvlog, b''.join(sent)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--twxpd', default=os.path.join(REPO, 'out/bin/linux-x86_64/twxpd'))
    ap.add_argument('--out', default=os.path.join(REPO, 'out', 'trace-check'))
    ap.add_argument('--redact', action='store_true')
    ap.add_argument('--demo', action='store_true', help='also start a small script (for a sample trace)')
    ap.add_argument('--keep', help='copy the trace file here')
    a = ap.parse_args()
    fails = []

    # trace off: no trace file anywhere
    d, _, _ = run(a.twxpd, a.out + '-off', False, quick=True)
    stray = [f for r, _, fs in os.walk(d) for f in fs if f.endswith('.jsonl')]
    if stray:
        fails.append('trace off created files: %r' % stray)

    # trace on
    d, srvlog, sent = run(a.twxpd, a.out + '-on', True, a.redact, demo=a.demo)
    tfile = os.path.join(d, 'trace.jsonl')
    if not os.path.exists(tfile):
        raise SystemExit('FAIL: no trace file at %s' % tfile)
    if a.keep:
        os.makedirs(os.path.dirname(os.path.abspath(a.keep)), exist_ok=True)
        shutil.copy(tfile, a.keep)
    recs = []
    last = 0
    for n, line in enumerate(open(tfile, 'rb').read().split(b'\n')[:-1], 1):
        try:
            r = json.loads(line.decode('utf-8'))
        except Exception as e:
            fails.append('line %d is not JSON (%s): %r' % (n, e, line[:100]))
            continue
        if r['seq'] <= last:
            fails.append('seq not increasing at line %d' % n)
        last = r['seq']
        recs.append(r)
    got = b''.join(bytes.fromhex(r['hex']) for r in recs if r['ev'] == 'net.recv' and r.get('role') == 'server')
    if got != sent:
        fails.append('server bytes in the trace differ from what the fake server sent:\n  sent %r\n  trace %r' % (sent, got))
    tosrv = b''.join(bytes.fromhex(r['hex']) for r in recs if r['ev'] == 'net.send' and r.get('role') == 'server')
    srv_got = open(srvlog, 'rb').read()
    if tosrv != srv_got:
        fails.append('bytes sent to the server in the trace differ from what it logged:\n  server %r\n  trace %r' % (srv_got, tosrv))
    evs = {r['ev'] for r in recs}
    for need in ('start', 'settings', 'net.listen', 'net.accept', 'net.open', 'net.event', 'db.opened', 'exit'):
        if need not in evs:
            fails.append('no %s record (have: %s)' % (need, sorted(evs)))
    print('records: %d, server bytes: %d (%d chunks), sent to server: %d' % (
        len(recs), len(got), sum(1 for r in recs if r['ev'] == 'net.recv' and r.get('role') == 'server'), len(tosrv)))
    if fails:
        for f in fails:
            print('FAIL:', f)
        return 1
    print('trace check OK')
    return 0


if __name__ == '__main__':
    sys.exit(main())
