#!/usr/bin/env python3
"""Host-side entry point of the replay tests (stdlib + docker CLI; used by the Makefile).

  replay_tests.py oracle   [--n 2] [--jobs J] [--fixtures DIR] [--keep] [SESSION...]   T3/T5/T6 through the pinned oracle
  replay_tests.py validate [--n 5] [--rec-dir DIR] [SESSION...]            soundness check of fresh recordings
  replay_tests.py goldens  [--rec-dir DIR] [--n 5]                          write fixtures/golden/replay (OWNER APPROVAL)
  replay_tests.py regen    [--n 10] SESSION                                 re-capture ONE session's expected/ (OWNER_APPROVED=yes)
  replay_tests.py manifest-check [--fixtures DIR]                          every file equals MANIFEST.tsv
  replay_tests.py port     ...                                             not implemented until Phase 2

`oracle` runs every replay in its own throwaway container (oracle_par.py, objects named twxpar-<id>-*, no network), JOBS
at once. validate/goldens/regen still use the private compose project `twxreplay` (never `twx`), torn down at the end.
Exit status 0 only when every session replays byte-identical to the committed expected files in every run.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lab  # noqa: E402
import sessions  # noqa: E402

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[1]
sys.path.insert(0, str(REPO_ROOT / 'tests' / 'harness'))
EXPECTED_FILES = list(sessions.EXPECTED)   # names under <session>/expected/


def sha256(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def compare(runs_dir: Path, expected: Path | None):
    cmd = [sys.executable, str(HERE / 'compare_runs.py'), str(runs_dir)]
    if expected is not None:
        cmd += ['--expected', str(expected)]
    r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    (runs_dir / 'compare.txt').write_text(r.stdout)
    return r.returncode, r.stdout


def table_hold(name):
    """reply_hold of a session as declared in sessions.SESSIONS (recording-time source of replay.json's copy)."""
    h = sessions.SESSIONS[name].get('reply_hold')
    return {'event': h['event'], 'ms': h['ms']} if h else None


def pick(fx_names, wanted):
    if not wanted:
        return list(fx_names)
    bad = [w for w in wanted if w not in fx_names]
    if bad:
        sys.exit('unknown session(s): %s (have: %s)' % (', '.join(bad), ', '.join(fx_names)))
    return [n for n in fx_names if n in wanted]


def run_session(tag, srv, term, inject, scripts, n, runs_root, hold=None):
    base = runs_root / tag
    if base.exists():
        shutil.rmtree(base)
    t0 = time.time()
    for i in range(n):
        r = lab.replay_once(srv, term, base / ('run-%02d' % i), policy=sessions.POLICY, inject=inject, scripts=scripts, hold=hold)
        print('  %s run %d/%d: fake=%s drive=%s recv=%s (%.0fs)' % (tag, i + 1, n, r['fake'].get('status'),
              r['drive'].get('status'), r['drive'].get('recv_bytes'), r['total_s']), flush=True)
    return base, time.time() - t0


def nested_sets(fx: Path):
    """Nested fixture sets: subdirectories with their own MANIFEST.tsv (fixtures/golden/replay/scenario)."""
    return sorted(p for p in fx.iterdir() if p.is_dir() and (p / 'MANIFEST.tsv').exists())


def session_dirs(fx: Path):
    """{name: dir} of every session of the set fx and of its nested sets (a session dir holds server.srv.jsonl)."""
    out = {p.name: p for p in sorted(fx.iterdir()) if p.is_dir() and (p / 'server.srv.jsonl').exists()}
    for sub in nested_sets(fx):
        for p in sorted(sub.iterdir()):
            if p.is_dir() and (p / 'server.srv.jsonl').exists():
                if p.name in out:
                    sys.exit('session name %s is in two fixture sets' % p.name)
                out[p.name] = p
    return out


def oracle_unit(name, d: Path, i: int, fx_set: Path):
    """oracle_par unit for session dir d (of fixture set fx_set)."""
    inj = d / 'inject.json'
    u = dict(name=name, idx=i, srv=d / 'server.srv.jsonl', term=d / 'terminal.term.jsonl',
             inject=json.loads(inj.read_text()) if inj.exists() else None,
             scripts=sessions.read_scripts(d), hold=sessions.reply_hold(name, fx_set), policy=sessions.POLICY)
    if (d / 'session.json').exists():             # scenario session: stored login, script tree, reply latency
        import scn_sessions
        meta = scn_sessions.load_session(d)
        u.update(env=scn_sessions.oracle_env(meta['login']), stage=scn_sessions.STAGE,
                 stall_timeout=meta.get('stall_timeout'), key_timeout=meta.get('key_timeout'), reply_delay_ms=meta.get('reply_delay_ms', 0))
    return u


def cmd_oracle(a):
    """Every committed session, a.n runs each, every run in its OWN throwaway container (oracle_par.py), JOBS at once.

    JOBS=1 is serial (one container at a time); the byte comparisons are the same either way."""
    import oracle_par
    import par
    fx = Path(a.fixtures).resolve()
    if not a.skip_manifest:
        rc = manifest_check(fx, quiet=True)
        if rc:
            return rc
    dirs = session_dirs(fx)
    names = pick(sorted(dirs), a.sessions)
    pin = json.loads((fx / 'replay.json').read_text())['clock']
    for sub in nested_sets(fx):
        if json.loads((sub / 'replay.json').read_text())['clock'] != pin:
            sys.exit('%s: clock differs from %s' % (sub, fx / 'replay.json'))
    if any((dirs[n] / 'session.json').exists() for n in names):
        import scn_sessions
        sha = scn_sessions.build_stage()
        bad = [n for n in names if (dirs[n] / 'session.json').exists()
               and scn_sessions.load_session(dirs[n])['stage_sha256'] != sha]
        if bad:
            print('FAIL: the scenario stage tree (tests/harness/stage_scripts.sh from corpus/) has sha256 %s, '
                  'not the one recorded for %s' % (sha, ', '.join(bad)))
            return 1
    njobs = par.jobs(a.jobs)
    run = par.Run('replay-oracle')
    root = REPO_ROOT / 'out' / 'par' / 'replay-oracle' / run.id
    units = []
    for name in names:
        d = dirs[name]
        for i in range(a.n):
            units.append(oracle_unit(name, d, i, d.parent))
    def weight(n):       # the session with the biggest terminal stream is the slowest: start it first
        f = dirs[n] / 'expected' / 'term.recv.raw'
        return -(f.stat().st_size if f.exists() else 0)
    units.sort(key=lambda u: (weight(u['name']), u['idx'], names.index(u['name'])))
    t0 = time.time()
    print('replay oracle: %d sessions x %d runs = %d containers, JOBS=%d, run id %s, output %s'
          % (len(names), a.n, len(units), njobs, run.id, root), flush=True)
    try:
        results = oracle_par.replay_all(run, units, njobs, root, pin)
    finally:
        if not a.keep:
            run.cleanup()
    bad = []
    for name in names:           # deterministic report order
        for i, r in enumerate(results.get(name, [])):
            print('  %s run %d/%d: fake=%s drive=%s recv=%s (%.0fs%s)' % (name, i + 1, a.n, r['fake'].get('status'),
                  r['drive'].get('status'), r['drive'].get('recv_bytes'), r.get('total_s', 0),
                  ', %d start attempts' % r['attempts'] if r.get('attempts', 1) > 1 else ''))
        rc, out = compare(root / name, dirs[name] / 'expected')
        print('%s %s (%d runs)' % ('PASS' if rc == 0 else 'FAIL', name, a.n), flush=True)
        if rc:
            bad.append(name)
            print(out, flush=True)
    print('\nreplay oracle: %d/%d sessions pass, %d run(s) each, clock pinned at %s, JOBS=%d, %.0fs total'
          % (len(names) - len(bad), len(names), a.n, pin, njobs, time.time() - t0))
    if bad:
        print('FAILED: ' + ', '.join(bad))
        return 1
    return 0


def cmd_validate(a):
    rec = Path(a.rec_dir).resolve()
    names = pick(list(sessions.SESSIONS), a.sessions)
    runs_root = lab.OUT / 'runs' / 'validate'
    lab.down()
    bad = []
    try:
        lab.up('replay', env={'REPLAY_FAKETIME': sessions.CLOCK})
        for name in names:
            s = sessions.SESSIONS[name]
            base, dt = run_session(name, rec / (s['rec'] + '.srv.jsonl'), rec / (s['rec'] + '.term.jsonl'),
                                   sessions.inject_for(name), s['scripts'], a.n, runs_root, hold=table_hold(name))
            rc, out = compare(base, None)
            print('%s %s (%d runs)' % ('SOUND' if rc == 0 else 'UNSOUND', name, a.n), flush=True)
            if rc:
                bad.append(name)
                print(out)
    finally:
        lab.down()
    return 1 if bad else 0


def write_manifest(fx: Path):
    rows = ['session\tfile\tsize\tsha256']
    subs = nested_sets(fx)
    for f in sorted(p for p in fx.rglob('*') if p.is_file() and p.name not in ('MANIFEST.tsv', 'README.md')
                    and not any(s in p.parents for s in subs)):
        rel = f.relative_to(fx)
        sess = rel.parts[0] if len(rel.parts) > 1 else '-'
        rows.append('%s\t%s\t%d\t%s' % (sess, '/'.join(rel.parts[1:] if len(rel.parts) > 1 else rel.parts), f.stat().st_size, sha256(f)))
    (fx / 'MANIFEST.tsv').write_bytes(('\n'.join(rows) + '\n').encode())


def manifest_check(fx: Path, quiet=False) -> int:
    m = fx / 'MANIFEST.tsv'
    if not m.exists():
        print('FAIL: %s missing' % m)
        return 1
    want = {}
    for l in m.read_text().splitlines()[1:]:
        sess, f, size, h = l.split('\t')
        want[(fx / f) if sess == '-' else (fx / sess / f)] = (int(size), h)
    subs = nested_sets(fx)          # nested sets have their own MANIFEST.tsv (checked below), not listed in this one
    have = {p for p in fx.rglob('*') if p.is_file() and p.name not in ('MANIFEST.tsv', 'README.md')
            and not any(s in p.parents for s in subs)}
    bad = []
    for p in sorted(have | set(want)):
        if p not in want:
            bad.append('%s: not in MANIFEST.tsv' % p.relative_to(fx))
        elif p not in have:
            bad.append('%s: listed but missing' % p.relative_to(fx))
        elif (p.stat().st_size, sha256(p)) != want[p]:
            bad.append('%s: size/sha256 differs from MANIFEST.tsv' % p.relative_to(fx))
    if bad:
        print('FAIL: fixtures differ from MANIFEST.tsv (%s):\n  %s' % (fx, '\n  '.join(bad)))
        return 1
    if not quiet:
        print('MANIFEST ok: %d files (%s)' % (len(want), fx))
    for sub in subs:
        if manifest_check(sub, quiet):
            return 1
    return 0


def cmd_goldens(a):
    fx = sessions.FIXTURES
    if fx.exists() and any(fx.iterdir()):
        print('%s exists: the owner must remove it before regenerating' % fx)
        return 1
    rec = Path(a.rec_dir).resolve()
    names = list(sessions.SESSIONS)
    runs_root = lab.OUT / 'runs' / 'goldens'
    lab.down()
    try:
        lab.up('replay', env={'REPLAY_FAKETIME': sessions.CLOCK})
        for name in names:
            s = sessions.SESSIONS[name]
            base, _ = run_session(name, rec / (s['rec'] + '.srv.jsonl'), rec / (s['rec'] + '.term.jsonl'),
                                  sessions.inject_for(name), s['scripts'], a.n, runs_root, hold=table_hold(name))
            rc, out = compare(base, None)
            if rc:
                print(out)
                print('session %s is not reproducible: nothing written' % name)
                return 1
    finally:
        lab.down()
    for name in names:
        s = sessions.SESSIONS[name]
        d = fx / name
        (d / 'expected').mkdir(parents=True)
        shutil.copyfile(rec / (s['rec'] + '.srv.jsonl'), d / 'server.srv.jsonl')
        shutil.copyfile(rec / (s['rec'] + '.term.jsonl'), d / 'terminal.term.jsonl')
        if s['inject']:
            shutil.copyfile(sessions.INJECT / s['inject'], d / 'inject.json')
        (d / 'scripts.txt').write_bytes(''.join(p + '\n' for p in s['scripts']).encode())
        run0 = runs_root / name / 'run-00'
        for exp, where in sessions.EXPECTED.items():
            hits = sorted(run0.glob(where))
            if hits:
                shutil.copyfile(hits[0], d / 'expected' / exp)
    (fx / 'replay.json').write_text(json.dumps({
        'created': '2026-11-28', 'clock': sessions.CLOCK, 'policy': sessions.POLICY, 'oracle': 'TWXP 2.7.00a (Wine 10.0)',
        'image': 'twx/twx-original-pinned (libfaketime 0.9.12, i386 loader only)',
        **({'sessions': {n: {'reply_hold': dict(s['reply_hold'])} for n, s in sessions.SESSIONS.items() if s.get('reply_hold')}}
           if any(s.get('reply_hold') for s in sessions.SESSIONS.values()) else {})}, indent=1) + '\n')
    write_manifest(fx)
    print('wrote %s' % fx)
    return 0


def cmd_regen(a):
    """Re-capture the expected/ files of ONE committed session from the oracle (OWNER APPROVAL ONLY).

    Inputs (server/terminal recordings, inject, scripts) and the session's reply_hold are read from the committed
    fixtures; the session is replayed --n times (default 10) and nothing is written unless every stream of every run
    is byte-identical and the fake server reports ok. Only <session>/expected/ and MANIFEST.tsv change."""
    import os
    if os.environ.get('OWNER_APPROVED') != 'yes':
        print("Goldens are sacred: run only with the owner's explicit approval (OWNER_APPROVED=yes)")
        return 1
    fx = sessions.FIXTURES
    name = a.session
    if name not in sessions.SESSIONS or not (fx / name).is_dir():
        sys.exit('unknown session %s' % name)
    d = fx / name
    hold = sessions.reply_hold(name, fx)
    inj = d / 'inject.json'
    runs_root = lab.OUT / 'runs' / 'regen'
    lab.down()
    try:
        lab.up('replay', env={'REPLAY_FAKETIME': json.loads((fx / 'replay.json').read_text())['clock']})
        base, _ = run_session(name, d / 'server.srv.jsonl', d / 'terminal.term.jsonl',
                              json.loads(inj.read_text()) if inj.exists() else None,
                              sessions.read_scripts(d), a.n, runs_root, hold=hold)
    finally:
        lab.down()
    rc, out = compare(base, None)
    print(out)
    if rc:
        print('session %s is not reproducible in %d runs (hold %s): nothing written' % (name, a.n, hold))
        return 1
    run0 = base / 'run-00'
    for exp, where in sessions.EXPECTED.items():
        hits = sorted(run0.glob(where))
        if hits:
            shutil.copyfile(hits[0], d / 'expected' / exp)
        elif (d / 'expected' / exp).exists():
            print('run produced no %s but expected/ has one: nothing more written' % exp)
            return 1
    write_manifest(fx)
    print('wrote %s/expected and MANIFEST.tsv (hold %s, %d identical runs)' % (name, hold, a.n))
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    p = sub.add_parser('oracle')
    p.add_argument('--n', type=int, default=2)
    p.add_argument('--fixtures', default=str(sessions.FIXTURES))
    p.add_argument('--keep', action='store_true', help='keep the containers after the run (default: always removed)')
    p.add_argument('--jobs', type=int, default=None, help='containers at once (default: $JOBS, else a quarter of the cores up to 8; 1 = serial)')
    p.add_argument('--skip-manifest', action='store_true', help='only for experiments on a COPY of the fixtures (e.g. proving the test can fail)')
    p.add_argument('sessions', nargs='*')
    p = sub.add_parser('validate')
    p.add_argument('--n', type=int, default=5)
    p.add_argument('--rec-dir', default=str(lab.OUT / 'rec'))
    p.add_argument('sessions', nargs='*')
    p = sub.add_parser('goldens')
    p.add_argument('--n', type=int, default=5)
    p.add_argument('--rec-dir', default=str(lab.OUT / 'rec'))
    p = sub.add_parser('regen', help='re-capture expected/ of ONE committed session (OWNER_APPROVED=yes)')
    p.add_argument('--n', type=int, default=10)
    p.add_argument('session')
    p = sub.add_parser('manifest-check')
    p.add_argument('--fixtures', default=str(sessions.FIXTURES))
    a = ap.parse_args()
    if a.cmd == 'oracle':
        sys.exit(cmd_oracle(a))
    if a.cmd == 'validate':
        sys.exit(cmd_validate(a))
    if a.cmd == 'goldens':
        sys.exit(cmd_goldens(a))
    if a.cmd == 'regen':
        sys.exit(cmd_regen(a))
    if a.cmd == 'manifest-check':
        sys.exit(manifest_check(Path(a.fixtures).resolve()))


if __name__ == '__main__':
    main()
