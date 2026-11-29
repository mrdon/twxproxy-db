"""Host side of the parallel oracle replay: one throwaway container per (session, run), any number at once.

    import oracle_par
    run = par.Run('replay-oracle')
    results = oracle_par.replay_all(run, units, jobs, root)      # see replay_all

A unit is one replay of one session through a FRESH original (container twxpar-<run>-orc-<session>-<n>). No docker
network, no published port, no shared volume: the fake game server, the original under Wine (own Xvfb, own
Wine prefix) and the terminal driver all live in that container (tests/replay/oracle_inner.py). The only thing
shared is the read-only repo mount. Output of unit k of session S: <root>/<S>/run-<kk>/ (same file names as lab.py).
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(REPO / 'tests' / 'harness'))
import par  # noqa: E402
sys.path.insert(0, str(REPO / 'tests' / 'lib'))
import slots  # noqa: E402  (host-wide limit on Wine containers)

IMAGE = os.environ.get('TWX_ORIG_PINNED_IMAGE', 'twx/twx-original-pinned')
ALIAS_IP = '10.77.0.10'
START_RETRIES = 3          # only for "the original did not come up" (provisioning flake under load), never for a replay mismatch


def _inner_args(u, clock_unused=None):
    a = ['--srv', '/repo/' + os.path.relpath(u['srv'], REPO), '--term', '/repo/' + os.path.relpath(u['term'], REPO),
         '--policy', u.get('policy', 'coalesce'), '--gap-ms', str(u.get('gap_ms', 0.0)),
         '--chown', '%d:%d' % (os.getuid(), os.getgid())]
    if u.get('inject'):
        a += ['--inject', '/out/inject.json']
    h = u.get('hold')
    if h:
        a += ['--hold-event', str(h['event']), '--hold-ms', str(h['ms'])]
    for s in u.get('scripts', []):
        a += ['--script', s]
    if u.get('stage'):                # scenario sessions (scn_sessions.py): whole script tree, files the run wrote
        a += ['--stage', '/repo/' + os.path.relpath(u['stage'], REPO), '--collect-files']
    if u.get('stall_timeout'):
        a += ['--stall-timeout', str(u['stall_timeout'])]
    if u.get('key_timeout'):
        a += ['--key-timeout', str(u['key_timeout'])]
    if u.get('reply_delay_ms'):
        a += ['--reply-delay-ms', str(u['reply_delay_ms'])]
    return a


def replay_unit(run: par.Run, u: dict, outdir: Path, pin: str) -> dict:
    """u: name, idx, srv, term, inject (parsed json or None), scripts, hold, policy; scenario sessions also
    env (stored login for the provisioning), stage (script tree), stall_timeout, reply_delay_ms. Returns the result dict."""
    t0 = time.time()
    last = {}
    for attempt in range(1, START_RETRIES + 1):
        if outdir.exists():
            shutil.rmtree(outdir, ignore_errors=True)
        outdir.mkdir(parents=True)
        if u.get('inject'):
            (outdir / 'inject.json').write_text(json.dumps(u['inject']))
        cname = run.cname('orc', u['name'], '%02d' % u['idx'], 'try%d' % attempt)
        cmd = ['docker', 'run', '--rm', '--name', cname, *run.labels(), '--cap-add', 'NET_ADMIN',
               '--hostname', 'oracle', '--add-host', 'gameserver:%s' % ALIAS_IP,
               '-v', '%s:/repo:ro' % REPO, '-v', '%s:/corpus:ro' % (REPO / 'corpus'), '-v', '%s:/out' % outdir,
               '-e', 'TWX_BUILD=2.7.00a', '-e', 'TWX_DB=test', '-e', 'TWX_SERVER_HOST=gameserver',
               '-e', 'TWX_SERVER_PORT=23', '-e', 'TWX_LISTEN_PORT=2300', '-e', 'TWX_SECTORS=1000',
               '-e', 'TWX_KEEP_DATA=0', '-e', 'REPLAY_FAKETIME=%s' % pin, '-e', 'PYTHONDONTWRITEBYTECODE=1',
               *sum((['-e', '%s=%s' % kv] for kv in sorted(u.get('env', {}).items())), []),
               IMAGE, 'python3', '-u', '/repo/tests/replay/oracle_inner.py', *_inner_args(u)]
        with slots.slots(1, 'replay oracle ' + cname):
            r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (outdir / 'container.log').write_text(r.stdout)
        ir = outdir / 'inner-result.json'
        last = json.loads(ir.read_text()) if ir.exists() else {'status': 'no-inner-result'}
        if last.get('status') == 'ok':
            break
        # infrastructure failure (no replay happened): the container is gone (--rm), try again with a fresh one
    res = {'ready_s': last.get('ready_s'), 'attempts': attempt, 'inner': last.get('status')}
    fr, dr = outdir / 'fake-result.json', outdir / 'drive-result.json'
    res['fake'] = json.loads(fr.read_text()) if fr.exists() else {'status': 'no-result'}
    res['drive'] = json.loads(dr.read_text()) if dr.exists() else {'status': 'no-result'}
    res['total_s'] = round(time.time() - t0, 1)
    return res


def replay_all(run: par.Run, units: list, njobs: int, root: Path, pin: str, log=print):
    """units: list of dicts (see replay_unit) with name/idx. Runs all (failures do not stop the rest).
    Returns {name: [result per run, ordered by idx]}; every unit's files are in root/<name>/run-<idx>/."""
    tasks = []
    for u in units:
        d = root / u['name'] / ('run-%02d' % u['idx'])
        tasks.append(('%s run %d' % (u['name'], u['idx']), (lambda u=u, d=d: replay_unit(run, u, d, pin))))
    done = par.run_all(tasks, njobs, log=log)
    out = {}
    for (key, res, err), u in zip(done, units):
        if err:
            res = {'fake': {'status': 'harness-error'}, 'drive': {'status': 'harness-error'}, 'error': repr(err)}
        out.setdefault(u['name'], []).append(res)
    return out
