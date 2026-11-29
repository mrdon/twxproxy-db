"""Private compose stacks for the scenario script tests (host side, stdlib only).

One Stack = one proxy (the original under Wine, or the port's twxpd) + its own TWGS + recording tap + runner, under
the compose project  twxpar-<run>-<scenario>-<side>  (tests/harness/par.py owns the cleanup). Nothing publishes a
port and the shared `twx` project is never touched.

A Stack serves several cases one after the other: `prepare(case_files)` restores the TWGS scenario, re-creates the
proxy container (fresh program directory = fresh database and settings, from the baked/stored-login snapshot) and
stages the script tree; `exec_runner(...)` runs the session inside the runner container; `collect(dst)` copies the
proxy's files out. The proxy and TWGS are independent between cases: the proxy container is replaced and TWGS is
restored from its scenario snapshot (about a second).
"""
from __future__ import annotations

import os
import subprocess
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
COMPOSE = REPO / 'docker' / 'compose.yaml'
COMPOSE_GUI = REPO / 'docker' / 'compose.gui.yaml'      # PORT_KIND=gui: twx-port = the Lazarus GUI under Xvfb
ORACLE_DIR = '/wine/drive_c/TWX27'
PORT_DIR = '/port/prog'


def sh(args, check=False, timeout=None, **kw):
    return subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout, check=check, **kw)


class Stack:
    def __init__(self, run, scenario: str, side: str, livedir: Path, creds: dict, stage_dir: Path, log):
        self.run, self.scenario, self.side = run, scenario, side
        self.proj = run.project('%s-%s' % (scenario, side))
        self.live = livedir
        self.live.mkdir(parents=True, exist_ok=True)
        self.creds = creds
        self.stage_dir = stage_dir
        self.log = log
        self.svc = 'twx-original' if side == 'oracle' else 'twx-port'
        self.progdir = ORACLE_DIR if side == 'oracle' else PORT_DIR

    # ---- compose plumbing
    def env(self):
        e = dict(os.environ)
        for k in ('TWX_PORT_BIN', 'TWX_PORT_GUI_BIN'):
            if os.environ.get(k):
                e[k] = os.environ[k]
        e.update(HOST_UID=str(os.getuid()), HOST_GID=str(os.getgid()), TWX_LIVE_DIR=str(self.live), TWX_UPSTREAM='twgs-tap',
                 TWX_PORT_EXTRA_SCRIPTS='/live/stage-scripts', TWX_LOGIN_NAME=self.creds.get('name', ''),
                 TWX_LOGIN_PASSWORD=self.creds.get('password', ''), TWX_LOGIN_GAME=self.creds.get('game', 'A'),
                 TWX_USE_LOGIN='1' if self.creds.get('use_login') else '0', TWX_LOGIN_SCRIPT=self.creds.get('login_script', ''))
        return e

    def dc(self, *args, check=False, timeout=None):
        files = ['-f', str(COMPOSE)] + (['-f', str(COMPOSE_GUI)] if os.environ.get('PORT_KIND') == 'gui' else [])
        return sh(['docker', 'compose', *files, '-p', self.proj, *args], check=check, timeout=timeout, env=self.env(), cwd=REPO)

    def cid(self, svc=None):
        return self.dc('ps', '-q', svc or self.svc).stdout.strip().splitlines()[-1]

    def up_base(self):
        """TWGS + tap + runner (the proxy is created by prepare())."""
        r = self.dc('up', '-d', '--wait', 'twgs', 'twgs-tap', 'runner')
        if r.returncode:
            raise RuntimeError('stack %s: twgs/tap/runner did not come up:\n%s' % (self.proj, r.stdout[-1500:]))

    def reset_twgs(self):
        r = self.dc('exec', '-T', 'twgs', '/opt/twgs/reset-twgs.sh', self.scenario)
        if r.returncode:
            raise RuntimeError('reset-twgs %s failed:\n%s' % (self.scenario, r.stdout[-800:]))
        return r.stdout.strip().splitlines()[-1] if r.stdout.strip() else ''

    def prepare(self, extra_files: dict | None = None):
        """Fresh proxy container (+ TWGS restored to the scenario) with the staged scripts and any case files."""
        # tap files of earlier cases stay in the live dir (the session collects by time); make sure the proxy is
        # gone first so that TWGS has no connection when it is restored
        self.dc('rm', '-sf', self.svc)
        self.reset_twgs()
        n = self.dc('exec', '-T', 'twgs', '/opt/twgs/twgs-nodes')
        (self.live / 'nodes').write_text((n.stdout.strip().splitlines() or ['1'])[-1] if n.returncode == 0 else '1')
        r = self.dc('up', '-d', '--no-deps', '--force-recreate', '--wait', self.svc, timeout=300)
        if r.returncode:
            raise RuntimeError('proxy %s did not come up:\n%s\n%s' % (self.proj, r.stdout[-1500:], self.dc('logs', '--tail', '30', self.svc).stdout))
        if self.side == 'oracle':
            self.wait_oracle_ready()
            sh(['docker', 'cp', str(self.stage_dir) + '/.', '%s:%s/Scripts/' % (self.cid(), ORACLE_DIR)], check=True)
        else:
            for _ in range(120):
                if self.dc('exec', '-T', self.svc, 'test', '-f', '/port/out/.ready').returncode == 0:
                    break
                time.sleep(0.5)
        for rel, data in (extra_files or {}).items():
            self.put(rel, data)

    def wait_oracle_ready(self):
        for _ in range(240):
            if self.dc('exec', '-T', self.svc, 'test', '-f', '/work/out/.ready').returncode == 0:
                return
            time.sleep(0.5)
        raise RuntimeError('oracle %s never became ready' % self.proj)

    def put(self, rel: str, data: bytes):
        """Write a file below the proxy's scripts directory (rel = 'z-globals.cfg' or 'sub/dir/x.ts')."""
        base = ('%s/Scripts' % ORACLE_DIR) if self.side == 'oracle' else ('%s/scripts' % PORT_DIR)
        tmp = self.live / '.put.tmp'
        tmp.write_bytes(data)
        d = os.path.dirname(rel)
        if d:
            self.dc('exec', '-T', self.svc, 'mkdir', '-p', '%s/%s' % (base, d))
        sh(['docker', 'cp', str(tmp), '%s:%s/%s' % (self.cid(), base, rel)], check=True)

    def exec_runner(self, args: list[str], timeout=None):
        return self.dc('exec', '-T', 'runner', *args, timeout=timeout)

    def collect(self, dst: Path):
        """Copy the proxy's data/ logs/ settings and script-written files out, plus the port's stdout/stderr."""
        dst.mkdir(parents=True, exist_ok=True)
        cid = self.cid()
        # everything the proxy or a script wrote since the stage marker (compiled .cts byproducts excluded)
        p = subprocess.run(['docker', 'exec', cid, 'sh', '-c',
                            "cd %s && find . -type f -newer /tmp/.scn-marker ! -name '*.cts' ! -path './Scripts/*' ! -path './scripts/*' | tar cf - -T - 2>/dev/null;"
                            " find ./Scripts ./scripts -type f -newer /tmp/.scn-marker ! -name '*.cts' 2>/dev/null | tar cf - -T - 2>/dev/null" % self.progdir],
                           stdout=subprocess.PIPE)
        # two concatenated tar streams: -i reads past the first end-of-archive marker
        subprocess.run(['tar', 'xif', '-', '-C', str(dst)], input=p.stdout, stderr=subprocess.DEVNULL)
        if self.side == 'port':
            for f in ('twxpd.stdout', 'twxpd.stderr'):
                sh(['docker', 'cp', '%s:/port/out/%s' % (cid, f), str(dst / f)])
        else:
            for f in ('twxp-wine.log',):
                sh(['docker', 'cp', '%s:/work/out/%s' % (cid, f), str(dst / f)])
        return dst

    def stop_proxy(self):
        self.dc('rm', '-sf', self.svc)
