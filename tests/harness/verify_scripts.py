#!/usr/bin/env python3
"""make verify-scripts: scenario script tests, the original (oracle) against the port, host side orchestrator.

For EACH scenario (in parallel, JOBS at once) two private stacks are started, one with the original under Wine and one
with the port's twxpd, each with its OWN TWGS restored to that scenario and the prepared player's login stored in the
proxy database (docker/twgs/SCENARIOS.md). The scenario's cases run one after the other on those stacks; before every
case TWGS is restored again and the proxy container is replaced (fresh database, settings and script directory), so
cases are independent. The oracle and the port run each case at the same time.

  verify_scripts.py [--scenario S,...] [--case SCENARIO/NAME,...] [--out DIR] [--list]

Env: JOBS (scenarios at once; default all of them), PAR_ID, VS_OUT (results dir, default test-results/phase3/scripts),
PORT_KIND=gui (make verify-gui-scripts: the port is the Lazarus GUI under Xvfb),
TWX_ORIG_IMAGE / TWX_PORT_IMAGE / TWGS_IMAGE (images), VS_KEEP=1 (keep stacks on exit: debugging).
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import par  # noqa: E402
import script_cases as SC  # noqa: E402
import scriptstack as SS  # noqa: E402

REPO = HERE.parents[1]
sys.path.insert(0, str(REPO / 'tests' / 'lib'))
import slots  # noqa: E402  (host-wide limit on Wine/Xvfb containers)


def log(msg):
    print('[%s] %s' % (time.strftime('%H:%M:%S'), msg), flush=True)


def image_scenarios():
    """Scenario snapshots the TWGS image has (its own reset-twgs.sh --list; nothing is started); None when that cannot be told."""
    img = os.environ.get('TWGS_IMAGE', 'twx/twgs')
    try:
        r = subprocess.run(['docker', 'run', '--rm', '--entrypoint', '/opt/twgs/reset-twgs.sh', img, '--list'],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        return None
    names = [ln.split()[0] for ln in r.stdout.splitlines() if ln.strip()]
    return set(names) if r.returncode == 0 and names else None


def tap_files(live: Path):
    return {f.name: f.stat().st_mtime for f in live.glob('tap-*.srv.jsonl')}


def run_side(stack: SS.Stack, case: SC.Case, outdir: Path, result: dict, runs_rel: str):
    side = stack.side
    t0 = time.time()
    try:
        before = tap_files(stack.live)
        stack.creds = SC.creds(case.scenario, case.use_login)
        stack.prepare(case.files)
        stack.dc('exec', '-T', stack.svc, 'touch', '/tmp/.scn-marker')
        t1 = time.time()
        r = stack.exec_runner(['python3', '-u', '/work/tests/harness/script_session.py', '--side', side, '--case',
                               '%s/%s' % (case.scenario, case.name), '--out', '/work/%s' % runs_rel], timeout=case.timeout)
        (outdir / 'session.log').write_text(r.stdout)
        result[side] = {'rc': r.returncode, 'session_s': round(time.time() - t1, 1)}
    except subprocess.TimeoutExpired:
        stack.exec_runner(['pkill', '-f', 'script_session.py'])
        result[side] = {'rc': 'timeout', 'session_s': round(time.time() - t0, 1)}
        (outdir / 'session.log').write_text('session exceeded %ds and was killed\n' % case.timeout)
    except Exception as e:      # noqa: BLE001
        result[side] = {'rc': 'error', 'error': repr(e)}
        (outdir / 'session.log').write_text('orchestrator error: %r\n' % e)
        return
    try:
        stack.collect(outdir / 'proxy')
    finally:
        stack.stop_proxy()
    time.sleep(1.5)                                   # the tap finalises its file when the proxy side closes
    for name, mt in sorted(tap_files(stack.live).items(), key=lambda kv: kv[1]):
        if name not in before:
            shutil.copyfile(stack.live / name, outdir / name.replace('tap-', 'upstream-'))
    result[side]['total_s'] = round(time.time() - t0, 1)


def run_scenario(run, scen, cases, root: Path, stage: Path, rundir: Path):
    # oracle stack = TWGS + oracle (2 slots); port stack = TWGS (1) + the GUI under Xvfb when PORT_KIND=gui (1). Held for the whole
    # scenario, taken at once, BEFORE any container starts (and before the case timeouts, which only run inside).
    with slots.slots(5 if os.environ.get('PORT_KIND') == 'gui' else 4, 'verify-scripts ' + scen):
        return _run_scenario(run, scen, cases, root, stage, rundir)


def _run_scenario(run, scen, cases, root: Path, stage: Path, rundir: Path):
    stacks = {}
    for side in ('oracle', 'port'):
        live = rundir / scen / side
        shutil.copytree(stage, live / 'stage-scripts')
        stacks[side] = SS.Stack(run, scen, side, live, SC.creds(scen), live / 'stage-scripts', log)
    ths = [threading.Thread(target=stacks[s].up_base) for s in stacks]
    t0 = time.time()
    for t in ths:
        t.start()
    for t in ths:
        t.join()
    log('%s: stacks up (%.0fs)' % (scen, time.time() - t0))
    out = []
    for case in cases:
        final = root / scen / case.name
        # the runner container sees the repository as /work: a results dir outside it (VS_OUT in another checkout,
        # e.g. from a git worktree) is written inside the run dir first and moved to VS_OUT after the comparison
        d = final if final.resolve().is_relative_to(REPO.resolve()) else rundir / 'results' / scen / case.name
        for x in {d, final}:
            if x.exists():
                shutil.rmtree(x)
        for side in ('oracle', 'port'):
            (d / side).mkdir(parents=True)
        res: dict = {}
        t0 = time.time()
        ths = [threading.Thread(target=run_side, args=(stacks[s], case, d / s, res, os.path.relpath(d / s, REPO))) for s in stacks]
        for t in ths:
            t.start()
        for t in ths:
            t.join()
        res['wall_s'] = round(time.time() - t0, 1)
        log('%s/%s: sessions done in %.0fs  %s' % (scen, case.name, res['wall_s'], {k: v.get('rc') for k, v in res.items() if isinstance(v, dict)}))
        try:
            import script_compare as CMP
            summ = CMP.compare_case(case, d)
        except Exception as e:      # noqa: BLE001
            import traceback
            summ = {'case': '%s/%s' % (scen, case.name), 'status': 'FAIL', 'error': 'COMPARE EXCEPTION %r\n%s' % (e, traceback.format_exc()[-1500:])}
        summ['run'] = res
        import script_report as REP0
        (d / 'summary.json').write_text(REP0.scrub(json.dumps(summ, indent=1, default=str)) + '\n')
        if d != final:
            final.parent.mkdir(parents=True, exist_ok=True)
            shutil.move(str(d), str(final))
        out.append(summ)
        log('%s/%s: %s' % (scen, case.name, summ.get('status')))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--scenario')
    ap.add_argument('--case')
    ap.add_argument('--out')
    ap.add_argument('--list', action='store_true')
    a = ap.parse_args()
    if a.list:
        for k, c in SC.CASES.items():
            print('%-34s %-10s %s' % (k, c.mode, c.title))
        return 0
    root = Path(a.out or os.environ.get('VS_OUT') or REPO / 'test-results' / 'phase3' / 'scripts')
    want_s = a.scenario.split(',') if a.scenario else None
    want_c = a.case.split(',') if a.case else None
    todo: dict[str, list] = {}
    for k, c in SC.CASES.items():
        if want_s and c.scenario not in want_s:
            continue
        if not want_c and c.name.startswith('x_'):
            continue                      # exploratory probes only run when named
        if want_c and k not in want_c and c.name not in want_c:
            continue
        todo.setdefault(c.scenario, []).append(c)
    if not todo:
        print('no case selected')
        return 2
    skipped = []
    have = image_scenarios()
    if have is not None:
        for scen in list(todo):
            if scen not in have:
                print('*' * 100, flush=True)
                log('SKIPPED scenario %s (%d cases): TWGS image %s has no such scenario (has: %s). Not run, not a pass.' % (
                    scen, len(todo[scen]), os.environ.get('TWGS_IMAGE', 'twx/twgs'), ' '.join(sorted(have))))
                print('*' * 100, flush=True)
                for c in todo.pop(scen):
                    skipped.append({'case': '%s/%s' % (scen, c.name), 'title': c.title, 'mode': c.mode, 'status': 'SKIPPED',
                                    'error': 'TWGS image %s has no scenario %s' % (os.environ.get('TWGS_IMAGE', 'twx/twgs'), scen)})
    if not todo:
        log('nothing left to run (%d cases skipped)' % len(skipped))
        return 0 if skipped else 2
    run = par.Run('verify-scripts')
    rundir = REPO / 'out' / 'par' / 'verify-scripts' / run.id
    shutil.rmtree(rundir, ignore_errors=True)
    stage = rundir / 'stage'
    # a private copy of the port binary: `make build` (a verify-headless, another worker) replaces out/bin/... while stacks run
    rundir.mkdir(parents=True, exist_ok=True)
    import hashlib
    if os.environ.get('PORT_KIND') == 'gui':      # the port = the Lazarus GUI (Qt6) under Xvfb (docker/compose.gui.yaml)
        shutil.copy2(REPO / 'out' / 'bin' / 'linux-x86_64' / 'twxp-qt6', rundir / 'twxp')
        os.environ['TWX_PORT_GUI_BIN'] = str(rundir / 'twxp')
        bld = 'GUI twxp-qt6 md5 %s' % hashlib.md5((rundir / 'twxp').read_bytes()).hexdigest()
    else:
        shutil.copy2(REPO / 'out' / 'bin' / 'linux-x86_64' / 'twxpd', rundir / 'twxpd')
        os.environ['TWX_PORT_BIN'] = str(rundir / 'twxpd')
        bld = '%s md5 %s' % (subprocess.run([str(rundir / 'twxpd'), '--version'], stdout=subprocess.PIPE, text=True).stdout.strip(),
                             hashlib.md5((rundir / 'twxpd').read_bytes()).hexdigest())
    root.mkdir(parents=True, exist_ok=True)
    (root / 'port-build.txt').write_text(bld + '\n')
    subprocess.run([str(HERE / 'stage_scripts.sh'), str(stage)], check=True, stdout=subprocess.DEVNULL, cwd=REPO)
    njobs = par.jobs() if os.environ.get('JOBS') else len(todo)
    log('run %s: %d scenarios, %d cases, JOBS=%d' % (run.id, len(todo), sum(map(len, todo.values())), njobs))
    t0 = time.time()
    tasks = [(scen, (lambda scen=scen, cs=cs: run_scenario(run, scen, cs, root, stage, rundir))) for scen, cs in todo.items()]
    results = par.run_all(tasks, njobs, log=log)
    summaries = []
    for key, res, err in results:
        if err:
            log('scenario %s FAILED to run: %r' % (key, err))
            summaries.append({'case': key, 'status': 'FAIL', 'error': 'scenario run failed: %r' % err})
        else:
            summaries.extend(res)
    summaries.extend(skipped)
    try:
        import script_report as REP
        REP.write_report(root, summaries, time.time() - t0)
    except ImportError:
        pass
    (root / 'summary.json').write_text(json.dumps({'wall_s': round(time.time() - t0, 1), 'cases': summaries}, indent=1, default=str) + '\n')
    bad = [s for s in summaries if s.get('status') not in ('PASS', 'SKIPPED')]
    log('done in %.0fs: %d cases, %d not PASS, %d SKIPPED (scenario missing in the TWGS image)' % (time.time() - t0, len(summaries), len(bad), len(skipped)))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
