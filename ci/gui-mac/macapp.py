"""Launching the .app the way a user does (open), so that it can be activated and scripted."""
import os
import shutil
import subprocess
import time
from pathlib import Path

APP = 'TWX Proxy DB.app'


def pids():
    r = subprocess.run(['pgrep', '-x', 'twxp'], capture_output=True, text=True)
    return [int(x) for x in r.stdout.split()]


class Running:
    def __init__(self, logfile):
        self.log = logfile
        self.t0 = time.time()
        self.pid = None
        for _ in range(100):
            p = pids()
            if p:
                self.pid = p[0]
                break
            time.sleep(0.1)

    def alive(self):
        return self.pid in pids()

    def wait(self, secs):
        t0 = time.time()
        while self.alive() and time.time() - t0 < secs:
            time.sleep(0.3)
        return not self.alive()

    def kill(self):
        if self.alive():
            os.kill(self.pid, 9)
            self.wait(5)


def launch(prog, app_src, env, tag, outdir, args=()):
    """copy the bundle next to the program files (the program dir is the folder holding the .app)
    and open it with the environment; stdout/stderr go to outdir/twxp-<tag>.log"""
    app = Path(prog) / APP
    if not app.exists():
        shutil.copytree(app_src, app, symlinks=True)
    for p in pids():
        os.kill(p, 9)
    log = Path(outdir) / ('twxp-%s.log' % tag)
    log.write_text('')
    cmd = ['open', '-n', str(app), '--stdout', str(log), '--stderr', str(log)]
    for k, v in env.items():
        cmd += ['--env', '%s=%s' % (k, v)]
    if args:
        cmd += ['--args'] + list(args)
    subprocess.run(cmd, check=True)
    return Running(log)


def activate():
    # an accessory (LSUIElement) app: ask it to activate by name; System Events cannot make it frontmost
    subprocess.run(['osascript', '-e', 'tell application "TWX Proxy DB" to activate'], capture_output=True)
    time.sleep(0.5)
