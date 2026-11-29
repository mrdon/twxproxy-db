#!/usr/bin/env python3
"""Container entry point of the live tests' GUI port (docker/compose.gui.yaml, service twx-port; PORT_KIND=gui).

The GUI counterpart of docker/twx-port/twx-port-entrypoint, in the twxg/gui-test image (Xvfb, openbox, xdotool):

  * fresh program dir /port/prog (data/ logs/ scripts/) laid out like the headless port's: the installer's Scripts tree
    plus TWX_EXTRA_SCRIPT_DIRS, the Qt6 GUI binary (/opt/twxp) and twxp.dll (as installed);
  * Xvfb :99 + openbox, the GUI started in /port/prog with the real clock;
  * the GUI is provisioned through its REAL Setup form with xdotool (tests/gui/replay_gui.py provision(), the same code
    as the GUI replay tests, extended with the stored-login fields): Name, server address/port, listening port,
    sectors, the prepared player's stored login (Use login script, Script, Login Name, Password, Game), inner OK
    (creates data/<name>.xdb), Program tab: Accept external connections + address, outer OK (opens the database, listens).
    The GUI has no command line for any of this, so nothing is passed as a switch;
  * /port/out/.ready once the GUI listens; stdout/stderr of the GUI go to /port/out/twxpd.stdout / twxpd.stderr (the
    names the harness reads for the headless port); SIGTERM stops the GUI.

Env: the same TWX_* names as the headless entry point (docker/compose.yaml).
"""
from __future__ import annotations

import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / 'tests' / 'gui'))
sys.path.insert(0, str(REPO / 'tests' / 'replay'))
import replay_gui as RG  # noqa: E402

PROG = Path('/port/prog')
OUT = Path('/port/out')
E = os.environ.get


def stage_scripts():
    src = Path('/corpus/scripts/twxp27-2.7.00a')
    dirs = [src] + [Path(d) for d in (E('TWX_EXTRA_SCRIPT_DIRS') or '').split(':') if d]
    for d in dirs:
        for f in sorted(d.iterdir()):
            if f.name == '_root':
                continue
            dst = PROG / 'scripts' / f.name
            if f.is_dir():
                shutil.copytree(f, dst, dirs_exist_ok=True)
            else:
                shutil.copy2(f, dst)


def main():
    shutil.rmtree(PROG, ignore_errors=True)
    for f in OUT.glob('twxpd.*'):
        f.unlink()
    (OUT / '.ready').unlink(missing_ok=True)
    OUT.mkdir(parents=True, exist_ok=True)
    for d in ('data', 'logs', 'scripts'):
        (PROG / d).mkdir(parents=True)
    stage_scripts()
    shutil.copy2('/opt/twxp', PROG / 'twxp')
    shutil.copy2(REPO / 'Source/TWX27/TWXP.dll', PROG / 'twxp.dll')
    os.makedirs('/tmp/xdg', mode=0o700, exist_ok=True)
    env = dict(os.environ, DISPLAY=':99', NO_AT_BRIDGE='1', XDG_RUNTIME_DIR='/tmp/xdg')
    os.environ.update(DISPLAY=':99')
    log = open(OUT / 'xvfb-openbox.log', 'w')
    xvfb = subprocess.Popen(['Xvfb', ':99', '-screen', '0', '1280x1024x24', '-nolisten', 'tcp'], stdout=log, stderr=subprocess.STDOUT)
    for _ in range(50):
        if subprocess.run(['xdpyinfo'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            break
        time.sleep(0.1)
    subprocess.Popen(['openbox'], stdout=log, stderr=subprocess.STDOUT, env=env)
    time.sleep(1)

    gui = subprocess.Popen([str(PROG / 'twxp')], cwd=str(PROG), env=env,
                           stdout=open(OUT / 'twxpd.stdout', 'w'), stderr=open(OUT / 'twxpd.stderr', 'w'))

    def stop(*_):
        if gui.poll() is None:
            gui.send_signal(signal.SIGTERM)
            try:
                gui.wait(timeout=10)
            except subprocess.TimeoutExpired:
                gui.kill()
        xvfb.terminate()
        sys.exit(0)
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    login = None
    if E('TWX_LOGIN_NAME'):
        login = dict(name=E('TWX_LOGIN_NAME'), password=E('TWX_LOGIN_PASSWORD', ''), game=E('TWX_LOGIN_GAME', ''),
                     use_login=E('TWX_USE_LOGIN', '0') == '1', script=E('TWX_LOGIN_SCRIPT', ''))
    err = RG.provision('linux', OUT, E('TWX_EXTERNAL_ADDRESS') if E('TWX_ACCEPT_EXTERNAL', '1') == '1' else '',
                       name=E('TWX_DB', 'test'), host=E('TWX_SERVER_HOST', 'twgs'), port=E('TWX_SERVER_PORT', '23'),
                       listen=E('TWX_LISTEN_PORT', '2300'), sectors=E('TWX_SECTORS', '1000'), login=login)
    if err:
        print('[twx-port-gui] provisioning failed: %s' % err, file=sys.stderr, flush=True)
        sys.exit(1)
    port = int(E('TWX_LISTEN_PORT', '2300'))
    t0 = time.time()
    while not RG.PL.listening(port):
        if gui.poll() is not None or time.time() - t0 > 60:
            RG.shot(OUT, 'not-listening')
            print('[twx-port-gui] GUI did not listen (rc=%s)' % gui.poll(), file=sys.stderr, flush=True)
            sys.exit(1)
        time.sleep(0.1)
    (OUT / '.ready').touch()
    print('[twx-port-gui] READY listening on :%d (twxp pid %d)' % (port, gui.pid), flush=True)
    rc = gui.wait()
    print('[twx-port-gui] GUI exited rc=%s' % rc, flush=True)
    sys.exit(rc)


if __name__ == '__main__':
    main()
