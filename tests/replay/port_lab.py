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
                  [--clock 'YYYY-MM-DD HH:MM:SS'] [--out DIR] [--policy P [--gap-ms MS]]
                  [--expected-root DIR [--optional]] [SESSION...]

--policy split:N with --expected-root: the same replays with the server data cut into N-byte sends,
compared with the ORACLE's output under that policy (DIR/SESSION/expected/*, made by policy_lab.py).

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
sys.path.insert(0, str(REPO / 'tests' / 'lib'))
import slots  # noqa: E402  (host-wide limit on Wine containers)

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

# The fragmenting replay `run` adds to the coalesce one: the server data cut into 64-byte sends
# 5 ms apart, so every piece is its own read in the proxy (the oracle is stable there: tests/replay
# README "Fragmented server data"). Expected files: the ORACLE under the same policy, looked up in
#   fixtures/golden/replay/SESSION/expected-split64-gap5/   (proposed goldens, owner approval)
#   out/replay-split/split64-gap5/SESSION/expected/          (made by policy_lab.py expected)
FRAG = {'tag': 'split64-gap5', 'policy': 'split:64', 'gap_ms': 5.0}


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


MARKER = '/tmp/.scn-marker'


def collect_files(prog, dst):
    """Files the run wrote in the program dir (newer than the stage marker), data/ logs/ and compiled .cts excluded,
    stored under dst by their path in the program dir (oracle_inner.collect_files does the same; its Scripts/ is
    stored as scripts/, the name this program dir has)."""
    got = []
    m = os.stat(MARKER).st_mtime_ns
    for f in sorted(Path(prog).rglob('*')):
        rel = f.relative_to(prog)
        if not f.is_file() or rel.parts[0] in ('data', 'logs') or f.suffix.lower() == '.cts' or f.stat().st_mtime_ns <= m:
            continue
        o = Path(dst) / rel
        o.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(f, o)
        got.append(rel.as_posix())
    return got


def inner(a):
    out = Path(a.out)
    prog = out / 'prog'
    out.mkdir(parents=True, exist_ok=True)
    for p in out.iterdir():   # the host created `out`: empty it, keep its owner
        shutil.rmtree(p) if p.is_dir() and not p.is_symlink() else p.unlink()
    (prog / 'scripts').mkdir(parents=True)
    if a.stage:      # scenario sessions: the whole script tree first (as the oracle's Scripts/), then the case files
        shutil.copytree(a.stage, prog / 'scripts', dirs_exist_ok=True)
    for s in a.script:
        shutil.copy(REPO / s, prog / 'scripts' / os.path.basename(s))
    add_alias(ALIAS_IP)
    log = open(out / 'inner.log', 'w')
    res = {'target': a.target}

    fcmd = [sys.executable, '-u', str(HERE / 'fake_server.py'), '--listen', '0.0.0.0:23',
            '--recording', a.srv, '--out', str(out), '--policy', a.policy, '--gap-ms', str(a.gap_ms), '--once']
    if a.hold_event is not None:     # the session's reply_hold (fixtures/golden/replay/replay.json)
        fcmd += ['--hold-event', str(a.hold_event), '--hold-ms', str(a.hold_ms)]
    if a.reply_delay_ms:             # scenario sessions: session.json reply_delay_ms
        fcmd += ['--reply-delay-ms', str(a.reply_delay_ms)]
    if a.stall_timeout:
        fcmd += ['--stall-timeout', str(a.stall_timeout)]
    if a.fake_delay_ms:   # ordering experiments only (delay_fake_server.py)
        fcmd[2] = str(HERE / 'delay_fake_server.py')
        fcmd += ['--delay-ms', str(a.fake_delay_ms)] + sum((['--delay-seq', str(q)] for q in a.fake_delay_seq), [])
    fake = subprocess.Popen(fcmd, stdout=log, stderr=subprocess.STDOUT)
    args = ['--dir', None, '--db', 'test', '--create', '--server-host', 'gameserver', '--server-port', '23',
            '--listen-port', str(LISTEN_PORT), '--sectors', '1000', '--accept-external',
            '--external-address', EXTERNAL] + (json.loads(a.login_args) if a.login_args else [])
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
    if a.stage and 'status' not in res:
        # marker once the proxy is up, as the oracle run (it stages after the original is ready): what twxpd writes
        # while starting (its settings) is not something the session wrote
        time.sleep(1.1)
        Path(MARKER).touch()
        time.sleep(1.1)        # mtime granularity: whatever the run writes is strictly newer than the marker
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
        if a.stage:
            res['files'] = collect_files(prog, out / 'files')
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
        sd = dict(srv=srv, term=term, inject=inj if inj.exists() else None, scripts=scripts,
                  expected_dir=d / 'expected', hold=S.reply_hold(d.name, fx))
        if (d / 'session.json').exists():          # scenario session (scn_sessions.py)
            import scn_sessions as SS
            meta = SS.load_session(d)
            sd.update(stage=SS.STAGE, stage_sha256=meta['stage_sha256'], login_args=SS.port_args(meta['login']),
                      reply_delay_ms=meta.get('reply_delay_ms', 0), stall_timeout=meta.get('stall_timeout'),
                      key_timeout=meta.get('key_timeout'))
        out.append((d.name, sd))
    return out


def rel(p):
    return '/work/' + os.path.relpath(p, REPO)


def trace_env():
    """docker -e options that pass TWXP_TRACE / TWXP_TRACE_REDACT of the host's environment into the replay
    container (a relative file lands in the proxy's program directory, out/.../prog/). Nothing is passed
    when TWXP_TRACE is not set, so the default runs are unchanged. See docs/trace.md."""
    if not os.environ.get('TWXP_TRACE'):
        return []
    r = ['-e', 'TWXP_TRACE=' + os.environ['TWXP_TRACE']]
    if os.environ.get('TWXP_TRACE_REDACT'):
        r += ['-e', 'TWXP_TRACE_REDACT=' + os.environ['TWXP_TRACE_REDACT']]
    return r


def run_one(target, name, s, outdir, clock, key_timeout, bin_root, fake_delay_ms=None, fake_delay_seq=(),
            policy='coalesce', gap_ms=0.0, hold_ms=None, prefix='twxp2'):
    cname = '%s-%s-%s-%d' % (prefix, target, name.replace('_', '-').lower(), os.getpid())
    key_timeout = s.get('key_timeout') or key_timeout      # scenario sessions: session.json key_timeout
    cmd = ['docker', 'run', '--rm', '--name', cname, '--cap-add', 'NET_ADMIN',
           '--add-host', 'gameserver:%s' % ALIAS_IP, '-v', '%s:/work' % REPO, '-w', '/work',
           '-e', 'HOME=/tmp/home', *trace_env(), IMAGES[target],
           'python3', '-u', '/work/tests/replay/port_lab.py', 'inner', '--target', target,
           '--srv', rel(s['srv']), '--term', rel(s['term']), '--out', rel(outdir), '--clock', clock,
           '--key-timeout', str(key_timeout), '--policy', policy, '--gap-ms', str(gap_ms), '--chown', '%d:%d' % (os.getuid(), os.getgid()), '--bin-root', rel(Path(bin_root).resolve())]
    if s['inject']:
        cmd += ['--inject', rel(s['inject'])]
    hold = s.get('hold')
    if hold and hold_ms is not None:                # experiments: the session's hold with another delay (0 = none)
        hold = dict(hold, ms=hold_ms) if hold_ms > 0 else None
    if hold and fake_delay_ms is None:     # experiments with --fake-delay-ms replace the hold
        cmd += ['--hold-event', str(hold['event']), '--hold-ms', str(hold['ms'])]
    if fake_delay_ms:
        cmd += ['--fake-delay-ms', str(fake_delay_ms)] + sum((['--fake-delay-seq', str(q)] for q in fake_delay_seq), [])
    for sc in s['scripts']:
        cmd += ['--script', sc]
    if s.get('stage'):
        cmd += ['--stage', rel(s['stage']), '--login-args', json.dumps(s['login_args'])]
        if s.get('reply_delay_ms'):
            cmd += ['--reply-delay-ms', str(s['reply_delay_ms'])]
        if s.get('stall_timeout'):
            cmd += ['--stall-timeout', str(s['stall_timeout'])]
    outdir.mkdir(parents=True, exist_ok=True)
    with slots.slots(1 if target == 'win64' else 0, 'port replay ' + cname):
        t0 = time.time()
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode != 0:
        sys.stdout.write(r.stdout)
    res = json.loads((outdir / 'port-result.json').read_text()) if (outdir / 'port-result.json').exists() else {}
    res['wall_s'] = round(time.time() - t0, 1)
    return res


def expected_file(s, key):
    if key.startswith('files/'):
        p = s['expected_dir'] / key
        return p if p.exists() else None
    if 'expected_dir' in s:
        p = s['expected_dir'] / key
        return p if p.exists() else None
    m = glob.glob(str(s['expected_run'] / RUN_PATH[key]))
    return Path(m[0]) if m else None


def run_file(outdir, key):
    if key.startswith('files/'):
        return (outdir / key) if (outdir / key).exists() else None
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
    keys = list(COMPARED)
    ed = s.get('expected_dir')
    if ed is not None and (ed / 'files').is_dir():     # scenario sessions: files the scripts wrote
        keys += sorted('files/' + f.relative_to(ed / 'files').as_posix() for f in (ed / 'files').rglob('*') if f.is_file())
    if s.get('stage') and (outdir / 'files').is_dir():
        for f in sorted((outdir / 'files').rglob('*')):
            k = 'files/' + f.relative_to(outdir / 'files').as_posix()
            if f.is_file() and k not in keys:
                rows[k] = 'EXTRA: the port wrote it, the original did not (%d bytes)' % f.stat().st_size
    for key in keys:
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
    i.add_argument('--policy', default='coalesce')
    i.add_argument('--gap-ms', type=float, default=0.0)
    i.add_argument('--stage', help='scenario sessions: script tree copied into scripts/ before the --script files')
    i.add_argument('--login-args', help='scenario sessions: JSON list of twxpd stored-login arguments')
    i.add_argument('--reply-delay-ms', type=float, default=0.0)
    i.add_argument('--stall-timeout', type=float)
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
    r.add_argument('--policy', default='coalesce', help='fake server chunk policy: coalesce (the goldens) | recorded | split:N')
    r.add_argument('--gap-ms', type=float, default=0.0, help='pause between the fake server sends')
    r.add_argument('--hold-ms', type=float, default=None, help='experiments: replace the session reply_hold delay (0 = no hold)')
    r.add_argument('--name-prefix', default='twxp2', help='container name prefix')
    r.add_argument('--expected-root', help='compare with DIR/SESSION/expected/* instead of the fixtures\' expected '
                   '(oracle output under the same --policy, e.g. out/replay-split/split64)')
    r.add_argument('--no-frag', action='store_true', help='skip the fragmenting replay (FRAG) after the coalesce one')
    r.add_argument('--optional', action='store_true', help='with --expected-root: print SKIPPED and exit 0 when DIR is absent')
    r.add_argument('sessions', nargs='*')
    a = ap.parse_args()
    if a.cmd == 'inner':
        inner(a)
        return 0
    targets = a.target or ['linux']
    if a.expected_root and not Path(a.expected_root).is_dir():
        if a.optional:
            print('SKIPPED: port replay under policy %s: no oracle expected output in %s (proposed goldens, '
                  'not approved yet)' % (a.policy, a.expected_root))
            return 0
        print('port_lab: --expected-root %s does not exist' % a.expected_root)
        return 1
    found = find_sessions(a)
    if a.expected_root:
        root = Path(a.expected_root)
        found = [(n, dict(s, expected_dir=root / n / 'expected')) for n, s in found if (root / n / 'expected').is_dir()]
    if not found:
        print('port_lab: no sessions found (fixtures %s)' % a.fixtures)
        return 1
    stage_shas = {sd['stage_sha256'] for _, sd in found if sd.get('stage')}
    if stage_shas:                       # scenario sessions: the script tree must be the one they were recorded with
        import scn_sessions as SS
        have = SS.tree_sha256(SS.STAGE) if SS.STAGE.is_dir() else SS.build_stage()
        if stage_shas != {have}:
            print('port_lab: the scenario stage tree %s has sha256 %s, the sessions need %s (rebuild: '
                  'tests/harness/stage_scripts.sh %s)' % (SS.STAGE, have, ', '.join(sorted(stage_shas)), SS.STAGE))
            return 1
    ok, summary = run_set(a, targets, found, Path(a.out), a.policy, a.gap_ms)
    print('port replay: %s' % ('ALL IDENTICAL' if ok else 'DIFFERENCES (see above)'))
    plain = (a.policy == 'coalesce' and not a.expected_root and not a.dryrun_rec and a.fake_delay_ms is None
             and a.hold_ms is None and not a.no_frag)
    if plain:
        frag = frag_sessions(a, found)
        if not frag:
            print('SKIPPED: port replay under %s (gap %g ms): no oracle expected output (neither %s nor %s); '
                  'see tests/replay/README.md "Fragmented server data"' % (
                      FRAG['policy'], FRAG['gap_ms'], 'fixtures/golden/replay/SESSION/expected-' + FRAG['tag'],
                      'out/replay-split/%s/SESSION/expected' % FRAG['tag']))
        else:
            print('port replay under %s, gap %g ms (expected: %s)' % (FRAG['policy'], FRAG['gap_ms'], frag[0][2]))
            missing = [n for n, _ in found if n not in [f[0] for f in frag]]
            if missing:
                print('SKIPPED: port replay under %s for %s: no oracle expected output' % (FRAG['policy'], ', '.join(missing)))
            fok, fsum = run_set(a, targets, [(n, s) for n, s, _ in frag], Path(a.out) / FRAG['tag'],
                                FRAG['policy'], FRAG['gap_ms'])
            print('port replay %s: %s' % (FRAG['tag'], 'ALL IDENTICAL' if fok else 'DIFFERENCES (see above)'))
            ok = ok and fok
    return 0 if ok else 1


def frag_sessions(a, found):
    """[(name, session dict with expected_dir, where)] for the FRAG replay"""
    out = []
    for name, s in found:
        for d, where in ((Path(a.fixtures) / name / ('expected-' + FRAG['tag']), 'fixtures'),
                         (REPO / 'out' / 'replay-split' / FRAG['tag'] / name / 'expected', 'out/replay-split')):
            if d.is_dir():
                out.append((name, dict(s, expected_dir=d), where))
                break
    return out


def run_set(a, targets, found, out, policy, gap_ms):
    ok = True
    summary = {}
    for t in targets:
        for name, s in found:
            outdir = out / t / name
            res = run_one(t, name, s, outdir, a.clock, a.key_timeout, a.bin_root, a.fake_delay_ms, a.fake_delay_seq,
                          policy, gap_ms, a.hold_ms, a.name_prefix)
            rows = compare(s, outdir)
            st = 'fake=%s drive=%s rc=%s %.1fs' % (res.get('fake', {}).get('status'), res.get('drive', {}).get('status'),
                                                  res.get('proxy_rc'), res.get('wall_s', 0))
            good = all(v.startswith('identical') for v in rows.values()) and rows
            ok = ok and bool(good)
            print('%s %-24s %s  [%s]' % ('PASS' if good else 'FAIL', t + ':' + name, st, outdir))
            for k, v in rows.items():
                print('    %-16s %s' % (k, v))
            summary['%s:%s' % (t, name)] = dict(result=res, compare=rows, passed=bool(good))
    out.mkdir(parents=True, exist_ok=True)
    (out / 'summary.json').write_text(json.dumps(summary, indent=1, default=str))
    return ok, summary


if __name__ == '__main__':
    sys.exit(main())
