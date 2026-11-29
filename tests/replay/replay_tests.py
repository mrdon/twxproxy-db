#!/usr/bin/env python3
"""Host-side entry point of the replay tests (stdlib + docker CLI; used by the Makefile).

  replay_tests.py oracle   [--n 2] [--fixtures DIR] [--keep] [SESSION...]   T3/T5/T6 through the pinned oracle
  replay_tests.py validate [--n 5] [--rec-dir DIR] [SESSION...]            soundness check of fresh recordings
  replay_tests.py goldens  [--rec-dir DIR] [--n 5]                          write fixtures/golden/replay (OWNER APPROVAL)
  replay_tests.py manifest-check [--fixtures DIR]                          every file equals MANIFEST.tsv
  replay_tests.py port     ...                                             not implemented until Phase 2

Everything runs in the private compose project `twxreplay` (never `twx`); it is torn down at the end.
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


def pick(fx_names, wanted):
    if not wanted:
        return list(fx_names)
    bad = [w for w in wanted if w not in fx_names]
    if bad:
        sys.exit('unknown session(s): %s (have: %s)' % (', '.join(bad), ', '.join(fx_names)))
    return [n for n in fx_names if n in wanted]


def run_session(tag, srv, term, inject, scripts, n, runs_root):
    base = runs_root / tag
    if base.exists():
        shutil.rmtree(base)
    t0 = time.time()
    for i in range(n):
        r = lab.replay_once(srv, term, base / ('run-%02d' % i), policy=sessions.POLICY, inject=inject, scripts=scripts)
        print('  %s run %d/%d: fake=%s drive=%s recv=%s (%.0fs)' % (tag, i + 1, n, r['fake'].get('status'),
              r['drive'].get('status'), r['drive'].get('recv_bytes'), r['total_s']), flush=True)
    return base, time.time() - t0


def cmd_oracle(a):
    fx = Path(a.fixtures).resolve()
    if not a.skip_manifest:
        rc = manifest_check(fx, quiet=True)
        if rc:
            return rc
    names = pick(sorted(p.name for p in fx.iterdir() if p.is_dir()), a.sessions)
    pin = json.loads((fx / 'replay.json').read_text())['clock']
    runs_root = lab.OUT / 'runs' / 'oracle'
    results = {}
    t0 = time.time()
    lab.down()
    try:
        lab.up('replay', env={'REPLAY_FAKETIME': pin})
        for name in names:
            d = fx / name
            inj = d / 'inject.json'
            base, dt = run_session(name, d / 'server.srv.jsonl', d / 'terminal.term.jsonl',
                                   json.loads(inj.read_text()) if inj.exists() else None,
                                   sessions.read_scripts(d), a.n, runs_root)
            rc, out = compare(base, d / 'expected')
            results[name] = (rc, dt, out)
            print('%s %s (%d runs, %.0fs)' % ('PASS' if rc == 0 else 'FAIL', name, a.n, dt), flush=True)
            if rc:
                print(out, flush=True)
    finally:
        if not a.keep:
            lab.down()
    bad = [n for n, (rc, _, _) in results.items() if rc]
    print('\nreplay oracle: %d/%d sessions pass, %d run(s) each, clock pinned at %s, %.0fs total'
          % (len(results) - len(bad), len(results), a.n, pin, time.time() - t0))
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
                                   sessions.inject_for(name), s['scripts'], a.n, runs_root)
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
    for f in sorted(p for p in fx.rglob('*') if p.is_file() and p.name not in ('MANIFEST.tsv', 'README.md')):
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
    have = {p for p in fx.rglob('*') if p.is_file() and p.name not in ('MANIFEST.tsv', 'README.md')}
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
        print('MANIFEST ok: %d files' % len(want))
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
                                  sessions.inject_for(name), s['scripts'], a.n, runs_root)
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
        'image': 'twx/twx-original-pinned (libfaketime 0.9.12, i386 loader only)'}, indent=1) + '\n')
    write_manifest(fx)
    print('wrote %s' % fx)
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    p = sub.add_parser('oracle')
    p.add_argument('--n', type=int, default=2)
    p.add_argument('--fixtures', default=str(sessions.FIXTURES))
    p.add_argument('--keep', action='store_true')
    p.add_argument('--skip-manifest', action='store_true', help='only for experiments on a COPY of the fixtures (e.g. proving the test can fail)')
    p.add_argument('sessions', nargs='*')
    p = sub.add_parser('validate')
    p.add_argument('--n', type=int, default=5)
    p.add_argument('--rec-dir', default=str(lab.OUT / 'rec'))
    p.add_argument('sessions', nargs='*')
    p = sub.add_parser('goldens')
    p.add_argument('--n', type=int, default=5)
    p.add_argument('--rec-dir', default=str(lab.OUT / 'rec'))
    p = sub.add_parser('manifest-check')
    p.add_argument('--fixtures', default=str(sessions.FIXTURES))
    a = ap.parse_args()
    if a.cmd == 'oracle':
        sys.exit(cmd_oracle(a))
    if a.cmd == 'validate':
        sys.exit(cmd_validate(a))
    if a.cmd == 'goldens':
        sys.exit(cmd_goldens(a))
    if a.cmd == 'manifest-check':
        sys.exit(manifest_check(Path(a.fixtures).resolve()))


if __name__ == '__main__':
    main()
