#!/usr/bin/env python3
"""T3/T5/T6 replay goldens through the GUI program (Phase 4 gate: "T1-T7 pass with the GUI build").

    python3 tests/gui/replay_gui.py run [--target linux|win64]... [--out DIR] [SESSION...]

The same contract and the same comparison as tests/replay/port_lab.py (which runs twxpd); this
script imports port_lab for everything but the proxy start (port_lab is not modified):

    drive.py (terminal) --10.77.0.10:2300--> twxp (GUI, Xvfb) --gameserver:23--> fake_server.py

all in one throwaway container (`twxg-replay-...`; linux: twxg/gui-test with openbox, the Qt6
build; win64: twx/wine-base, twxp.exe under Wine). Per session:
  * fresh program dir: the binary and twxp.dll (as installed), empty data/ and logs/, the session's
    scripts staged under their base names;
  * the GUI is started with TWXP_FAKE_NOW + TWXP_TEST_MODE=1 (pinned clock) and TZ=UTC, and is
    provisioned through its REAL Setup form with xdotool, exactly as the oracle was
    (docker/twx-original/twx-provision, mode A: Name test, Server address gameserver, port 23,
    listening port 2300, 1000 sectors, inner OK = create the database, Program tab: Accept external
    connections + "172.* 10.* 192.168.*", outer OK = open the database and listen). The GUI has
    no command line switches for this: the original parses /DBCREATE and /SECTORS but never uses
    them, and the port keeps that;
  * the recorded terminal session is driven by port_lab's drive.py, data/ and logs/ are copied while
    the proxy runs, the GUI is stopped;
  * term.recv.raw, p2s.raw, test.xdb, the proxy log, script list and variable dump are compared
    byte for byte with fixtures/golden/replay/<SESSION>/expected (read only).
Outputs: out/replay-gui/<target>/<SESSION>/ (plus provision-*.png screenshots), summary.json.
Exit 0 only if every compared file of every session is identical.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(REPO / 'tests' / 'replay'))
import port_lab as PL  # noqa: E402
sys.path.insert(0, str(REPO / 'tests' / 'lib'))
import slots  # noqa: E402  (host-wide limit on Xvfb/Wine containers)

IMAGES = {'linux': 'twxg/gui-test', 'win64': 'twx/wine-base'}
BINS = {'linux': 'out/bin/linux-x86_64/twxp-qt6', 'win64': 'out/bin/win64/twxp.exe'}


# ----------------------------------------------------------------------------- inside the container

def sh(*cmd, check=False):
    return subprocess.run(list(cmd), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=check).stdout


def xdo(*args):
    return sh('xdotool', *args)


def key(*keys):
    xdo('key', '--delay', '120', *keys)
    time.sleep(0.4)


def typ(text):
    xdo('type', '--delay', '60', text)
    time.sleep(0.2)


def wait_win(title, seconds):
    t0 = time.time()
    while time.time() - t0 < seconds:
        w = xdo('search', '--onlyvisible', '--name', '^%s$' % title).split()
        if w:
            return w[-1]
        time.sleep(0.2)
    return None


def corner(w):
    """absolute upper-left corner of a window (xwininfo; xdotool is off for Qt under openbox)"""
    info = sh('xwininfo', '-id', w)
    x = int(info.split('Absolute upper-left X:')[1].split()[0])
    y = int(info.split('Absolute upper-left Y:')[1].split()[0])
    return x, y


def click(x, y):
    xdo('mousemove', str(x), str(y), 'click', '1')
    time.sleep(0.5)


def shot(out, name):
    sh('import', '-window', 'root', str(out / ('provision-%s.png' % name)))


def provision(target, out, external, name='test', host='gameserver', port='23', listen='2300', sectors='1000', login=None):
    """twx-provision mode A, through the port's Setup form.
    login (live tests, tests/gui/live_gui_proxy.py): dict name/password/game/use_login/script = the stored login of the
    prepared player, typed into the same Server-tab fields the oracle's twx-provision fills (tab order after Sectors:
    Use login script, Script (only while that box is checked), Login Name, Password, Game)."""
    w = wait_win('Information', 3)       # welcome box (only when data\\ is missing)
    if w:
        xdo('windowactivate', '--sync', w)
        key('Return')
    w = wait_win('Setup', 60)
    if not w:
        shot(out, 'no-setup')
        return 'no-setup-form'
    time.sleep(1.5)
    xdo('windowactivate', '--sync', w) if target == 'linux' else None
    time.sleep(0.3)
    # Server tab, new-game mode, focus on Name (tab order: Name, address, port, RLogin, listen, sectors)
    key('ctrl+a'); typ(name)
    key('Tab', 'ctrl+a'); typ(host)
    key('Tab', 'ctrl+a'); typ(port)
    key('Tab', 'Tab', 'ctrl+a'); typ(listen)
    key('Tab', 'ctrl+a'); typ(sectors)
    if login and login.get('name'):
        key('Tab')                       # [ ] Use login script
        if login.get('use_login'):
            key('space')
        if login.get('use_login'):       # the Script edit is disabled (skipped by Tab) until the box is checked
            key('Tab')                   # Script
            if login.get('script'):
                key('ctrl+a'); typ(login['script'])
        key('Tab', 'ctrl+a'); typ(login['name'])
        key('Tab', 'ctrl+a')
        if login.get('password'):
            typ(login['password'])
        key('Tab', 'ctrl+a')
        if login.get('game'):
            typ(login['game'])
    shot(out, 'server')
    key('alt+o')                         # inner OK: creates data/test.xdb
    time.sleep(1)
    qx, qy = corner(w)
    if target == 'linux':
        # Qt6 under openbox: client corner; tab headers 12 px down, sheet origin (2, 22)
        click(qx + 97, qy + 12)          # "Program" tab
        click(qx + 2 + 24 + 20, qy + 22 + 242 + 8)      # [x] Accept external connections
        click(qx + 2 + 118 + 60, qy + 22 + 265 + 10)    # External Address
    else:
        # Wine draws the frame (no window manager): window corner, title 30 px, border 4 px;
        # tab headers 44 px below the top (tests/gui/gui_session.sh), sheet origin (4+4, 30+24)
        click(qx + 75, qy + 44)
        click(qx + 8 + 24 + 20, qy + 54 + 242 + 8)
        click(qx + 8 + 118 + 60, qy + 54 + 265 + 10)
    key('ctrl+a'); typ(external)
    shot(out, 'program')
    if target == 'linux':
        key('alt+o')                     # outer OK: saves settings, opens the database, listens
    else:
        # under Wine Alt+O does not reach the outer button (gui_session.sh): click it
        click(qx + 257, qy + 393)
    return None


def inner(a):
    out = Path(a.out)
    prog = out / 'prog'
    out.mkdir(parents=True, exist_ok=True)
    for p in out.iterdir():
        shutil.rmtree(p) if p.is_dir() and not p.is_symlink() else p.unlink()
    for d in ('scripts', 'data', 'logs'):
        (prog / d).mkdir(parents=True)
    for s in a.script:
        shutil.copy(REPO / s, prog / 'scripts' / os.path.basename(s))
    exe = prog / ('twxp.exe' if a.target == 'win64' else 'twxp')
    shutil.copy(REPO / BINS[a.target], exe)
    shutil.copy(REPO / 'Source/TWX27/TWXP.dll', prog / 'twxp.dll')
    PL.add_alias(PL.ALIAS_IP)
    # a desktop session has it; Qt warns on stderr without it, and the resolver helper (this same
    # program) must print nothing but its answer
    os.makedirs('/tmp/xdg', mode=0o700, exist_ok=True)
    log = open(out / 'inner.log', 'w')
    res = {'target': a.target, 'program': 'twxp (GUI)'}

    env = dict(os.environ, DISPLAY=':99', NO_AT_BRIDGE='1')
    xvfb = subprocess.Popen(['Xvfb', ':99', '-screen', '0', '1280x1024x24', '-nolisten', 'tcp'],
                            stdout=log, stderr=subprocess.STDOUT)
    os.environ.update(DISPLAY=':99')
    for _ in range(50):
        if subprocess.run(['xdpyinfo'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            break
        time.sleep(0.1)
    if a.target == 'win64':
        env.update(WINEPREFIX='/wine', WINEDEBUG='-all')
        os.environ.update(WINEPREFIX='/wine', WINEDEBUG='-all')
        sh('wine', 'reg', 'add', 'HKCU\\Software\\Wine\\X11 Driver', '/v', 'Managed', '/t', 'REG_SZ', '/d', 'N', '/f')
    else:
        subprocess.Popen(['openbox'], stdout=log, stderr=subprocess.STDOUT, env=env)
    time.sleep(1)

    fcmd = [sys.executable, '-u', str(PL.HERE / 'fake_server.py'), '--listen', '0.0.0.0:23',
            '--recording', a.srv, '--out', str(out), '--policy', 'coalesce', '--gap-ms', '0', '--once']
    if a.hold_event is not None:
        fcmd += ['--hold-event', str(a.hold_event), '--hold-ms', str(a.hold_ms)]
    fake = subprocess.Popen(fcmd, stdout=log, stderr=subprocess.STDOUT)

    penv = dict(env, TWXP_FAKE_NOW=a.clock, TWXP_TEST_MODE='1', TZ='UTC')
    cmd = ['wine', str(exe)] if a.target == 'win64' else [str(exe)]
    pout = open(out / 'twxp.stdout', 'w')
    t0 = time.time()
    proxy = subprocess.Popen(cmd, stdout=pout, stderr=subprocess.STDOUT, env=penv, cwd=str(prog))
    err = provision(a.target, out, PL.EXTERNAL)
    if err:
        res['status'] = err
    while 'status' not in res and not PL.listening(PL.LISTEN_PORT):
        if proxy.poll() is not None or time.time() - t0 > a.start_timeout:
            res['status'] = 'proxy-did-not-listen'
            shot(out, 'not-listening')
            break
        time.sleep(0.1)
    res['ready_s'] = round(time.time() - t0, 2)
    if 'status' not in res:
        time.sleep(0.5)
        dcmd = [sys.executable, '-u', str(PL.HERE / 'drive.py'), '--host', PL.ALIAS_IP, '--port', str(PL.LISTEN_PORT),
                '--keys', a.term, '--out', str(out), '--key-timeout', str(a.key_timeout)]
        if a.inject:
            dcmd += ['--inject', a.inject]
        r = subprocess.run(dcmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (out / 'drive.log').write_text(r.stdout)
        for _ in range(80):
            if (out / 'fake-result.json').exists():
                break
            time.sleep(0.25)
        dst = out / 'oracle-data'
        for d in ('data', 'logs'):
            if (prog / d).exists():
                shutil.copytree(prog / d, dst / d)
        if (prog / 'twxp.cfg').exists():
            shutil.copy(prog / 'twxp.cfg', dst / 'twxp.cfg')
    if proxy.poll() is None:
        proxy.send_signal(signal.SIGTERM)
        try:
            proxy.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proxy.kill()
            proxy.wait()
    if a.target == 'win64':
        sh('wineserver', '-k')
    res['proxy_rc'] = proxy.returncode
    res['seconds'] = round(time.time() - t0, 1)
    fake.terminate()
    xvfb.terminate()
    for k, f in (('fake', 'fake-result.json'), ('drive', 'drive-result.json')):
        p = out / f
        res[k] = json.loads(p.read_text()) if p.exists() else {'status': 'no-result'}
    if (prog / 'twxp-console.log').exists():
        shutil.copy(prog / 'twxp-console.log', out / 'twxp-console.log')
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

def run_one(target, name, s, outdir, clock, key_timeout):
    cname = 'twxg-replay-%s-%s-%d' % (target, name.replace('_', '-').lower(), os.getpid())
    cmd = ['docker', 'run', '--rm', '--name', cname, '--cap-add', 'NET_ADMIN',
           '--add-host', 'gameserver:%s' % PL.ALIAS_IP, '-v', '%s:/work' % REPO, '-w', '/work',
           '-e', 'HOME=/tmp/home', '-e', 'XDG_RUNTIME_DIR=/tmp/xdg', *PL.trace_env(), IMAGES[target],
           'python3', '-u', '/work/tests/gui/replay_gui.py', 'inner', '--target', target,
           '--srv', PL.rel(s['srv']), '--term', PL.rel(s['term']), '--out', PL.rel(outdir), '--clock', clock,
           '--key-timeout', str(key_timeout), '--chown', '%d:%d' % (os.getuid(), os.getgid())]
    if s['inject']:
        cmd += ['--inject', PL.rel(s['inject'])]
    hold = s.get('hold')
    if hold:
        cmd += ['--hold-event', str(hold['event']), '--hold-ms', str(hold['ms'])]
    for sc in s['scripts']:
        cmd += ['--script', sc]
    outdir.mkdir(parents=True, exist_ok=True)
    with slots.slots(1, 'gui replay ' + cname):
        t0 = time.time()
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode != 0:
        sys.stdout.write(r.stdout)
    res = json.loads((outdir / 'port-result.json').read_text()) if (outdir / 'port-result.json').exists() else {}
    res['wall_s'] = round(time.time() - t0, 1)
    return res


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
    i.add_argument('--clock', default=PL.DEFAULT_CLOCK)
    i.add_argument('--key-timeout', type=float, default=60.0)
    i.add_argument('--start-timeout', type=float, default=90.0)
    i.add_argument('--chown')
    i.add_argument('--hold-event', type=int)
    i.add_argument('--hold-ms', type=float, default=0.0)
    r = sub.add_parser('run')
    r.add_argument('--target', action='append', choices=['linux', 'win64'])
    r.add_argument('--fixtures', default=str(REPO / 'fixtures' / 'golden' / 'replay'))
    r.add_argument('--clock', default=PL.DEFAULT_CLOCK)
    r.add_argument('--key-timeout', type=float, default=60.0)
    r.add_argument('--out', default=str(REPO / 'out' / 'replay-gui'))
    r.add_argument('sessions', nargs='*')
    a = ap.parse_args()
    if a.cmd == 'inner':
        inner(a)
        return 0
    # port_lab.find_sessions reads these attributes
    a.dryrun_rec = None
    found = PL.find_sessions(a)
    if not found:
        print('replay_gui: no sessions found (fixtures %s)' % a.fixtures)
        return 1
    ok = True
    summary = {}
    for t in a.target or ['linux']:
        if not (REPO / BINS[t]).exists():
            print('replay_gui: missing %s (make -f build-gui.mk)' % BINS[t])
            return 1
        for name, s in found:
            outdir = Path(a.out) / t / name
            res = run_one(t, name, s, outdir, a.clock, a.key_timeout)
            rows = PL.compare(s, outdir)
            st = 'fake=%s drive=%s rc=%s %.1fs%s' % (
                res.get('fake', {}).get('status'), res.get('drive', {}).get('status'), res.get('proxy_rc'),
                res.get('wall_s', 0), (' status=%s' % res['status']) if 'status' in res else '')
            good = all(v.startswith('identical') for v in rows.values()) and rows
            ok = ok and bool(good)
            print('%s %-24s %s  [%s]' % ('PASS' if good else 'FAIL', t + ':' + name, st, outdir), flush=True)
            for k, v in rows.items():
                print('    %-16s %s' % (k, v), flush=True)
            summary['%s:%s' % (t, name)] = dict(result=res, compare=rows, passed=bool(good))
    Path(a.out).mkdir(parents=True, exist_ok=True)
    (Path(a.out) / 'summary.json').write_text(json.dumps(summary, indent=1, default=str))
    print('GUI replay: %s' % ('ALL IDENTICAL' if ok else 'DIFFERENCES (see above)'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
