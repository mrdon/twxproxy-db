#!/usr/bin/env python3
"""A scripted session of the macOS GUI program on a runner (System Events + screencapture), the
counterpart of tests/gui/gui_session.sh. Everything is logged; a failed step does not stop the run.

  session.py --gui out/bin/darwin-arm64/twxp --out out/session --repo .

The form controls of LCL Cocoa are not in the accessibility tree (one scroll area per window), so
input is keystrokes and clicks at coordinates relative to the window position (System Events
`click at`), the same approach as the xdotool scripts on Linux/Wine.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import macapp  # noqa: E402

LOG = []


def log(*a):
    m = ' '.join(str(x) for x in a)
    print(m, flush=True)
    LOG.append(m)


def osa(script, timeout=30):
    r = subprocess.run(['osascript', '-e', script], capture_output=True, text=True, timeout=timeout)
    return (r.stdout + r.stderr).strip()


def se(body, proc='twxp'):
    return osa('tell application "System Events" to tell process "%s"\n%s\nend tell' % (proc, body))


def windows():
    r = se('set out to ""\nrepeat with w in windows\nset n to "?"\ntry\nset n to (name of w as string)\nend try\nset out to out & n & "|"\nend repeat\nreturn out')
    return [] if (not r or 'error' in r) else r.split('|')[:-1]


def wait_win(title, secs=20):
    t0 = time.time()
    while time.time() - t0 < secs:
        if title in windows():
            return True
        time.sleep(0.4)
    return False


def geom(title):
    r = se('set w to window "%s"\nset p to position of w\nset s to size of w\nreturn ((item 1 of p) as string) & "," & ((item 2 of p) as string) & "," & ((item 1 of s) as string) & "," & ((item 2 of s) as string)' % title)
    try:
        x, y, w, h = [int(float(v)) for v in r.split(',')]
        return x, y, w, h
    except Exception:
        log('geom failed for', title, r)
        return None


def front():
    macapp.activate()


def key(k, mods=''):
    se('keystroke "%s"%s' % (k, (' using {%s}' % mods) if mods else ''))
    time.sleep(0.2)


def code(c, mods=''):
    se('key code %d%s' % (c, (' using {%s}' % mods) if mods else ''))
    time.sleep(0.3)


def typ(text):
    se('keystroke "%s"' % text)
    time.sleep(0.2)


CLICK = None


def click(x, y, how=''):
    r = subprocess.run([CLICK, str(x), str(y)] + ([how] if how else []), capture_output=True, text=True)
    if r.returncode != 0:
        log('click failed', x, y, r.stdout, r.stderr)
    time.sleep(0.6)


def rclick(title, dx, dy):
    g = geom(title)
    if g:
        click(g[0] + dx, g[1] + dy)


class Shots:
    def __init__(self, out):
        self.out = Path(out)
        (self.out / 'full').mkdir(parents=True, exist_ok=True)

    def full(self, name):
        subprocess.run(['screencapture', '-x', str(self.out / 'full' / (name + '.png'))])

    def win(self, name, title):
        time.sleep(0.6)
        self.full(name)
        g = geom(title)
        if g:
            x, y, w, h = g
            subprocess.run(['sips', '-c', str(h), str(w), '--cropOffset', str(y), str(x),
                            str(self.out / 'full' / (name + '.png')), '--out', str(self.out / (name + '.png'))],
                           capture_output=True)
            with open(self.out / 'geometry.txt', 'a') as f:
                f.write('%s %s %d,%d %dx%d\n' % (name, title, x, y, w, h))


def listening(port):
    r = subprocess.run(['lsof', '-nP', '-iTCP:%d' % port, '-sTCP:LISTEN'], capture_output=True, text=True)
    return 'LISTEN' in r.stdout


def term(repo, out, name, *steps):
    return subprocess.run([sys.executable, str(repo / 'tests/gui/term.py'), '--port', '2300', '--out', str(out / 'term' / name)]
                          + list(steps), capture_output=True, text=True, timeout=120)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--gui', required=True)
    ap.add_argument('--app', required=True, help='TWX Proxy DB.app')
    ap.add_argument('--click', required=True, help='compiled ci/gui-mac/click.swift')
    ap.add_argument('--out', required=True)
    ap.add_argument('--repo', default='.')
    ap.add_argument('--exit', default='menu', choices=['menu', 'tray'])
    a = ap.parse_args()
    global CLICK
    CLICK = a.click
    log('click access:', subprocess.run([CLICK, '-1', '0'], capture_output=True, text=True).stdout.strip())
    repo = Path(a.repo).resolve()
    out = Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    sh = Shots(out)
    prog = Path(os.environ.get('RUNNER_TEMP', '/tmp')) / 'prog-session'
    shutil.rmtree(prog, ignore_errors=True)
    (prog / 'scripts').mkdir(parents=True)
    shutil.copy(a.gui, prog / 'twxp')
    shutil.copy(repo / 'Source/TWX27/TWXP.dll', prog / 'twxp.dll')
    shutil.copytree(repo / 'tests/gui/scripts', prog / 'scripts', dirs_exist_ok=True)
    env = dict(os.environ, TWXP_FAKE_NOW='2026-03-14 12:00:00', TWXP_TEST_MODE='1')
    fake = subprocess.Popen([sys.executable, str(repo / 'tests/gui/fake_server.py'), '--port', '2002',
                             '--log', str(out / 'server-received.bin')])
    res = {}

    def start(tag):
        return macapp.launch(prog, a.app, {'TWXP_FAKE_NOW': '2026-03-14 12:00:00', 'TWXP_TEST_MODE': '1'}, tag, out)

    def stop_wait(p, secs=15):
        return 'exited' if p.wait(secs) else 'still running'

    # ---- phase 1: welcome, Setup in new-game mode, create `test`
    gui = start('phase1')
    t0 = time.time()
    time.sleep(6)
    log('windows at start:', windows(), 'count', se('return count of windows'))
    sh.full('start')
    # the welcome box is a modal alert: its window has no name; its OK button is in the AX tree
    front()
    log('windows after activation:', windows(), se('return count of windows'))
    se('tell window 1 to perform action "AXRaise"')
    log('AX tree of window 1:', se('try\nreturn (role of every UI element of window 1) as string\nend try')[:300])
    sh.full('dialog-welcome')
    r = se('repeat with w in windows\ntry\nclick button "OK" of w\nreturn "clicked OK in window " & (name of w as string)\nend try\nend repeat\nreturn "no window with an OK button"')
    log('welcome:', r)
    time.sleep(1)
    if not wait_win('Setup', 25):
        log('FAILED: no Setup form', windows())
        sh.full('failure')
    else:
        front()
        sh.win('setup-server-newgame', 'Setup')
        # focus is on Name; click each field (Tab skips nothing we rely on)
        for (dx, dy, text) in ((227, 151, 'test'), (227, 172, '127.0.0.1'), (147, 194, '2002'), (147, 215, '2300'), (244, 214, '1000')):
            rclick('Setup', dx, dy)
            key('a', 'command down')
            typ(text)
        sh.win('setup-server-filled', 'Setup')
        rclick('Setup', 139, 353)           # inner OK: creates data/test.xdb
        time.sleep(1.5)
        log('data/test.xdb exists:', (prog / 'data/test.xdb').exists())
        sh.win('setup-after-inner-ok', 'Setup')
        for name, dx in (('setup-program', 145), ('setup-logging', 211), ('setup-autorun', 278)):
            rclick('Setup', dx, 39)
            sh.win(name, 'Setup')
        rclick('Setup', 253, 391)           # outer OK: saves settings, opens the database, listens
        t1 = time.time()
        while not listening(2300) and time.time() - t1 < 15:
            time.sleep(0.2)
        log('listening on 2300:', listening(2300), 'windows:', windows())
    sh.full('after-setup')
    res['listening'] = listening(2300)

    # ---- terminal: banner, $ menu, connect, relay, latency
    if res['listening']:
        r = term(repo, out, 'session', 'recv:2', 'send:$', 'recv:1.5', 'send:c', 'recv:3', 'send:hello proxy\\r', 'recv:1.5', 'latency:200')
        (out / 'term-session.txt').write_text(r.stdout + r.stderr)
        log('term:', r.stdout.strip()[-200:])
        got = (out / 'server-received.bin').read_bytes() if (out / 'server-received.bin').exists() else b''
        res['relay'] = b'hello proxy' in got
        log('relay: server received the line:', res['relay'])
        # menu bar / status item look
        sh.full('menubar-after-setup')
        for proc in ('SystemUIServer', 'Control Center', 'twxp'):
            log('menu bar items of', proc, ':', osa('tell application "System Events" to tell process "%s" to return (name of every menu bar item of every menu bar)' % proc)[:300])
        # the status item: left click opens its menu (the TUX icon, right end of the menu bar)
        click(770, 14)
        sh.full('statusitem-menu')
        log('after status item click, windows:', windows(), 'menus:', osa('tell application "System Events" to tell process "twxp" to return (name of every menu of every menu bar) as string')[:200])
        osa('tell application "System Events" to key code 53')      # Escape closes the menu
        time.sleep(0.5)
        # exit through $ X
        term(repo, out, 'exit-phase1', 'send:$', 'recv:1', 'send:x', 'recv:3')
        rc = stop_wait(gui)
        log('exit via $ X: rc=%s' % rc)
        res['exit_rc_phase1'] = rc
    gui.kill()
    for f in ('TWX2401.dat', 'twxp.cfg'):
        if (prog / f).exists():
            shutil.copy(prog / f, out / f)
    (out / 'progdir-final.txt').write_text(subprocess.run(['ls', '-laR', str(prog)], capture_output=True, text=True).stdout)

    # ---- phase 2: restart (the database opens by itself)
    gui = start('phase2')
    t1 = time.time()
    while not listening(2300) and time.time() - t1 < 20:
        time.sleep(0.3)
    res['restart_listening'] = listening(2300)
    log('phase 2 listening:', res['restart_listening'], 'windows', windows())
    time.sleep(2)
    sh.full('phase2-start')
    if res['restart_listening']:
        import threading
        t = threading.Thread(target=term, args=(repo, out, 'phase2', 'recv:2', 'send:$', 'recv:1', 'send:s', 'recv:1',
                                                'send:s', 'recv:1', 'send:gui_window\\r', 'recv:25'))
        t.start()
        time.sleep(10)
        log('windows with script:', windows())
        for w in windows():
            if w not in ('',):
                sh.win('script-window', w)
        t.join()
        term(repo, out, 'exit-phase2', 'send:$', 'recv:1', 'send:x', 'recv:3')
        res['exit_rc_phase2'] = stop_wait(gui)
        log('phase2 exit rc', res['exit_rc_phase2'])
    gui.kill()
    fake.terminate()
    res['seconds'] = round(time.time() - t0, 1)
    (out / 'session-result.json').write_text(json.dumps(res, indent=1))
    (out / 'session.log').write_text('\n'.join(LOG))
    log(json.dumps(res))


if __name__ == '__main__':
    main()
