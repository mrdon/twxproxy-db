#!/usr/bin/env python3
"""Replay runs through the PORT (twxpd) and byte comparison with the oracle's expected output.

Implements the port side of the contract in README.md ("Contract for the port run") without the
shared compose lab: each replay runs in ONE throwaway container (`docker run --rm`, name prefix
`twxp2-`, no compose project, no docker network), so it never collides with the oracle lab:

    drive.py (terminal)  --10.77.0.10:2300-->  twxpd  --gameserver:23-->  fake_server.py
         all three in the same container; 10.77.0.10 is an alias on `lo` (CAP_NET_ADMIN), so the
         proxy sees the terminal coming from 10.77.0.10 exactly as in the lab, and `gameserver`
         is that address in /etc/hosts (--add-host).

Per replay: fresh program directory (empty data/ and logs/, scripts staged under their base name),
twxpd started with TWXP_FAKE_NOW (+ TWXP_TEST_MODE=1, the opt-in) and the oracle provisioning's settings (database `test`, 1000
sectors, gameserver:23, listen 2300, accept external, "172.* 10.* 192.168.*"), the recorded terminal
session driven by drive.py, data/ and logs/ copied while the proxy still runs (write-through), then
SIGTERM. Outputs land in RUN/ with the oracle run's names (term.recv.raw, p2s.raw,
oracle-data/data/test.xdb, oracle-data/logs/*.log, script-list.txt, var-dump.txt).

  port_lab.py run [--target linux|win64] [--fixtures DIR | --dryrun-rec DIR --expected-run SESSION=RUNDIR ...]
                  [--clock 'YYYY-MM-DD HH:MM:SS'] [--out DIR] [SESSION...]

Exit status 0 only if every compared file of every session is byte-identical to the expected one.
Nothing is masked; expected files are never written.
"""
from __future__ import annotations

import argparse
import glob
import json
import os
import shutil
import signal
import socket
import struct
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(HERE))

ALIAS_IP = '10.77.0.10'
LISTEN_PORT = 2300
DEFAULT_CLOCK = '2026-03-14 12:00:00'
EXTERNAL = '172.* 10.* 192.168.*'
COMPARED = ['term.recv.raw', 'p2s.raw', 'test.xdb', 'proxy.log', 'script-list.txt', 'var-dump.txt']
# expected-file name -> where a run leaves it (as sessions.EXPECTED)
RUN_PATH = {
    'term.recv.raw': 'term.recv.raw',
    'p2s.raw': 'p2s.raw',
    'test.xdb': 'oracle-data/data/test.xdb',
    'proxy.log': 'oracle-data/logs/*.log',
    'script-list.txt': 'script-list.txt',
    'var-dump.txt': 'var-dump.txt',
}
IMAGES = {'linux': 'twx/toolchain', 'win64': 'twx/wine-base'}


# ----------------------------------------------------------------------------- inside the container

def add_alias(ip):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    def req(name, addr):
        return struct.pack('16sH2s4s8s', name, socket.AF_INET, b'\0\0', socket.inet_aton(addr), b'\0' * 8)
    import fcntl
    fcntl.ioctl(s, 0x8916, req(b'lo:7', ip))                   # SIOCSIFADDR
    fcntl.ioctl(s, 0x891c, req(b'lo:7', '255.255.255.255'))    # SIOCSIFNETMASK


def listening(port):
    """True when a socket LISTENs on `port` (read from /proc, never by connecting: a probe
    connection would be a terminal client and change the proxy's state)."""
    want = ':%04X' % port
    for f in ('/proc/net/tcp', '/proc/net/tcp6'):
        try:
            for line in open(f).read().splitlines()[1:]:
                p = line.split()
                if p[1].endswith(want) and p[3] == '0A':
                    return True
        except OSError:
            pass
    return False


def inner(a):
    out = Path(a.out)
    prog = out / 'prog'
    out.mkdir(parents=True, exist_ok=True)
    for p in out.iterdir():   # the host created `out`: empty it, keep its owner
        shutil.rmtree(p) if p.is_dir() and not p.is_symlink() else p.unlink()
    (prog / 'scripts').mkdir(parents=True)
    for s in a.script:
        shutil.copy(REPO / s, prog / 'scripts' / os.path.basename(s))
    add_alias(ALIAS_IP)
    log = open(out / 'inner.log', 'w')
    res = {'target': a.target}

    fcmd = [sys.executable, '-u', str(HERE / 'fake_server.py'), '--listen', '0.0.0.0:23',
            '--recording', a.srv, '--out', str(out), '--policy', 'coalesce', '--once']
    if a.hold_event is not None:     # the session's reply_hold (fixtures/golden/replay/replay.json)
        fcmd += ['--hold-event', str(a.hold_event), '--hold-ms', str(a.hold_ms)]
    if a.fake_delay_ms:   # ordering experiments only (delay_fake_server.py)
        fcmd[2] = str(HERE / 'delay_fake_server.py')
        fcmd += ['--delay-ms', str(a.fake_delay_ms)] + sum((['--delay-seq', str(q)] for q in a.fake_delay_seq), [])
    fake = subprocess.Popen(fcmd, stdout=log, stderr=subprocess.STDOUT)
    args = ['--dir', None, '--db', 'test', '--create', '--server-host', 'gameserver', '--server-port', '23',
            '--listen-port', str(LISTEN_PORT), '--sectors', '1000', '--accept-external',
            '--external-address', EXTERNAL]
    env = dict(os.environ, TWXP_FAKE_NOW=a.clock, TWXP_TEST_MODE='1', TZ='UTC')
    if a.target == 'win64':
        args[1] = 'Z:' + str(prog).replace('/', '\\')
        cmd = ['wine', str(Path(a.bin_root) / 'out/bin/win64/twxpd.exe')] + args
    else:
        args[1] = str(prog)
        cmd = [str(Path(a.bin_root) / 'out/bin/linux-x86_64/twxpd')] + args
    perr = open(out / 'twxpd.stderr', 'w')
    pout = open(out / 'twxpd.stdout', 'w')
    t0 = time.time()
    proxy = subprocess.Popen(cmd, stdout=pout, stderr=perr, env=env, cwd=str(prog))
    while not listening(LISTEN_PORT):
        if proxy.poll() is not None or time.time() - t0 > a.start_timeout:
            res['status'] = 'proxy-did-not-listen'
            res['proxy_rc'] = proxy.poll()
            break
        time.sleep(0.1)
    res['ready_s'] = round(time.time() - t0, 2)
    if 'status' not in res:
        dcmd = [sys.executable, '-u', str(HERE / 'drive.py'), '--host', ALIAS_IP, '--port', str(LISTEN_PORT),
                '--keys', a.term, '--out', str(out), '--key-timeout', str(a.key_timeout)]
        if a.inject:
            dcmd += ['--inject', a.inject]
        r = subprocess.run(dcmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (out / 'drive.log').write_text(r.stdout)
        for _ in range(80):
            if (out / 'fake-result.json').exists():
                break
            time.sleep(0.25)
        # data/ and logs/ while the proxy still runs (the .xdb is write-through, as the oracle's)
        dst = out / 'oracle-data'
        for d in ('data', 'logs'):
            src = prog / d
            if src.exists():
                shutil.copytree(src, dst / d)
        if (prog / 'twxp.cfg').exists():
            shutil.copy(prog / 'twxp.cfg', dst / 'twxp.cfg')
    if proxy.poll() is None:
        proxy.send_signal(signal.SIGTERM)
        try:
            proxy.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proxy.kill()
            proxy.wait()
    res['proxy_rc'] = proxy.returncode
    res['seconds'] = round(time.time() - t0, 1)
    fake.terminate()
    try:
        fake.wait(timeout=5)
    except subprocess.TimeoutExpired:
        fake.kill()
    for k, f in (('fake', 'fake-result.json'), ('drive', 'drive-result.json')):
        p = out / f
        res[k] = json.loads(p.read_text()) if p.exists() else {'status': 'no-result'}
    (out / 'port-result.json').write_text(json.dumps(res, indent=1))
    if a.chown:
        uid, gid = (int(x) for x in a.chown.split(':'))
        for root, dirs, files in os.walk(out):
            for n in dirs + files:
                try:
                    os.lchown(os.path.join(root, n), uid, gid)
                except OSError:
                    pass
        os.lchown(out, uid, gid)


# ---------------------------------------------------------------------------------- host side

def find_sessions(a):
    """[(name, dict(srv, term, inject, scripts, expected_dir|expected_run))]"""
    out = []
    if a.dryrun_rec:
        import sessions as S
        exp = dict(x.split('=', 1) for x in a.expected_run)
        for name, s in S.SESSIONS.items():
            if a.sessions and name not in a.sessions:
                continue
            rec = Path(a.dryrun_rec)
            srv, term = rec / (s['rec'] + '.srv.jsonl'), rec / (s['rec'] + '.term.jsonl')
            if not srv.exists() or name not in exp:
                continue
            inj = HERE / 'inject' / s['inject'] if s['inject'] else None
            out.append((name, dict(srv=srv, term=term, inject=inj, scripts=s['scripts'], expected_run=Path(exp[name]))))
        return out
    fx = Path(a.fixtures)
    for d in sorted(p for p in fx.iterdir() if p.is_dir()) if fx.exists() else []:
        if a.sessions and d.name not in a.sessions:
            continue
        srv = d / 'server.srv.jsonl'
        term = d / 'terminal.term.jsonl'
        if not srv.exists() or not term.exists():
            continue
        inj = d / 'inject.json'
        scripts = []
        if (d / 'scripts.txt').exists():
            scripts = [l.strip() for l in (d / 'scripts.txt').read_text().splitlines() if l.strip()]
        import sessions as S
        out.append((d.name, dict(srv=srv, term=term, inject=inj if inj.exists() else None, scripts=scripts,
                                 expected_dir=d / 'expected', hold=S.reply_hold(d.name, fx))))
    return out


def rel(p):
    return '/work/' + os.path.relpath(p, REPO)


def run_one(target, name, s, outdir, clock, key_timeout, bin_root, fake_delay_ms=None, fake_delay_seq=()):
    cname = 'twxp2-%s-%s-%d' % (target, name.replace('_', '-').lower(), os.getpid())
    cmd = ['docker', 'run', '--rm', '--name', cname, '--cap-add', 'NET_ADMIN',
           '--add-host', 'gameserver:%s' % ALIAS_IP, '-v', '%s:/work' % REPO, '-w', '/work',
           '-e', 'HOME=/tmp/home', IMAGES[target],
           'python3', '-u', '/work/tests/replay/port_lab.py', 'inner', '--target', target,
           '--srv', rel(s['srv']), '--term', rel(s['term']), '--out', rel(outdir), '--clock', clock,
           '--key-timeout', str(key_timeout), '--chown', '%d:%d' % (os.getuid(), os.getgid()), '--bin-root', rel(Path(bin_root).resolve())]
    if s['inject']:
        cmd += ['--inject', rel(s['inject'])]
    if s.get('hold') and fake_delay_ms is None:     # experiments with --fake-delay-ms replace the hold
        cmd += ['--hold-event', str(s['hold']['event']), '--hold-ms', str(s['hold']['ms'])]
    if fake_delay_ms:
        cmd += ['--fake-delay-ms', str(fake_delay_ms)] + sum((['--fake-delay-seq', str(q)] for q in fake_delay_seq), [])
    for sc in s['scripts']:
        cmd += ['--script', sc]
    outdir.mkdir(parents=True, exist_ok=True)
    t0 = time.time()
    r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode != 0:
        sys.stdout.write(r.stdout)
    res = json.loads((outdir / 'port-result.json').read_text()) if (outdir / 'port-result.json').exists() else {}
    res['wall_s'] = round(time.time() - t0, 1)
    return res


def expected_file(s, key):
    if 'expected_dir' in s:
        p = s['expected_dir'] / key
        return p if p.exists() else None
    m = glob.glob(str(s['expected_run'] / RUN_PATH[key]))
    return Path(m[0]) if m else None


def run_file(outdir, key):
    m = glob.glob(str(outdir / RUN_PATH[key]))
    return Path(m[0]) if m else None


def show(b):
    return ''.join(chr(c) if 32 <= c < 127 else '\\x%02x' % c for c in b)


def first_diff(exp, got):
    n = min(len(exp), len(got))
    i = next((k for k in range(n) if exp[k] != got[k]), n)
    lo = max(0, i - 40)
    return ('first diff at byte %d (expected %d bytes, got %d)\n      context: %s\n      expected: %s\n      got:      %s'
            % (i, len(exp), len(got), show(exp[lo:i]), show(exp[i:i + 60]), show(got[i:i + 60])))


def compare(s, outdir):
    rows = {}
    for key in COMPARED:
        e = expected_file(s, key)
        if e is None:
            continue
        g = run_file(outdir, key)
        if g is None:
            rows[key] = 'MISSING in the port run'
            continue
        eb, gb = e.read_bytes(), g.read_bytes()
        rows[key] = 'identical (%d bytes)' % len(eb) if eb == gb else first_diff(eb, gb)
    return rows


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    i = sub.add_parser('inner')
    i.add_argument('--target', default='linux')
    i.add_argument('--srv', required=True)
    i.add_argument('--term', required=True)
    i.add_argument('--inject')
    i.add_argument('--script', action='append', default=[])
    i.add_argument('--out', required=True)
    i.add_argument('--clock', default=DEFAULT_CLOCK)
    i.add_argument('--key-timeout', type=float, default=60.0)
    i.add_argument('--start-timeout', type=float, default=60.0)
    i.add_argument('--chown')
    i.add_argument('--bin-root', default=str(REPO), help='tree whose out/bin holds twxpd')
    i.add_argument('--fake-delay-ms', type=float, default=0.0)
    i.add_argument('--fake-delay-seq', type=int, action='append', default=[])
    i.add_argument('--hold-event', type=int)
    i.add_argument('--hold-ms', type=float, default=0.0)
    r = sub.add_parser('run')
    r.add_argument('--target', action='append', choices=['linux', 'win64'])
    r.add_argument('--fixtures', default=str(REPO / 'fixtures' / 'golden' / 'replay'))
    r.add_argument('--dryrun-rec')
    r.add_argument('--expected-run', action='append', default=[], help='SESSION=RUNDIR (with --dryrun-rec)')
    r.add_argument('--clock', default=DEFAULT_CLOCK)
    r.add_argument('--key-timeout', type=float, default=60.0)
    r.add_argument('--out', default=str(REPO / 'out' / 'replay-port'))
    r.add_argument('--bin-root', default=str(REPO), help='tree (under the repo) whose out/bin holds twxpd')
    r.add_argument('--fake-delay-ms', type=float, default=None,
                   help='experiments only: delay server replies (delay_fake_server.py); never for the goldens. '
                        'Giving it (even 0) switches the session reply_hold off')
    r.add_argument('--fake-delay-seq', type=int, action='append', default=[])
    r.add_argument('sessions', nargs='*')
    a = ap.parse_args()
    if a.cmd == 'inner':
        inner(a)
        return 0
    targets = a.target or ['linux']
    found = find_sessions(a)
    if not found:
        print('port_lab: no sessions found (fixtures %s)' % a.fixtures)
        return 1
    ok = True
    summary = {}
    for t in targets:
        for name, s in found:
            outdir = Path(a.out) / t / name
            res = run_one(t, name, s, outdir, a.clock, a.key_timeout, a.bin_root, a.fake_delay_ms, a.fake_delay_seq)
            rows = compare(s, outdir)
            st = 'fake=%s drive=%s rc=%s %.1fs' % (res.get('fake', {}).get('status'), res.get('drive', {}).get('status'),
                                                  res.get('proxy_rc'), res.get('wall_s', 0))
            good = all(v.startswith('identical') for v in rows.values()) and rows
            ok = ok and bool(good)
            print('%s %-24s %s  [%s]' % ('PASS' if good else 'FAIL', t + ':' + name, st, outdir))
            for k, v in rows.items():
                print('    %-16s %s' % (k, v))
            summary['%s:%s' % (t, name)] = dict(result=res, compare=rows, passed=bool(good))
    Path(a.out).mkdir(parents=True, exist_ok=True)
    (Path(a.out) / 'summary.json').write_text(json.dumps(summary, indent=1, default=str))
    print('port replay: %s' % ('ALL IDENTICAL' if ok else 'DIFFERENCES (see above)'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
