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


AXFIND = """
tell application "System Events" to tell process "twxp"
  set res to "none"
  repeat with mb in menu bars
    try
      set els to entire contents of mb
      repeat with el in els
        try
          if (role of el) is "AXMenuItem" and (name of el as string) is "%(n)s" then
            click el
            return "clicked " & "%(n)s"
          end if
        end try
      end repeat
    end try
  end repeat
  return res
end tell
"""


def ax_menu_click(name):
    r = osa(AXFIND % {'n': name})
    log('menu item', name, '->', r)
    time.sleep(0.8)
    return r.startswith('clicked')


def ax_menu_names():
    return osa('tell application "System Events" to tell process "twxp"\nset out to ""\nrepeat with mb in menu bars\ntry\nrepeat with el in (entire contents of mb)\ntry\nif (role of el) is "AXMenuItem" then set out to out & (name of el as string) & "|"\nend try\nend repeat\nend try\nend repeat\nreturn out\nend tell')


def tray_open():
    click(770, 14)
    time.sleep(0.8)


def tray_close():
    osa('tell application "System Events" to key code 53')
    time.sleep(0.3)
    osa('tell application "System Events" to key code 53')
    time.sleep(0.4)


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
        # the Setup window: client origin = window origin; positions from the first screenshots
        for (dx, dy, text) in ((227, 151, 'test'), (227, 172, '127.0.0.1'), (147, 193, '2002'), (147, 214, '2300'), (244, 213, '1000')):
            rclick('Setup', dx, dy)
            key('a', 'command down')
            typ(text)
        sh.win('setup-server-filled', 'Setup')
        rclick('Setup', 139, 353)           # inner OK: creates data/test.xdb
        time.sleep(2.5)
        log('data/test.xdb exists:', (prog / 'data/test.xdb').exists(), [x.name for x in (prog / 'data').glob('*')])
        sh.win('setup-after-inner-ok', 'Setup')
        rclick('Setup', 151, 40)            # Program tab
        sh.win('setup-program', 'Setup')
        rclick('Setup', 38, 307)            # [x] Accept external connections
        rclick('Setup', 185, 329)           # External Address
        key('a', 'command down')
        typ('172.* 10.* 192.168.*')
        sh.win('setup-program-external', 'Setup')
        for name, dx in (('setup-logging', 206), ('setup-autorun', 264)):
            rclick('Setup', dx, 40)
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
        tray_open()
        sh.full('statusitem-menu')
        log('menu items while open:', ax_menu_names()[:600])
        tray_close()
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
                                                'send:s', 'recv:1', 'send:gui_window\\r', 'recv:40'))
        t.start()
        time.sleep(10)
        log('windows with script:', windows())
        sh.win('script-window', 'Test Window')

        def popup(name, *path):
            tray_open()
            for n in path:
                ax_menu_click(n)
            sh.full(name)
            # crop to the menu (and its submenu, which opens to the left)
            subprocess.run(['sips', '-c', '340', '310', '--cropOffset', '28', '580', str(out / 'full' / (name + '.png')),
                            '--out', str(out / (name + '.png'))], capture_output=True)
            tray_close()

        popup('tray-popup-running')
        popup('tray-popup-stop', 'Stop Script')
        popup('tray-popup-stopall', 'Stop All Scripts')
        tray_open()
        ax_menu_click('Stop All Scripts')
        ax_menu_click('All (Including System)')
        time.sleep(2)
        log('windows after stopping scripts:', windows())
        popup('tray-popup')
        for nm, it in (('tray-popup-quick', 'Quick Load'), ('tray-popup-bot', 'Load Bot'), ('tray-popup-view', 'View'),
                       ('tray-popup-data', 'Data'), ('tray-popup-help', 'Help')):
            popup(nm, it)
        # Load Script: the file dialog
        tray_open(); ax_menu_click('Load Script')
        time.sleep(2)
        log('windows with the open dialog:', windows())
        sh.full('dialog-load-script')
        log('cancel the dialog:', se('click button "Cancel" of window "Load Script"'))
        time.sleep(1.5)
        if 'Load Script' in windows():
            osa('tell application "System Events" to key code 53')
            time.sleep(1)
        log('windows after the dialog:', windows())
        # History (View > History)
        tray_open(); ax_menu_click('View'); ax_menu_click('History')
        time.sleep(1.5)
        if 'History' in windows():
            front()
            sh.win('history-messages', 'History')
            g = geom('History')
            if g:
                click(g[0] + 140, g[1] + g[3] - 16); sh.win('history-fighters', 'History')
                click(g[0] + 230, g[1] + g[3] - 16); sh.win('history-computer', 'History')
                click(g[0] + 30, g[1] + g[3] - 16)
            log('history windows', windows())
            click(g[0] + 8 + 6, g[1] - 14) if False else osa('tell application "System Events" to tell process "twxp" to click (first button of window "History" whose subrole is "AXCloseButton")')
        else:
            log('no History window', windows())
        # Setup through the menu, every tab
        tray_open(); ax_menu_click('Setup')
        time.sleep(1.5)
        if 'Setup' in windows():
            front()
            sh.win('setup-server', 'Setup')
            for name, dx in (('setup-program', 151), ('setup-logging', 206), ('setup-autorun', 264)):
                rclick('Setup', dx, 40)
                sh.win(name, 'Setup')
            rclick('Setup', 332, 391)       # outer Cancel
            time.sleep(1)
            log('windows after Setup Cancel', windows())
        # About (Help > About) and License
        tray_open(); ax_menu_click('Help'); ax_menu_click('About')
        time.sleep(1.5)
        if 'About' in windows():
            front()
            sh.win('about', 'About')
            g = geom('About')
            if g:
                click(g[0] + 37, g[1] + 160)       # &License (the About window has no title bar)
                time.sleep(2)
                log('windows after License click:', windows())
                sh.full('license-full')
                if 'License Agreement' in windows():
                    sh.win('license', 'License Agreement')
                    g2 = geom('License Agreement')
                    log('license window geometry', g2)
                    osa('tell application "System Events" to tell process "twxp" to click (first button of window "License Agreement" whose subrole is "AXCloseButton")')
                    time.sleep(0.8)
                else:
                    log('no License window', windows())
                if 'About' in windows():
                    osa('tell application "System Events" to tell process "twxp" to click (first button of window "About" whose subrole is "AXCloseButton")')
        else:
            log('no About window', windows())
        t.join()
        # leave through the status item menu's Exit
        tray_open(); ax_menu_click('Exit')
        res['exit_rc_phase2'] = stop_wait(gui)
        log('phase2 exit through the status item menu:', res['exit_rc_phase2'])
        if res['exit_rc_phase2'] != 'exited':
            term(repo, out, 'exit-phase2', 'send:$', 'recv:1', 'send:x', 'recv:3')
            res['exit_rc_phase2b'] = stop_wait(gui)
    gui.kill()
    fake.terminate()
    res['seconds'] = round(time.time() - t0, 1)
    (out / 'session-result.json').write_text(json.dumps(res, indent=1))
    (out / 'session.log').write_text('\n'.join(LOG))
    log(json.dumps(res))


if __name__ == '__main__':
    main()
