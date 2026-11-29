#!/usr/bin/env python3
"""Scenario script sessions (host side, stdlib + docker CLI): record live cases, study their replay determinism
through the pinned original, write goldens for the reproducible ones.

  scn_replay.py list
  scn_replay.py record  [--jobs J] [SESSION|CASE ...]      live recording through the original -> out/replay-scn/rec/<session>/
  scn_replay.py study   [--n 5] [--jobs J] [--tag T] [SESSION ...]   N pinned-oracle replays of each recording + comparison
  scn_replay.py goldens --tag T SESSION ...                (OWNER_APPROVED=yes) fixtures/golden/replay/scenario/<session>/

record: per case a private docker network (twxpar-<run>-...) with a TWGS container (twx/twgs, NOT registered: no
secret file is mounted, one connection) restored to the case's scenario, and one twx/twx-original-pinned container
running tests/replay/scn_record_inner.py (tap + original + the harness's case function with a recording client).
study: every replay is its own throwaway container (oracle_par.py), exactly as `make test-replay-oracle` runs them.
goldens: only sessions whose study had every run byte-identical in every stream, fake server and driver `ok`; never
overwrites an existing session directory; the nested set's MANIFEST.tsv / replay.json / README.md are (re)written
for the scenario set only (the top-level set is never touched).
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / 'tests' / 'harness'))
import par  # noqa: E402
import scn_sessions as S  # noqa: E402

IMAGE = os.environ.get('TWX_ORIG_PINNED_IMAGE', 'twx/twx-original-pinned')
TWGS_IMAGE = os.environ.get('TWGS_IMAGE', 'twx/twgs')
REC = S.OUT / 'rec'
ALIAS_IP = '10.77.0.10'


def log(msg):
    print('[%s] %s' % (time.strftime('%H:%M:%S'), msg), flush=True)


def pick(wanted):
    allc = S.cases()
    if not wanted:
        return allc
    out = {}
    for w in wanted:
        hit = {n: k for n, k in allc.items() if w in (n, k)}
        if not hit:
            sys.exit('unknown session/case %s' % w)
        out.update(hit)
    return out


# ------------------------------------------------------------------------------------------------- record
def record_one(run: par.Run, name: str, key: str, stage_sha: str):
    """One live recording = a TWGS container and the pinned original: 2 slots of the host-wide limit."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'lib'))
    import slots
    with slots.slots(2, 'scenario record ' + name):
        return _record_one(run, name, key, stage_sha)


def _record_one(run: par.Run, name: str, key: str, stage_sha: str):
    SC = S._harness()
    case = SC.CASES[key]
    out = REC / name
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    net = run.cname('scnnet', name)
    twgs = run.cname('scntwgs', name)
    rec = run.cname('scnrec', name)
    t0 = time.time()
    try:
        par.docker('network', 'create', *run.labels(), net, check=True)
        par.docker('run', '-d', '--name', twgs, *run.labels(), '--network', net, '--network-alias', 'twgs',
                   '--hostname', 'twgs', TWGS_IMAGE, check=True)
        for _ in range(120):
            st = par.docker('inspect', '-f', '{{.State.Health.Status}}', twgs).stdout.strip()
            if st == 'healthy':
                break
            time.sleep(1)
        else:
            raise RuntimeError('TWGS %s did not become healthy' % twgs)
        r = par.docker('exec', twgs, '/opt/twgs/reset-twgs.sh', case.scenario)
        if r.returncode:
            raise RuntimeError('reset-twgs %s: %s' % (case.scenario, r.stdout[-500:]))
        nodes = par.docker('exec', twgs, '/opt/twgs/twgs-nodes').stdout.strip().splitlines()
        lg = S.login(key)
        scripts = S.case_files(key)
        env = {'TWX_BUILD': '2.7.00a', 'TWX_DB': 'test', 'TWX_SERVER_HOST': 'gameserver', 'TWX_SERVER_PORT': '23',
               'TWX_LISTEN_PORT': '2300', 'TWX_SECTORS': '1000', 'TWX_KEEP_DATA': '0', 'REPLAY_FAKETIME': S.CLOCK,
               'PYTHONDONTWRITEBYTECODE': '1', **S.oracle_env(lg)}
        cmd = ['docker', 'run', '--rm', '--name', rec, *run.labels(), '--network', net, '--cap-add', 'NET_ADMIN',
               '--hostname', 'oracle', '--add-host', 'gameserver:%s' % ALIAS_IP,
               '-v', '%s:/repo:ro' % REPO, '-v', '%s:/corpus:ro' % (REPO / 'corpus'), '-v', '%s:/out' % out,
               *sum((['-e', '%s=%s' % kv] for kv in sorted(env.items())), []), IMAGE,
               'python3', '-u', '/repo/tests/replay/scn_record_inner.py', '--case', key, '--out', '/out',
               '--stage', '/repo/' + os.path.relpath(S.STAGE, REPO), '--chown', '%d:%d' % (os.getuid(), os.getgid())]
        for sc in scripts:
            cmd += ['--script', sc]
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=case.timeout + 600)
        (out / 'container.log').write_text(r.stdout)
        res = json.loads((out / 'record-result.json').read_text()) if (out / 'record-result.json').exists() else {'status': 'no-result'}
        res['twgs_nodes'] = nodes[-1] if nodes else '?'
        (out / 'session.json').write_text(json.dumps(dict(S.session_meta(key, stage_sha), scripts=scripts), indent=1) + '\n')
        (out / 'scripts.txt').write_text(''.join(p + '\n' for p in scripts))
    finally:
        par.docker('rm', '-f', '-v', rec, twgs)
        par.docker('network', 'rm', net)
    res['wall_s'] = round(time.time() - t0, 1)
    (out / 'record-host.json').write_text(json.dumps(res, indent=1))
    return res


def cmd_record(a):
    todo = pick(a.sessions)
    stage_sha = S.build_stage()
    log('stage tree %s sha256 %s' % (S.STAGE, stage_sha))
    run = par.Run('replay-scn-record')
    njobs = par.jobs(a.jobs)
    tasks = [(n, (lambda n=n, k=k: record_one(run, n, k, stage_sha))) for n, k in todo.items()]
    log('recording %d cases, JOBS=%d, run id %s' % (len(tasks), njobs, run.id))
    try:
        done = par.run_all(tasks, njobs, log=log)
    finally:
        run.cleanup()
    bad = 0
    for key, res, err in done:
        if err:
            bad += 1
            log('%s: HARNESS ERROR %r' % (key, err))
            continue
        log('%s: %s connections=%s keys=%s busy=%s epilogue=%s step_errors=%d (%.0fs)' % (
            key, res.get('status'), res.get('connections'), res.get('keys'), res.get('busy_keys'), res.get('epilogue'),
            len(res.get('step_errors') or []), res.get('wall_s', 0)))
    return 1 if bad else 0


# -------------------------------------------------------------------------------------------------- study
def unit_for(name, d: Path, idx: int, reply_delay_ms=None):
    """oracle_par unit of a scenario session directory (a recording dir or a fixture dir)."""
    meta = json.loads((d / 'session.json').read_text())
    scripts = [l.strip() for l in (d / 'scripts.txt').read_text().splitlines() if l.strip()] if (d / 'scripts.txt').exists() else []
    return dict(name=name, idx=idx, srv=d / 'server.srv.jsonl', term=d / 'terminal.term.jsonl', inject=None,
                scripts=scripts, hold=None, policy='coalesce', env=S.oracle_env(meta['login']), stage=S.STAGE,
                stall_timeout=meta.get('stall_timeout'), key_timeout=meta.get('key_timeout'), reply_delay_ms=meta.get('reply_delay_ms', 0) if reply_delay_ms is None else reply_delay_ms)


def check_stage(meta_sha: str) -> str:
    sha = S.build_stage()
    if sha != meta_sha:
        sys.exit('the scenario stage tree (tests/harness/stage_scripts.sh from corpus/) changed: sha256 %s, '
                 'the sessions were recorded with %s' % (sha, meta_sha))
    return sha


def cmd_study(a):
    import oracle_par
    names = [n for n in pick(a.sessions) if (REC / n / 'server.srv.jsonl').exists() and (REC / n / 'terminal.term.jsonl').exists()]
    skipped = [n for n in pick(a.sessions) if n not in names]
    for n in skipped:
        log('SKIPPED %s: no single-connection recording in %s' % (n, REC / n))
    if not names:
        return 2
    check_stage(json.loads((REC / names[0] / 'session.json').read_text())['stage_sha256'])
    tag = a.tag or time.strftime('%Y%m%d-%H%M%S')
    root = S.OUT / 'study' / tag
    run = par.Run('replay-scn-study')
    njobs = par.jobs(a.jobs)
    units = [unit_for(n, REC / n, i, a.reply_delay_ms) for n in names for i in range(a.n)]
    units.sort(key=lambda u: (u['idx'], names.index(u['name'])))
    log('study %s: %d sessions x %d runs, JOBS=%d -> %s' % (tag, len(names), a.n, njobs, root))
    t0 = time.time()
    try:
        results = oracle_par.replay_all(run, units, njobs, root, S.CLOCK, log=lambda m: None)
    finally:
        run.cleanup()
    table = {}
    for n in names:
        rs = results.get(n, [])
        r = subprocess.run([sys.executable, str(HERE / 'compare_runs.py'), str(root / n), '--json', str(root / n / 'compare.json')],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (root / n / 'compare.txt').write_text(r.stdout)
        st = [(x['fake'].get('status'), x['drive'].get('status')) for x in rs]
        table[n] = {'identical': r.returncode == 0, 'runs': len(rs), 'statuses': st,
                    'seconds': [x.get('total_s') for x in rs]}
        log('%s %s: %d runs, fake/drive %s, %s' % ('IDENTICAL' if r.returncode == 0 else 'DIFFERENT', n, len(rs),
                                                   sorted(set(st)), [x.get('total_s') for x in rs]))
    (root / 'study.json').write_text(json.dumps({'n': a.n, 'clock': S.CLOCK, 'reply_delay_override': a.reply_delay_ms, 'wall_s': round(time.time() - t0, 1),
                                                 'sessions': table}, indent=1))
    log('study %s done in %.0fs: %d/%d identical' % (tag, time.time() - t0, sum(v['identical'] for v in table.values()), len(table)))
    return 0


# ------------------------------------------------------------------------------------------------ goldens
def cmd_goldens(a):
    import replay_tests as RT
    if os.environ.get('OWNER_APPROVED') != 'yes':
        print("Goldens are sacred: run only with the owner's explicit approval (OWNER_APPROVED=yes)")
        return 1
    root = S.OUT / 'study' / a.tag
    study = json.loads((root / 'study.json').read_text())
    if study.get('reply_delay_override') is not None:
        sys.exit('study %s overrode reply_delay_ms: goldens need a study with the sessions\' own settings' % a.tag)
    if study['n'] < 5:
        sys.exit('study %s has %d runs per session; goldens need at least 5' % (a.tag, study['n']))
    fx = S.FIXTURES
    for n in a.sessions:
        e = study['sessions'].get(n)
        if not e or not e['identical'] or e['runs'] < 5 or any(s != ('ok', 'ok') and list(s) != ['ok', 'ok'] for s in e['statuses']):
            sys.exit('%s: not reproducible in study %s: nothing written' % (n, a.tag))
        if (fx / n).exists():
            sys.exit('%s exists: never overwritten' % (fx / n))
    for n in a.sessions:
        src, d = REC / n, fx / n
        (d / 'expected').mkdir(parents=True)
        for f in ('server.srv.jsonl', 'terminal.term.jsonl', 'scripts.txt', 'session.json'):
            shutil.copyfile(src / f, d / f)
        run0 = root / n / 'run-00'
        import sessions
        for exp, where in sessions.EXPECTED.items():
            hits = sorted(run0.glob(where))
            if hits:
                shutil.copyfile(hits[0], d / 'expected' / exp)
        if (run0 / 'files').is_dir():
            shutil.copytree(run0 / 'files', d / 'expected' / 'files')
        log('wrote %s' % d)
    rj = fx / 'replay.json'
    if not rj.exists():
        rj.write_text(json.dumps({'created': time.strftime('%Y-%m-%d'), 'clock': S.CLOCK, 'policy': 'coalesce',
                                  'oracle': 'TWXP 2.7.00a (Wine 10.0)',
                                  'image': 'twx/twx-original-pinned (libfaketime 0.9.12, i386 loader only)',
                                  'recorded_with': 'tests/replay/scn_replay.py record (clock pinned during the live recording too)',
                                  'stage': S.STAGE_NAME}, indent=1) + '\n')
    RT.write_manifest(fx)
    print('wrote %s (MANIFEST.tsv of the scenario set)' % fx)
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    sub.add_parser('list')
    p = sub.add_parser('record')
    p.add_argument('--jobs', type=int)
    p.add_argument('sessions', nargs='*')
    p = sub.add_parser('study')
    p.add_argument('--n', type=int, default=5)
    p.add_argument('--jobs', type=int)
    p.add_argument('--tag')
    p.add_argument('--reply-delay-ms', type=float, help='override session.json reply_delay_ms (experiments)')
    p.add_argument('sessions', nargs='*')
    p = sub.add_parser('goldens')
    p.add_argument('--tag', required=True)
    p.add_argument('sessions', nargs='+')
    a = ap.parse_args()
    if a.cmd == 'list':
        for n, k in S.cases().items():
            print('%-40s %s' % (n, k))
        return 0
    return {'record': cmd_record, 'study': cmd_study, 'goldens': cmd_goldens}[a.cmd](a)


if __name__ == '__main__':
    sys.exit(main())
