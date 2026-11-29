"""Host-side orchestration of the private `twxreplay` compose project (stdlib + docker CLI).

Never touches the machine-wide `twx` project. Typical use from other scripts:

    lab.up('record')            # twgs + tap(gameserver) + oracle + runner
    lab.oracle_restart()        # fresh proxy state (new empty .xdb)
    lab.runner(['python3', 'tests/replay/drive.py', ...])
    lab.copy_xdb(dest_dir)      # twx-copy-data inside the oracle -> host dir
    lab.down()
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / 'tests' / 'lib'))
import slots  # noqa: E402  (host-wide limit on Wine containers)
COMPOSE_FILE = REPO / 'tests' / 'replay' / 'compose.replay.yaml'
PROJECT = os.environ.get('REPLAY_PROJECT', 'twxreplay')
OUT = Path(os.environ.get('REPLAY_OUT') or (REPO / 'out' / 'replay')).resolve()   # scratch: recordings, runs, arm file (must be under the repo: it is mounted at /work)
PIN_IMAGE = 'twx/twx-original-pinned'
ARM_NAME = 'arm.json' if PROJECT == 'twxreplay' else 'arm-%s.json' % PROJECT   # one arm file per lab project
ARM = OUT / ARM_NAME


def _env(extra=None):
    e = dict(os.environ)
    e['HOST_UID'] = str(os.getuid())
    e['HOST_GID'] = str(os.getgid())
    e.update(extra or {})
    return e


def compose(*args, env=None, check=True, capture=False, input=None, timeout=None):
    cmd = ['docker', 'compose', '-p', PROJECT, '-f', str(COMPOSE_FILE), *args]
    r = subprocess.run(cmd, env=_env(env), check=check, text=True, input=input, timeout=timeout,
                       stdout=subprocess.PIPE if capture else None,
                       stderr=subprocess.STDOUT if capture else None)
    return r.stdout if capture else r


def _gs_env(mode):
    if mode == 'record':
        return {'GS_SCRIPT': 'tap.py',
                'GS_ARGS': '--listen 0.0.0.0:23 --target twgs:23 --arm %s --out-dir %s' % (cpath(OUT / ARM_NAME), cpath(OUT / 'rec'))}
    return {'GS_SCRIPT': 'fake_server.py',
            'GS_ARGS': '--listen 0.0.0.0:23 --arm ' + cpath(OUT / ARM_NAME)}


_ENV = {}
_SLOTS = None


def up(mode: str, env=None):
    """mode 'record' (twgs + tap) or 'replay' (fake server). Recreates gameserver + oracle.

    The oracle image is twx/twx-original-pinned; the clock is pinned only when env has REPLAY_FAKETIME
    (replays pass it, recording leaves the oracle on the real clock)."""
    global _SLOTS
    if _SLOTS:
        _SLOTS.release()
    _SLOTS = slots.acquire(2 if mode == 'record' else 1, 'lab %s %s' % (PROJECT, mode))   # held until down() or exit
    OUT.mkdir(parents=True, exist_ok=True)
    _ENV.clear()
    _ENV['ORACLE_IMAGE'] = PIN_IMAGE
    _ENV.update(_gs_env(mode))
    _ENV.update(env or {})
    args = ['--profile', 'record'] if mode == 'record' else []
    compose(*args, 'up', '-d', '--force-recreate', '--remove-orphans', 'gameserver', 'runner',
            *(['twgs'] if mode == 'record' else []), env=_ENV)
    oracle_restart(recreate=True)


def down():
    global _SLOTS
    if _SLOTS:
        _SLOTS.release()
        _SLOTS = None
    compose('--profile', 'record', 'down', '-v', '--remove-orphans', check=False, env=_ENV)


def oracle_restart(recreate=False, timeout=180) -> float:
    """Fresh proxy state; returns seconds until the proxy is listening."""
    t0 = time.time()
    if recreate:
        compose('up', '-d', '--force-recreate', 'oracle', env=_ENV)
    else:
        compose('restart', '-t', '2', 'oracle', env=_ENV)
    while time.time() - t0 < timeout:
        if subprocess.run(['docker', 'compose', '-p', PROJECT, '-f', str(COMPOSE_FILE), 'exec', '-T', 'oracle',
                           'test', '-f', '/work/out/.ready'], env=_env(_ENV), stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL).returncode == 0:
            return time.time() - t0
        time.sleep(0.5)
    raise RuntimeError('oracle did not become ready')


def stage_scripts(paths=None):
    """Copy scripts (repo-relative paths under corpus/scripts/) into the oracle's Scripts dir
    (the shipped T6 scripts are not in the MSI's set). paths=None stages every script of sessions.SESSIONS."""
    if paths is None:
        import sessions
        paths = sessions.all_scripts()
    for rel in paths:
        name = Path(rel).name
        subprocess.run(['docker', 'cp', str(REPO / rel), '%s-oracle-1:/wine/drive_c/TWX27/Scripts/%s' % (PROJECT, name)],
                       check=True, stdout=subprocess.DEVNULL)


def runner(cmd, check=True, capture=False, timeout=None):
    return compose('exec', '-T', 'runner', *cmd, check=check, capture=capture, timeout=timeout, env=_ENV)



def arm(**kw):
    ARM.parent.mkdir(parents=True, exist_ok=True)
    ARM.write_text(json.dumps(kw))


def copy_xdb(dest: Path):
    """Copy the oracle's data dir (twx-copy-data) to `dest` on the host; returns path of test.xdb."""
    dest = Path(dest)
    dest.mkdir(parents=True, exist_ok=True)
    tag = 'xdbcopy'
    compose('exec', '-T', 'oracle', 'sh', '-c', 'rm -rf /work/out/%s; twx-copy-data /work/out/%s >/dev/null' % (tag, tag),
            env=_ENV)
    rel = os.path.relpath(dest, REPO)
    runner(['sh', '-c', 'rm -rf %s/* && cp -r /oracle-out/%s/. %s/' % (rel, tag, rel)])
    return dest / 'data' / 'test.xdb'


def cpath(p) -> str:
    """host path under the repo -> path inside the containers"""
    return '/work/' + os.path.relpath(p, REPO)


def replay_once(srv, term, outdir, policy='coalesce', gap_ms=0.0, inject=None, restart=True,
                recreate=False, xdb=True, extra_drive=(), scripts=None, hold=None):
    """One full replay of the recording (srv = .srv.jsonl, term = .term.jsonl) through the oracle. Returns dict of results.
    hold = {'event': seq, 'ms': N}: the session's reply_hold (sessions.reply_hold), handed to the fake server."""
    outdir = Path(outdir)
    if outdir.exists():
        shutil.rmtree(outdir, ignore_errors=True)
    outdir.mkdir(parents=True)
    t0 = time.time()
    if restart:
        oracle_restart(recreate=recreate)
    stage_scripts(scripts)
    t_ready = time.time() - t0
    arm(recording=cpath(srv), out=cpath(outdir), policy=policy, gap_ms=gap_ms, **({'hold': hold} if hold else {}))
    cmd = ['python3', '-u', 'tests/replay/drive.py', '--keys', cpath(term),
           '--out', cpath(outdir), *extra_drive]
    if inject:
        (outdir / 'inject.json').write_text(json.dumps(inject))
        cmd += ['--inject', cpath(outdir / 'inject.json')]
    r = runner(cmd, check=False, capture=True)
    (outdir / 'drive.log').write_text(r or '')
    res = {'ready_s': round(t_ready, 1)}
    fr = outdir / 'fake-result.json'
    for _ in range(40):
        if fr.exists():
            break
        time.sleep(0.25)
    res['fake'] = json.loads(fr.read_text()) if fr.exists() else {'status': 'no-result'}
    dr = outdir / 'drive-result.json'
    res['drive'] = json.loads(dr.read_text()) if dr.exists() else {'status': 'no-result'}
    if xdb:
        copy_xdb(outdir / 'oracle-data')
    res['total_s'] = round(time.time() - t0, 1)
    return res


def logs(service, tail=50):
    return compose('logs', '--tail', str(tail), service, capture=True, check=False, env=_ENV)


if __name__ == '__main__':
    cmd = sys.argv[1]
    if cmd == 'up':
        up(sys.argv[2])
    elif cmd == 'down':
        down()
    elif cmd == 'restart':
        print('ready in %.1fs' % oracle_restart())
    else:
        sys.exit('usage: lab.py up record|replay | down | restart')
