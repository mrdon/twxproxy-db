#!/usr/bin/env python3
"""Replays of the committed sessions through the ORACLE under another chunk policy, and the expected
files made from them (the oracle's output under that policy: proposed goldens, never written under
fixtures/).

  policy_lab.py oracle   --policy split:64 [--gap-ms MS] [--hold-ms MS] [--n 5] --out DIR [SESSION...]
  policy_lab.py stable   DIR                         per session: are the N runs byte-identical?
  policy_lab.py expected DIR --to OUTDIR             copy run-00 of every STABLE session to
                                                     OUTDIR/SESSION/expected/<golden names>

The lab is a private compose project (REPLAY_PROJECT, default `twxsplit`, subnet 10.79.0.0/24, runner
10.79.0.10): it never touches `twx` or `twxreplay`. The runner address shows in the oracle's banner and
log; it is rewritten to the golden runner address 10.77.0.10 (same length) in the copied run files, so
the result is what the `twxreplay` lab would give. Runs land in DIR/SESSION/run-NN (lab.replay_once layout).
"""
from __future__ import annotations

import argparse
import glob
import hashlib
import json
import os
import shutil
import sys
from pathlib import Path

os.environ.setdefault('REPLAY_PROJECT', 'twxsplit')
os.environ.setdefault('REPLAY_SUBNET', '10.79.0.0/24')
os.environ.setdefault('REPLAY_RUNNER_IP', '10.79.0.10')
HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
os.environ.setdefault('REPLAY_OUT', str(REPO / 'out' / ('replay-%s' % os.environ['REPLAY_PROJECT'])))
sys.path.insert(0, str(HERE))
import lab  # noqa: E402
import sessions  # noqa: E402

GOLDEN_IP = b'10.77.0.10'
FX = REPO / 'fixtures' / 'golden' / 'replay'


def rewrite_ip(run: Path):
    ip = os.environ['REPLAY_RUNNER_IP'].encode()
    assert len(ip) == len(GOLDEN_IP)
    for rel in sessions.EXPECTED.values():
        for f in glob.glob(str(run / rel)):
            b = Path(f).read_bytes()
            if ip in b:
                Path(f).write_bytes(b.replace(ip, GOLDEN_IP))


def cmd_oracle(a):
    names = a.sessions or sorted(p.name for p in FX.iterdir() if p.is_dir())
    pin = json.loads((FX / 'replay.json').read_text())['clock']
    out = Path(a.out).resolve()
    lab.down()
    try:
        lab.up('replay', env={'REPLAY_FAKETIME': pin})
        for name in names:
            d = FX / name
            inj = d / 'inject.json'
            hold = sessions.reply_hold(name, FX)
            if hold and a.hold_ms is not None:
                hold = dict(hold, ms=a.hold_ms) if a.hold_ms > 0 else None
            for i in range(a.n):
                run = out / name / ('run-%02d' % i)
                r = lab.replay_once(d / 'server.srv.jsonl', d / 'terminal.term.jsonl', run, policy=a.policy,
                                    gap_ms=a.gap_ms, inject=json.loads(inj.read_text()) if inj.exists() else None,
                                    scripts=sessions.read_scripts(d), hold=hold)
                rewrite_ip(run)
                (run / 'policy.json').write_text(json.dumps(dict(policy=a.policy, gap_ms=a.gap_ms, hold=hold)))
                print('%s %s run %d: fake=%s drive=%s recv=%s' % (a.policy, name, i, r['fake'].get('status'),
                      r['drive'].get('status'), r['drive'].get('recv_bytes')), flush=True)
    finally:
        lab.down()
    return 0


def digest(run: Path):
    d = {}
    for key, rel in sessions.EXPECTED.items():
        m = glob.glob(str(run / rel))
        if m:
            d[key] = hashlib.sha256(Path(m[0]).read_bytes()).hexdigest()
    for k in ('fake-result.json', 'drive-result.json'):
        p = run / k
        d[k] = json.loads(p.read_text()).get('status') if p.exists() else 'no-result'
    return d


def stability(root: Path):
    res = {}
    for sd in sorted(p for p in root.iterdir() if p.is_dir()):
        runs = sorted(sd.glob('run-*'))
        if not runs:
            continue
        ds = [digest(r) for r in runs]
        ok = all(x.get('fake-result.json') == 'ok' and x.get('drive-result.json') == 'ok' for x in ds)
        same = all(x == ds[0] for x in ds)
        golden = {}
        for key in sessions.EXPECTED:
            g = FX / sd.name / 'expected' / key
            if g.exists() and key in ds[0]:
                golden[key] = hashlib.sha256(g.read_bytes()).hexdigest() == ds[0][key]
        # stable: every run byte-identical with the same fake/drive status. A run that stalls (the
        # terminal never sees an anchor because the proxy re-wrapped a read) is still a valid,
        # reproducible output when every run stalls at the same byte.
        res[sd.name] = dict(runs=len(runs), status_ok=ok, stable=same,
                            status=(ds[0].get('fake-result.json'), ds[0].get('drive-result.json')),
                            distinct={k: len({x.get(k) for x in ds}) for k in sessions.EXPECTED},
                            equals_coalesce_golden=golden)
    return res


def cmd_stable(a):
    res = stability(Path(a.dir))
    for n, r in res.items():
        print('%-22s runs=%d status=%s/%s stable=%s distinct=%s golden-equal=%s' % (
            n, r['runs'], r['status'][0], r['status'][1], r['stable'], {k: v for k, v in r['distinct'].items() if v != 1},
            {k: v for k, v in r['equals_coalesce_golden'].items() if not v} or 'all'))
    return 0


def cmd_expected(a):
    root = Path(a.dir)
    to = Path(a.to)
    res = stability(root)
    for n, r in res.items():
        if not r['stable']:
            print('not stable, left out: %s' % n)
            continue
        run = root / n / 'run-00'
        dst = to / n / 'expected'
        if dst.exists():
            shutil.rmtree(dst)
        dst.mkdir(parents=True)
        for key, rel in sessions.EXPECTED.items():
            m = glob.glob(str(run / rel))
            if m:
                shutil.copy(m[0], dst / key)
        shutil.copy(run / 'policy.json', to / n / 'policy.json')
        print('expected: %s (%d runs identical)' % (dst, r['runs']))
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    o = sub.add_parser('oracle')
    o.add_argument('--policy', required=True)
    o.add_argument('--gap-ms', type=float, default=0.0)
    o.add_argument('--hold-ms', type=float, default=None, help='replace the session reply_hold delay (0 = none)')
    o.add_argument('--n', type=int, default=5)
    o.add_argument('--out', required=True)
    o.add_argument('sessions', nargs='*')
    s = sub.add_parser('stable')
    s.add_argument('dir')
    e = sub.add_parser('expected')
    e.add_argument('dir')
    e.add_argument('--to', required=True)
    a = ap.parse_args()
    return {'oracle': cmd_oracle, 'stable': cmd_stable, 'expected': cmd_expected}[a.cmd](a)


if __name__ == '__main__':
    sys.exit(main())
