#!/usr/bin/env python3
"""Fan-out of the self-contained test runners over many throwaway containers (stdlib + docker CLI).

  par_run.py port    [--target linux|win64]... [--jobs J] [--out DIR] [SESSION...]   port_lab.py run, one process per (target, session)
  par_run.py gui     [--target linux|win64]... [--jobs J] [--out DIR] [SESSION...]   tests/gui/replay_gui.py run, same fan-out
  par_run.py t1-wine [--pack P]... [--jobs J] [--out DIR] [--twxc PATH]               T1 compare.py --runner wine, one container per pack

port_lab.py and replay_gui.py already run each replay in its own `docker run --rm` container (no network, no
published port, a loopback alias for 10.77.0.10), so they are independent by construction; this script only runs
several of them at once, each with its own --out directory, keeps every unit's output in its own log, and prints
the verdicts in a fixed order (targets in the given order, sessions alphabetically) whatever finished first.
Every unit runs to the end; the exit status is 1 if any unit failed.

Output: <out>/<target>-<session>/ (the runner's files), <out>/<target>-<session>.log (its stdout), <out>/summary.json.
Default out: out/par/<kind>/<run id>. JOBS comes from --jobs, else $JOBS, else a quarter of the cores (max 8).
Containers are named twxpar-<run>-... (port, t1) or twxg-replay-...-<pid> (gui); all are removed on exit/interrupt.
"""
from __future__ import annotations

import argparse
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(REPO / 'tests' / 'harness'))
import par  # noqa: E402

FIXTURES = REPO / 'fixtures' / 'golden' / 'replay'


def session_dirs():
    """{name: dir} of the top-level replay sessions and those of the nested scenario set (replay_tests.session_dirs)"""
    sys.path.insert(0, str(HERE))
    import replay_tests
    return replay_tests.session_dirs(FIXTURES)


def sessions_by_weight(names, dirs=None):
    """slowest first (biggest expected terminal stream), so the long pole starts at once"""
    dirs = dirs or {n: FIXTURES / n for n in names}

    def w(n):
        f = dirs[n] / 'expected' / 'term.recv.raw'
        return -(f.stat().st_size if f.exists() else 0)
    return sorted(names, key=lambda n: (w(n), n))


class Units:
    """Runs command lines as child processes (own process group), JOBS at once, output to a log file each."""

    def __init__(self, run: par.Run):
        self.run = run
        self.procs = {}
        run_cleanup = run.cleanup

        def cleanup():
            for p in list(self.procs.values()):
                if p.poll() is None:
                    try:
                        os.killpg(p.pid, signal.SIGTERM)
                    except OSError:
                        pass
            for pid in [p.pid for p in self.procs.values()]:    # containers named ...-<pid> (gui, port_lab)
                ids = par.docker('ps', '-aq', '--filter', 'name=-%d$' % pid).stdout.split()
                if ids:
                    par.docker('rm', '-f', '-v', *ids)
            run_cleanup()
        run.cleanup = cleanup

    def make(self, key, cmd, log: Path):
        def go():
            log.parent.mkdir(parents=True, exist_ok=True)
            t0 = time.time()
            with open(log, 'w') as f:
                p = subprocess.Popen(cmd, cwd=str(REPO), stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
                self.procs[key] = p
                rc = p.wait()
            return {'rc': rc, 'seconds': round(time.time() - t0, 1), 'log': str(log)}
        return go


def report(done, kind, out: Path, njobs, t0, verbose_fail=True, known_failing=None):
    """known_failing: {unit key: reason}: those units run and are reported (KNOWN-FAILING / now PASSES), but do not set
    the exit status (scn_sessions.KNOWN_FAILING_PORT)."""
    ok = True
    summary = {}
    known_failing = known_failing or {}
    kf_seen = []
    for key, res, err in done:           # `done` is in submission (= report) order
        rc = None if err else res['rc']
        good = rc == 0
        kf = key in known_failing
        if kf:
            kf_seen.append((key, good))
        else:
            ok = ok and good
        verdict = ('PASS' if good else 'FAIL') if not kf else ('KNOWN-FAILING' if not good else 'PASS (listed as known-failing: remove it from the list)')
        print('%s %-34s %s' % (verdict, key, '(%.0fs)' % res['seconds'] if res else 'harness error: %s' % err), flush=True)
        if res:
            log = Path(res['log']).read_text(errors='replace')
            lines = log.splitlines()
            keep = [l for l in lines if l.startswith(('PASS', 'FAIL', '    ', 'port replay', 'GUI replay', 'T1:', 'SKIPPED', '  FAIL'))] if good else lines[-60:]
            for l in keep[:80]:
                print('    | ' + l)
        summary[key] = dict(res or {}, rc=rc, error=repr(err) if err else None, known_failing=known_failing.get(key))
    out.mkdir(parents=True, exist_ok=True)
    (out / 'summary.json').write_text(json.dumps(summary, indent=1))
    print('\n%s: %d/%d units pass, JOBS=%d, %.0fs total (logs and files under %s)' % (
        kind, sum(1 for v in summary.values() if v['rc'] == 0), len(summary), njobs, time.time() - t0, out))
    if kf_seen:
        print('*' * 100)
        print('KNOWN-FAILING units (not counted in the exit status; findings in fixtures/golden/replay/scenario/README.md):')
        for key, good in kf_seen:
            print('  %-44s %s  -- %s' % (key, 'passes now' if good else 'FAILS', known_failing[key]))
        print('*' * 100)
    return 0 if ok else 1


def cmd_replay(a, kind):
    run = par.Run(kind)
    units = Units(run)
    njobs = par.jobs(a.jobs)
    out = Path(a.out) if a.out else REPO / 'out' / 'par' / kind / run.id
    out = out if out.is_absolute() else REPO / out
    dirs = session_dirs()
    names = sessions_by_weight(sorted(dirs), dirs)
    if kind == 'gui':           # the GUI replay has no stored login / script tree: top-level sessions only
        scn = [n for n in names if dirs[n].parent != FIXTURES]
        if scn:
            print('SKIPPED: GUI replay of the %d scenario sessions (tests/gui/replay_gui.py has no stored login or script '
                  'tree): %s' % (len(scn), ', '.join(scn)), flush=True)
        names = [n for n in names if dirs[n].parent == FIXTURES]
    if a.sessions:
        bad = [s for s in a.sessions if s not in names]
        if bad:
            sys.exit('unknown session(s): %s' % ', '.join(bad))
        names = [n for n in names if n in a.sessions]
    targets = a.target or ['linux']
    tasks, order = [], []
    for t in targets:
        for n in names:
            key = '%s:%s' % (t, n)
            d = out / ('%s-%s' % (t, n))
            if kind == 'port':
                cmd = [sys.executable, str(HERE / 'port_lab.py'), 'run', '--target', t, '--out', str(d),
                       '--name-prefix', run.cname('port'), n]
                if dirs[n].parent != FIXTURES:      # nested scenario set: its own dir; no fragmenting goldens there
                    cmd[3:3] = ['--fixtures', str(dirs[n].parent), '--no-frag']
            else:
                cmd = [sys.executable, str(REPO / 'tests' / 'gui' / 'replay_gui.py'), 'run', '--target', t, '--out', str(d), n]
            tasks.append((key, units.make(key, cmd, out / ('%s-%s.log' % (t, n)))))
    t0 = time.time()
    print('%s replay: %d units (%s x %d sessions), JOBS=%d, run id %s' % (kind, len(tasks), '+'.join(targets), len(names), njobs, run.id), flush=True)
    kf = {}
    if kind == 'port':
        import scn_sessions
        if any(dirs[n].parent != FIXTURES for n in names):
            scn_sessions.build_stage()          # the scenario sessions' script tree (out/replay-scn/stage)
        # keys: SESSION (every target) or TARGET:SESSION
        kf = {'%s:%s' % (t, n): r for t in targets for n, r in scn_sessions.KNOWN_FAILING_PORT.items() if n in names}
        kf.update({k: r for k, r in scn_sessions.KNOWN_FAILING_PORT.items() if ':' in k and k.split(':', 1)[1] in names
                   and k.split(':', 1)[0] in targets})
    try:
        done = par.run_all(tasks, njobs, log=lambda m: print(m, flush=True))
    finally:
        run.cleanup()
    return report(done, '%s replay' % kind, out, njobs, t0, known_failing=kf)


def cmd_t1(a):
    run = par.Run('t1-wine')
    units = Units(run)
    njobs = par.jobs(a.jobs)
    out = Path(a.out) if a.out else REPO / 'out' / 'par' / 't1-wine' / run.id
    out = out if out.is_absolute() else REPO / out
    packs = a.pack
    if not packs:
        r = subprocess.run([sys.executable, '-c', (
            "import importlib.util,sys;sys.dont_write_bytecode=True;"
            "s=importlib.util.spec_from_file_location('g','tests/golden/make_t1_goldens.py');m=importlib.util.module_from_spec(s);"
            "s.loader.exec_module(m);print(' '.join(m.PACKS))")], cwd=str(REPO), stdout=subprocess.PIPE, text=True, check=True)
        packs = r.stdout.split()
    uid, gid = os.getuid(), os.getgid()
    tasks = []
    for p in packs:
        rel = os.path.relpath(out / p, REPO)
        # a persistent wineserver (started once, prefix initialised once): without it every compile starts and stops
        # its own wineserver (about 4.6 s per script instead of 0.1 s)
        inner = ('WINEDEBUG=-all wineserver -p; WINEDEBUG=-all wine wineboot -u >/dev/null 2>&1; '
                 'python3 tests/t1/compare.py --twxc %s --runner wine --jobs 1 --pack %s --out %s; rc=$?; '
                 'chown -R %d:%d %s 2>/dev/null; exit $rc' % (a.twxc, p, rel, uid, gid, rel))
        cmd = [sys.executable, str(REPO / 'tests' / 'lib' / 'with_slots.py'), '1', '--label', 't1-wine ' + p, '--',
               'docker', 'run', '--rm', '--name', run.cname('t1', p), *run.labels(), '-v', '%s:/work' % REPO, '-w', '/work',
               '-e', 'HOME=/tmp/home', '-e', 'PYTHONDONTWRITEBYTECODE=1', 'twx/wine-base', 'sh', '-c', inner]
        tasks.append((p, units.make(p, cmd, out / ('%s.log' % p))))
    t0 = time.time()
    print('T1 under wine: %d packs, one container each (sequential inside), JOBS=%d, run id %s' % (len(tasks), njobs, run.id), flush=True)
    try:
        done = par.run_all(tasks, njobs, log=lambda m: print(m, flush=True))
    finally:
        run.cleanup()
    rc = report(done, 'T1 wine', out, njobs, t0)
    tot = ok = 0
    for p in packs:
        f = out / p / 'report.json'
        if f.exists():
            j = json.loads(f.read_text())
            tot += j['total']
            ok += j['passed']
    print('T1 wine total: %d/%d rows match' % (ok, tot))
    return rc if tot else 1


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    for k in ('port', 'gui'):
        p = sub.add_parser(k)
        p.add_argument('--target', action='append', choices=['linux', 'win64'])
        p.add_argument('--jobs', type=int)
        p.add_argument('--out')
        p.add_argument('sessions', nargs='*')
    p = sub.add_parser('t1-wine')
    p.add_argument('--pack', action='append')
    p.add_argument('--jobs', type=int)
    p.add_argument('--out')
    p.add_argument('--twxc', default='out/bin/win64/twxc.exe')
    a = ap.parse_args()
    sys.exit(cmd_t1(a) if a.cmd == 't1-wine' else cmd_replay(a, a.cmd))


if __name__ == '__main__':
    main()
