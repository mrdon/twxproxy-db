#!/usr/bin/env python3
"""Tray icon, program files, --user-data, the trace-note dialog and script loading of the GUI
program (Qt6).

    python3 tests/gui/tray_gui.py [--out test-results/phase4/tray-gui] [--bin out/bin/...] [--only CASE]

One twxg/gui-test container (Xvfb, openbox, stalonetray at +0+0 with 24 px icons); per case a
fresh program directory, the program started, driven with xdotool and left through the tray
menu's Exit. Nothing is compared with the original here: these are the port's own rules
(docs/decisions.md 2026-11-29).

  fresh       binary and twxp.dll, nothing else: the Welcome box, then Setup. The tray slot shows
              an icon (more than one colour; the empty slot before the start is one flat colour,
              which is what the program showed before commit d89b6e5), and Setup shows the icon
              of twxp.dll. XDG_DATA_HOME is set and stays untouched (no --user-data: the program
              directory is the executable's).
  no-dll      the same without twxp.dll: the program starts, the tray shows the program's own
              icon (TWXP.res), Setup's icon box stays empty.
  user-data   binary and twxp.dll in an install directory, started from another directory with
              --user-data: the Welcome box; data/, scripts/, logs/ and on exit TWX2401.dat and
              twxp.cfg are made in $XDG_DATA_HOME/twxproxy (mode 0700); the install directory
              gets nothing new; the tray shows an icon and Setup the icon of the install
              directory's twxp.dll.
  user-env    the same install and data directory again with TWXP_USER_DATA=1 instead of the
              option: no Welcome box (data/ is there), the settings file is written there again.
  trace-note  TWXP_TRACE=trace.jsonl: the tray menu's "Add trace note..." (mnemonic n) opens the
              input box; a typed note confirmed with Enter is one `note` record with source `gui`
              and the text; a second one cancelled with Escape, and an empty one confirmed, write
              nothing.
  menu-state  the tray menu follows the program's state whenever it is shown (the original sets
              it when the menu pops up, FormMain.popupShown; the Qt tray never raises that event).
              A database is made through Setup (server = tests/gui/fake_server.py). The first
              menu row (Connect) is pictured before connecting, after a terminal connected with
              `$ c`, and after choosing the row by its mnemonic c (Disconnect): it must change,
              and change back, and the server connection must be gone. Then a script is started
              from a terminal: the menu grows by the two Stop rows, and is the first size again
              after Stop All Scripts > All.
  load-script the tray menu's Load Script file dialog and Quick Load hand core the logical
              (Windows-style) name of the file, as the original hands it the Windows path
              (docs/decisions.md 2026-11-29 "Native paths"; the original's messages for
              C:\\TWX27\\Scripts\\x.ts are in docs/status.md "Phase 4 verifier run 1"). The
              program directory is /tmp/prog, its scripts tests/gui/scripts_load. A terminal is
              connected and everything it receives is read. (1) The dialog opens with the
              original's default name script.ts in it: Enter alone loads scripts/script.ts.
              (2) mybot.ts typed with xdotool: a name with "bot" in it goes through the bot
              loader. (3) Quick Load > Misc > first row (aquick.ts). Every "Loading and compiling
              script:" line names \\tmp\\prog\\scripts\\<file>, the scripts run,
              listActiveScripts gives the bare file names, and the run-time error of script.ts
              names 'SCRIPT.TS'. The Stop Script submenu is pictured (it shows the same short
              names).

  signals     SIGTERM, SIGHUP and SIGINT (one program run each, Setup open, as a desktop logout finds it)
              end the program through the normal exit path: status 0 and the settings file written
              (as the tray Exit); SIGUSR1, SIGUSR2, SIGALRM and SIGPIPE are ignored (still running).
  ro-dir      a program directory the user cannot write to: one error box that names the directory
              and (not on Windows) points to --user-data, the same line on stderr, exit status 2.
  user-data-fail  --user-data with an unwritable data home: the same box and line, exit status 2.

  license     Help > About > License opens the text scrolled to its end, as the original does
              (tests/gui/reference): the last text line ("END OF TERMS AND CONDITIONS") is in view
              with black below it, not the top of the text running to the bottom edge.

Screenshots of every step are kept in the output directory. --bin with the GTK2 build runs the
cases that do not depend on Qt's window geometry (menu-state, trace-note).
"""
import argparse
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / 'tests' / 'lib'))
import slots  # noqa: E402  (host-wide limit on Xvfb containers)
BIN = 'out/bin/linux-x86_64/twxp-qt6'
DLL = REPO / 'Source/TWX27/TWXP.dll'
TRAY = '24x24+0+0'             # stalonetray's one slot
# Setup's TrayImage (32x32 at 249,272 of the Setup window's client area on Qt6, measured on a
# screenshot; gui/FormSetup.lfm: 224,167 on its page), with a margin of 2
SETUP_ICON = '36x36+247+270'
NOTE = 'tray note 4711: looks wrong here'
ENV = dict(TWXP_FAKE_NOW='2026-03-14 12:00:00', TWXP_TEST_MODE='1', NO_AT_BRIDGE='1')


def sh(*c):
    return subprocess.run(list(c), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True).stdout


def key(*k):
    sh('xdotool', 'key', '--delay', '120', *k)
    time.sleep(0.4)


def wait_win(title, seconds=20):
    """the id of a visible window with exactly this title, or ''"""
    for _ in range(int(seconds * 5)):
        w = sh('xdotool', 'search', '--onlyvisible', '--name', '^%s$' % title).split()
        if w:
            return w[-1]
        time.sleep(0.2)
    return ''


def gone(title, seconds=5):
    for _ in range(int(seconds * 5)):
        if not sh('xdotool', 'search', '--onlyvisible', '--name', '^%s$' % title).split():
            return True
        time.sleep(0.2)
    return False


def activate(w):
    sh('xdotool', 'windowactivate', '--sync', w)
    time.sleep(0.3)


def colours(png, crop):
    """number of different colours in a crop of a screenshot"""
    return int(sh('convert', str(png), '-crop', crop, '+repage', '-format', '%k', 'info:').strip() or 0)


def shot(out, name):
    sh('xdotool', 'mousemove', '1200', '1000')
    time.sleep(0.5)
    p = out / (name + '.png')
    sh('import', '-window', 'root', str(p))
    return p


def setup_icon_colours(out, name, w):
    """colours in the Setup form's tray icon box (1 = empty)"""
    x = sh('xwininfo', '-id', w)
    qx = int(x.split('Absolute upper-left X:')[1].split()[0])
    qy = int(x.split('Absolute upper-left Y:')[1].split()[0])
    p = shot(out, name + '-setup')
    cw, ch, cx, cy = SETUP_ICON.replace('x', '+').split('+')
    return colours(p, '%sx%s+%d+%d' % (cw, ch, qx + int(cx), qy + int(cy)))


def tray_menu(k):
    sh('xdotool', 'mousemove', '12', '12', 'click', '3')
    time.sleep(1)
    key(k)


def tray_exit(p, out, name):
    tray_menu('x')
    try:
        return p.wait(timeout=20)
    except subprocess.TimeoutExpired:
        shot(out, name + '-stuck')
        p.kill()
        return 'killed'


def start(out, name, cwd, argv, env):
    logf = open(out / (name + '.log'), 'w')
    return subprocess.Popen(argv, cwd=str(cwd), env=dict(os.environ, **ENV, **env), stdout=logf,
                            stderr=subprocess.STDOUT)


def fresh_dir(path, dll=True):
    shutil.rmtree(path, ignore_errors=True)
    path.mkdir(parents=True)
    shutil.copy(REPO / ARGS.bin, path / 'twxp')
    if dll:
        shutil.copy(DLL, path / 'twxp.dll')
    return path


def listing(path):
    return sorted(str(f.relative_to(path)) for f in path.rglob('*'))


def case_plain(out, name, dll):
    """fresh / no-dll: the program directory is the executable's"""
    r = {}
    prog = fresh_dir(Path('/tmp/prog'), dll)
    xdg = Path('/tmp/xdg-unused')
    shutil.rmtree(xdg, ignore_errors=True)
    r['empty_tray_colours'] = colours(shot(out, name + '-before'), TRAY)
    p = start(out, name, prog, ['./twxp'], {'XDG_DATA_HOME': str(xdg)})
    w = wait_win('Information')
    r['welcome'] = bool(w)
    if w:
        activate(w)
        key('Return')
    w = wait_win('Setup')
    r['setup'] = bool(w)
    time.sleep(1)
    r['tray_colours'] = colours(shot(out, name + '-tray'), TRAY)
    r['setup_icon_colours'] = setup_icon_colours(out, name, w) if w else 0
    r['rc'] = tray_exit(p, out, name)
    r['data_dir'] = (prog / 'data').is_dir()
    r['settings_saved'] = (prog / 'TWX2401.dat').is_file()
    r['xdg_untouched'] = not xdg.exists()
    ok = (r['empty_tray_colours'] == 1 and r['welcome'] and r['setup'] and r['tray_colours'] > 1 and r['rc'] == 0 and
          r['data_dir'] and r['settings_saved'] and r['xdg_untouched'] and
          ((r['setup_icon_colours'] > 1) if dll else (r['setup_icon_colours'] == 1)))
    return ok, r


def case_user_data(out, name, by_env):
    """user-data / user-env: a read-only style install, the data in $XDG_DATA_HOME/twxproxy"""
    r = {}
    inst = Path('/tmp/inst')
    xdg = Path('/tmp/xdg')
    data = xdg / 'twxproxy'
    if not by_env:
        fresh_dir(inst)
        shutil.rmtree(xdg, ignore_errors=True)
    before = listing(inst)
    cwd = Path('/tmp/elsewhere')
    cwd.mkdir(exist_ok=True)
    env = {'XDG_DATA_HOME': str(xdg)}
    argv = [str(inst / 'twxp')]
    if by_env:
        env['TWXP_USER_DATA'] = '1'
        os.utime(data / 'TWX2401.dat', (0, 0))    # proves below that the program wrote it again
    else:
        argv.append('--user-data')
    p = start(out, name, cwd, argv, env)
    if by_env:
        r['welcome'] = bool(wait_win('Information', 3))
        w = wait_win('Setup')
    else:
        w = wait_win('Information')
        r['welcome'] = bool(w)
        if w:
            activate(w)
            key('Return')
        w = wait_win('Setup')
    r['setup'] = bool(w)
    time.sleep(1)
    r['tray_colours'] = colours(shot(out, name + '-tray'), TRAY)
    r['setup_icon_colours'] = setup_icon_colours(out, name, w) if w else 0
    r['rc'] = tray_exit(p, out, name)
    r['data_listing'] = listing(data) if data.is_dir() else []
    r['data_mode'] = oct(stat.S_IMODE(data.stat().st_mode)) if data.is_dir() else ''
    r['install_unchanged'] = listing(inst) == before
    r['cwd_untouched'] = listing(cwd) == []
    r['settings_written'] = (data / 'TWX2401.dat').is_file() and (data / 'TWX2401.dat').stat().st_mtime > 0
    ok = (r['welcome'] == (not by_env) and r['setup'] and r['tray_colours'] > 1 and r['setup_icon_colours'] > 1 and
          r['rc'] == 0 and r['install_unchanged'] and r['cwd_untouched'] and r['settings_written'] and
          r['data_mode'] == '0o700' and
          all(n in r['data_listing'] for n in ('data', 'scripts', 'logs', 'TWX2401.dat', 'twxp.cfg')))
    return ok, r


def as_nobody(argv):
    """run as an unprivileged user: root, which this container runs as, can write anywhere"""
    return ['setpriv', '--reuid=65534', '--regid=65534', '--clear-groups'] + argv


def case_signals(out, name):
    r = {}
    ok = True
    for sig in ('TERM', 'HUP', 'INT'):
        prog = fresh_dir(Path('/tmp/prog'))
        (prog / 'data').mkdir()
        p = start(out, name + '-' + sig, prog, ['./twxp'], {})
        w = wait_win('Setup')
        time.sleep(1)
        alive = p.poll() is None
        for ign in ('USR1', 'USR2', 'ALRM', 'PIPE'):
            sh('kill', '-' + ign, str(p.pid))
        time.sleep(1)
        r[sig + '_ignored_ok'] = alive and p.poll() is None and bool(w)
        sh('kill', '-' + sig, str(p.pid))
        try:
            rc = p.wait(timeout=20)
        except subprocess.TimeoutExpired:
            shot(out, name + '-' + sig + '-stuck')
            p.kill()
            rc = 'killed'
        r[sig + '_rc'] = rc
        r[sig + '_saved'] = (prog / 'TWX2401.dat').is_file() and (prog / 'twxp.cfg').is_file()
        ok = ok and r[sig + '_ignored_ok'] and rc == 0 and r[sig + '_saved']
    return ok, r


def case_license(out, name):
    r = {}
    prog = fresh_dir(Path('/tmp/prog'))
    (prog / 'data').mkdir()
    p = start(out, name, prog, ['./twxp'], {})
    w = wait_win('Setup')
    r['setup'] = bool(w)
    if w:
        activate(w)
        key('Escape')
        activate(w)
        key('alt+c')
    time.sleep(1)
    tray_menu('h')
    key('a')
    aw = wait_win('About', 10)
    r['about'] = bool(aw)
    lw = ''
    if aw:
        activate(aw)
        key('alt+l')
        lw = wait_win('License Agreement', 10)
    r['license'] = bool(lw)
    if lw:
        time.sleep(1)
        png = shot(out, name)
        x = sh('xwininfo', '-id', lw)
        qx = int(x.split('Absolute upper-left X:')[1].split()[0])
        qy = int(x.split('Absolute upper-left Y:')[1].split()[0])
        # the memo is the top 281 px of the client area: text in rows 200..250, black in its last 10
        r['bottom_strip_colours'] = colours(png, '440x10+%d+%d' % (qx + 4, qy + 266))
        r['top_strip_colours'] = colours(png, '440x50+%d+%d' % (qx + 4, qy + 200))
        activate(lw)
        key('alt+o')
    if aw:
        activate(aw)
        key('alt+c')
    tray_exit(p, out, name)
    # at the end of the text: the last line is in view and black is below it (top strip: text)
    ok = r['setup'] and r['about'] and r['license'] and r.get('top_strip_colours', 0) > 1 and \
        r.get('bottom_strip_colours', 0) == 1
    return ok, r


def refusal(out, name, argv, env, cwd, must):
    r = {}
    p = start(out, name, cwd, as_nobody(argv), dict(env, HOME='/tmp/nobody-home'))
    w = wait_win('Error', 15)
    r['box'] = bool(w)
    shot(out, name + '-box')
    if w:
        activate(w)
        key('Return')
    try:
        r['rc'] = p.wait(timeout=15)
    except subprocess.TimeoutExpired:
        p.kill()
        r['rc'] = 'killed'
    log = (out / (name + '.log')).read_text(errors='replace')
    r['stderr_lines'] = sum(1 for ln in log.splitlines() if ln.startswith('twxp: '))
    r['stderr_names'] = all(m in log for m in must)
    ok = r['box'] and r['rc'] == 2 and r['stderr_lines'] == 1 and r['stderr_names']
    return ok, r


def case_ro_dir(out, name):
    prog = fresh_dir(Path('/tmp/prog'))
    os.chmod(prog, 0o555)
    os.chmod(prog / 'twxp', 0o755)
    return refusal(out, name, ['./twxp'], {}, prog, ['/tmp/prog', '--user-data'])


def case_user_data_fail(out, name):
    inst = fresh_dir(Path('/tmp/inst'))
    xdg = Path('/tmp/xdg-ro')
    shutil.rmtree(xdg, ignore_errors=True)
    xdg.mkdir()
    os.chmod(xdg, 0o555)
    cwd = Path('/tmp/elsewhere')
    cwd.mkdir(exist_ok=True)
    os.chmod(cwd, 0o777)
    os.chmod(inst, 0o755)
    return refusal(out, name, [str(inst / 'twxp'), '--user-data'], {'XDG_DATA_HOME': str(xdg)}, cwd,
                   ['--user-data', '/tmp/xdg-ro/twxproxy'])


def notes(trace):
    got = []
    if trace.is_file():
        for line in trace.read_text(errors='replace').splitlines():
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if rec.get('ev') == 'note':
                got.append(rec)
    return got


def open_note_box(out, name):
    tray_menu('n')
    w = wait_win('Add trace note', 10)
    shot(out, name)
    if w:
        activate(w)
    return w


def case_trace_note(out, name):
    r = {}
    prog = fresh_dir(Path('/tmp/prog'))
    (prog / 'data').mkdir()
    trace = prog / 'trace.jsonl'
    p = start(out, name, prog, ['./twxp'], {'TWXP_TRACE': 'trace.jsonl'})
    w = wait_win('Setup')
    r['setup'] = bool(w)
    time.sleep(1)
    # 1. a note, confirmed
    w = open_note_box(out, name + '-box')
    r['box'] = bool(w)
    if w:
        sh('xdotool', 'type', '--delay', '40', NOTE)
        time.sleep(0.3)
        shot(out, name + '-typed')
        key('Return')
        r['box_closed'] = gone('Add trace note')
    time.sleep(0.5)
    got = notes(trace)
    r['notes_after_ok'] = got
    ok = (r['setup'] and r['box'] and r.get('box_closed') and len(got) == 1 and got[0].get('source') == 'gui' and
          got[0].get('text') == NOTE and got[0].get('len') == len(NOTE))
    # 2. a note, cancelled
    w = open_note_box(out, name + '-box2')
    r['box2'] = bool(w)
    if w:
        sh('xdotool', 'type', '--delay', '40', 'never written')
        time.sleep(0.3)
        key('Escape')
        r['box2_closed'] = gone('Add trace note')
    time.sleep(0.5)
    r['notes_after_cancel'] = len(notes(trace))
    # 3. an empty note, confirmed
    w = open_note_box(out, name + '-box3')
    r['box3'] = bool(w)
    if w:
        key('Return')
        r['box3_closed'] = gone('Add trace note')
    time.sleep(0.5)
    r['notes_after_empty'] = len(notes(trace))
    r['rc'] = tray_exit(p, out, name)
    if trace.is_file():
        shutil.copy(trace, out / (name + '.jsonl'))
    ok = bool(ok and r['box2'] and r.get('box2_closed') and r['notes_after_cancel'] == 1 and r['box3'] and
              r.get('box3_closed') and r['notes_after_empty'] == 1 and r['rc'] == 0)
    return ok, r


def menu_shot(out, name, then=None):
    """open the tray menu and picture it: (signature of its first row, its height). `then`: a key
    to press in the open menu instead of closing it"""
    base = shot(out, name + '-base')
    sh('xdotool', 'mousemove', '12', '12', 'click', '3')
    time.sleep(1.2)
    p = out / (name + '.png')
    sh('import', '-window', 'root', str(p))
    g = sh('convert', str(base), str(p), '-compose', 'difference', '-composite', '-threshold', '0', '-trim',
           '-format', '%w %h %X %Y', 'info:').replace('+', ' ').split()
    if then:
        key(then)
        time.sleep(1)
    key('Escape')
    if len(g) != 4:
        return '', 0
    w, h, x, y = (int(v) for v in g)
    row = sh('convert', str(p), '-crop', '%dx20+%d+%d' % (w, x, y + 2), '+repage', '-format', '%#', 'info:').strip()
    return row, h


def diff_box(a, b):
    """[w, h, x, y] of the box around everything that differs between two screenshots ([] = nothing)"""
    g = sh('convert', str(a), str(b), '-compose', 'difference', '-composite', '-threshold', '0', '-trim',
           '-format', '%w %h %X %Y', 'info:').replace('+', ' ').split()
    return [int(v) for v in g] if len(g) == 4 else []


def server_connections():
    """established TCP connections to the fake server's port"""
    n = 0
    for ln in open('/proc/net/tcp').read().splitlines()[1:]:
        f = ln.split()
        if f[3] == '01' and int(f[2].split(':')[1], 16) == 2002:
            n += 1
    return n


def wait_for(cond, seconds):
    for _ in range(int(seconds * 5)):
        if cond():
            return True
        time.sleep(0.2)
    return False


def term(out, name, *steps):
    return subprocess.Popen(['python3', str(REPO / 'tests/gui/term.py'), '--port', '2300', '--out',
                             str(out / name)] + list(steps), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def make_database(w):
    """in the Setup window w (first start): database `test`, server 127.0.0.1:2002, listening on 2300"""
    activate(w)
    # as tests/gui/gui_session.sh: Name, Server address, Server Port, (RLogin), Listening Port, Sectors
    for keys, text in ((['ctrl+a'], 'test'), (['Tab', 'ctrl+a'], '127.0.0.1'), (['Tab', 'ctrl+a'], '2002'),
                       (['Tab', 'Tab', 'ctrl+a'], '2300'), (['Tab', 'ctrl+a'], '1000')):
        key(*keys)
        sh('xdotool', 'type', '--delay', '60', text)
    key('alt+o')
    time.sleep(1)
    key('alt+o')


def case_menu_state(out, name):
    r = {}
    prog = fresh_dir(Path('/tmp/prog'))
    shutil.copytree(REPO / 'tests/gui/scripts', prog / 'scripts')
    srv = subprocess.Popen(['python3', str(REPO / 'tests/gui/fake_server.py'), '--port', '2002'],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    p = start(out, name, prog, ['./twxp'], {})
    terms = []
    try:
        w = wait_win('Information')
        if w:
            activate(w)
            key('Return')
        w = wait_win('Setup')
        r['setup'] = bool(w)
        if not w:
            return False, r
        make_database(w)
        r['database'] = (prog / 'data' / 'test.xdb').is_file()
        r['setup_closed'] = gone('Setup', 10)
        time.sleep(1)
        # 1. not connected
        row_a, h_a = menu_shot(out, name + '-1-idle')
        r['menu_height_idle'] = h_a
        # 2. connected (from a terminal: nothing here depends on the menu)
        terms.append(term(out, name + '-term', 'recv:2', 'send:$', 'recv:1.5', 'send:c', 'recv:300'))
        r['connected'] = wait_for(lambda: server_connections() >= 1, 15)
        time.sleep(1)
        row_b, h_b = menu_shot(out, name + '-2-connected')
        r['row_changes_when_connected'] = bool(row_a) and bool(row_b) and row_a != row_b
        # 3. the row's mnemonic c is Disconnect now
        menu_shot(out, name + '-3-disconnect', then='c')
        r['disconnected_by_menu'] = wait_for(lambda: server_connections() == 0, 10)
        time.sleep(1)
        row_c, h_c = menu_shot(out, name + '-4-idle-again')
        r['row_back_when_disconnected'] = bool(row_c) and row_c == row_a
        # 4. a running script: the Stop rows
        terms.append(term(out, name + '-term2', 'recv:2', 'send:$', 'recv:1', 'send:s', 'recv:1', 'send:s', 'recv:1',
                          'send:gui_window\\r', 'recv:300'))
        r['script_window'] = bool(wait_win('Test Window', 20))
        time.sleep(1)
        row_d, h_d = menu_shot(out, name + '-5-script')
        r['menu_height_script'] = h_d
        sh('xdotool', 'mousemove', '12', '12', 'click', '3')
        time.sleep(1)
        key('a')
        key('a')
        r['script_stopped'] = gone('Test Window', 10)
        time.sleep(1)
        row_e, h_e = menu_shot(out, name + '-6-stopped')
        r['menu_height_stopped'] = h_e
        r['rc'] = tray_exit(p, out, name)
    finally:
        for t in terms:
            t.kill()
        srv.kill()
    ok = (r['database'] and r['setup_closed'] and r['connected'] and r['row_changes_when_connected'] and
          r['disconnected_by_menu'] and r['row_back_when_disconnected'] and r['script_window'] and
          h_a > 0 and h_b == h_a and h_d > h_a and r['script_stopped'] and h_e == h_a and r['rc'] == 0)
    return ok, r


def term_text(d):
    """what a term.py session has received so far (its finished recv steps), escape sequences removed"""
    raw = b''.join(f.read_bytes() for f in sorted(Path(d).glob('*-recv.bin')))
    return re.sub(rb'\x1b\[[0-9;]*[A-Za-z]', b'', raw).decode('latin-1').replace('\r', '')


def load_dialog(out, name, text=None):
    """tray menu > Load Script; `text` typed over the file name (None: the name the dialog came up
    with), Enter. TRUE when the dialog opened and closed again"""
    tray_menu('l')
    w = wait_win('Load Script', 10)
    if not w:
        shot(out, name + '-no-dialog')
        return False
    activate(w)
    time.sleep(0.5)
    if text is not None:
        key('ctrl+a')
        sh('xdotool', 'type', '--delay', '60', text)
        time.sleep(0.3)
    shot(out, name)
    key('Return')
    closed = gone('Load Script', 10)
    if not closed:
        shot(out, name + '-still-open')
        key('Escape')
        key('Escape')
    return closed


def case_load_script(out, name):
    r = {}
    prog = fresh_dir(Path('/tmp/prog'))
    shutil.copytree(REPO / 'tests/gui/scripts_load', prog / 'scripts')
    logical = '\\tmp\\prog\\scripts\\'
    srv = subprocess.Popen(['python3', str(REPO / 'tests/gui/fake_server.py'), '--port', '2002'],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    p = start(out, name, prog, ['./twxp'], {})
    terms = []
    tdir = out / (name + '-term')
    shutil.rmtree(tdir, ignore_errors=True)

    def seen(text, seconds=15):
        return wait_for(lambda: text in term_text(tdir), seconds)

    try:
        w = wait_win('Information')
        if w:
            activate(w)
            key('Return')
        w = wait_win('Setup')
        r['setup'] = bool(w)
        if not w:
            return False, r
        make_database(w)
        r['database'] = (prog / 'data' / 'test.xdb').is_file()
        r['setup_closed'] = gone('Setup', 10)
        time.sleep(1)
        terms.append(term(out, name + '-term', *(['recv:1'] * 99)))
        r['terminal'] = seen('Press $ to activate terminal menu')
        # 1. the dialog's own default name
        r['default_dialog'] = load_dialog(out, name + '-1-default')
        r['default_loading'] = seen('Loading and compiling script: %sscript.ts\n' % logical)
        r['default_ran'] = seen('script.ts running', 5)
        r['default_listed'] = seen('[script.ts]', 5)
        r['default_runtime_error'] = seen("Script run-time error in 'SCRIPT.TS': Division by zero", 5)
        r['default_terminated'] = seen('Script terminated: %sscript.ts\n' % logical, 5)
        # 2. a typed name with "bot" in it
        r['bot_dialog'] = load_dialog(out, name + '-2-bot', 'mybot.ts')
        r['bot_loading'] = seen('Loading and compiling script: %smybot.ts\n' % logical)
        r['bot_ran'] = seen('mybot running', 5)
        r['bot_listed'] = seen('[mybot.ts]', 5)
        # the Stop Script submenu, for the record
        sh('xdotool', 'mousemove', '12', '12', 'click', '3')
        time.sleep(1)
        key('s')
        shot(out, name + '-3-stop-menu')
        key('Escape')
        key('Escape')
        # 3. Quick Load > Misc > the first script
        sh('xdotool', 'mousemove', '12', '12', 'click', '3')
        time.sleep(1)
        # (the keyboard opens the Quick Load submenu but does not get into it on Qt: the rows are
        # found by what each step adds to the screen, and reached with the mouse as a user does)
        menu = shot(out, name + '-4-menu')
        key('q')
        sub = shot(out, name + '-5-quick')
        g = diff_box(menu, sub)            # the Quick Load row and, right of it, the one-row submenu (Misc)
        r['quick_boxes'] = [g]
        if g:
            edge = g[2] + g[0]             # right edge of the Misc submenu
            sh('xdotool', 'mousemove', str(edge - 40), str(g[3] + g[1] // 2))
            time.sleep(1.5)
            rows = out / (name + '-6-quick-misc.png')
            sh('import', '-window', 'root', str(rows))
            g = diff_box(sub, rows)        # the Misc row and, right of it, its scripts
            r['quick_boxes'].append(g)
            if g and g[2] + g[0] > edge:
                sh('xdotool', 'mousemove', str((edge + g[2] + g[0]) // 2), str(g[3] + 11), 'click', '1')
        r['quick_loading'] = seen('Loading and compiling script: %saquick.ts\n' % logical)
        if not r['quick_loading']:   # leave no menu open for the exit below
            key('Escape', 'Escape', 'Escape')
        r['quick_ran'] = seen('aquick running', 5)
        r['quick_listed'] = seen('{mybot.ts}', 5) and seen('{aquick.ts}', 5)
        time.sleep(1)
        r['loading_lines'] = [ln for ln in term_text(tdir).split('\n') if 'Loading and compiling script' in ln]
        r['rc'] = tray_exit(p, out, name)
    finally:
        for t in terms:
            t.kill()
        srv.kill()
        (out / (name + '-terminal.txt')).write_text(term_text(tdir))
    ok = (all(r.get(k) for k in ('database', 'setup_closed', 'terminal', 'default_dialog', 'default_loading',
                                 'default_ran', 'default_listed', 'default_runtime_error', 'default_terminated',
                                 'bot_dialog', 'bot_loading', 'bot_ran', 'bot_listed', 'quick_loading', 'quick_ran',
                                 'quick_listed')) and
          len(r['loading_lines']) == 3 and not any('/' in ln for ln in r['loading_lines']) and r['rc'] == 0)
    return ok, r


CASES = {
    'fresh': lambda out: case_plain(out, 'fresh', True),
    'no-dll': lambda out: case_plain(out, 'no-dll', False),
    'user-data': lambda out: case_user_data(out, 'user-data', False),
    'user-env': lambda out: case_user_data(out, 'user-env', True),
    'trace-note': lambda out: case_trace_note(out, 'trace-note'),
    'menu-state': lambda out: case_menu_state(out, 'menu-state'),
    'license': lambda out: case_license(out, 'license'),
    'signals': lambda out: case_signals(out, 'signals'),
    'ro-dir': lambda out: case_ro_dir(out, 'ro-dir'),
    'user-data-fail': lambda out: case_user_data_fail(out, 'user-data-fail'),
    'load-script': lambda out: case_load_script(out, 'load-script'),
}


def inner(out):
    out = Path(out)
    os.environ['DISPLAY'] = ':99'
    subprocess.Popen(['Xvfb', ':99', '-screen', '0', '1280x1024x24', '-nolisten', 'tcp'],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1)
    subprocess.Popen(['openbox'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.Popen(['stalonetray', '--geometry', '1x1+0+0', '-i', '24', '--kludges=force_icons_size'],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1)
    rows = {}
    try:
        for name, fn in CASES.items():
            if ARGS.only and name not in ARGS.only:
                continue
            try:
                ok, detail = fn(out)
            except Exception as e:  # a case that cannot run is a failed case, not a lost report
                ok, detail = False, {'error': repr(e)}
            sh('pkill', '-x', 'twxp')
            sh('pkill', '-f', 'fake_server.py')
            sh('pkill', '-f', 'term.py')
            rows[name] = {'pass': ok, 'detail': detail}
            print('%s %-11s %s' % ('PASS' if ok else 'FAIL', name, json.dumps(detail)), flush=True)
        (out / 'report.json').write_text(json.dumps(rows, indent=1))
    finally:
        uid, gid = (int(x) for x in os.environ.get('HOST_IDS', '0:0').split(':'))
        for f in out.iterdir():
            os.lchown(f, uid, gid)
        os.lchown(out, uid, gid)
    return bool(rows) and all(r['pass'] for r in rows.values())


def main():
    global ARGS
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default='test-results/phase4/tray-gui')
    ap.add_argument('--bin', default=BIN, help='the Qt6 GUI binary, relative to the repo')
    ap.add_argument('--only', action='append', choices=sorted(CASES), help='run only this case (repeatable)')
    ap.add_argument('--inner', action='store_true')
    ARGS = ap.parse_args()
    if ARGS.inner:
        sys.exit(0 if inner('/work/' + ARGS.out) else 1)
    os.makedirs(ARGS.out, exist_ok=True)
    cmd = ['python3', '-u', '/work/tests/gui/tray_gui.py', '--inner', '--out', ARGS.out, '--bin', ARGS.bin]
    for c in ARGS.only or []:
        cmd += ['--only', c]
    with slots.slots(1, 'gui tray'):
        r = subprocess.run(['docker', 'run', '--rm', '--name', 'twxg-tray-%d' % os.getpid(), '-v', '%s:/work' % REPO,
                            '-w', '/work', '-e', 'HOST_IDS=%d:%d' % (os.getuid(), os.getgid()), 'twxg/gui-test'] + cmd)
    print('GUI tray, user data and trace note: %s -> %s' % ('PASS' if r.returncode == 0 else 'FAIL', ARGS.out))
    sys.exit(r.returncode)


if __name__ == '__main__':
    main()
