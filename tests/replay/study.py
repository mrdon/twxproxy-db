#!/usr/bin/env python3
"""Host-side determinism study: N replays of one recording through the oracle.

  study.py --rec sess-new --n 20 --tag base [--policy coalesce] [--gap-ms 0] [--inject F.json]
           [--recreate] [--compose-env KEY=VAL ...] [--oracle-image IMG]

Runs go to out/replay/runs/<tag>/run-NN/ ; then run compare_runs.py on that dir.
"""
import argparse
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lab  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--rec', required=True)
    ap.add_argument('--rec-dir', default=str(lab.OUT / 'rec'))
    ap.add_argument('--n', type=int, default=20)
    ap.add_argument('--tag', required=True)
    ap.add_argument('--policy', default='coalesce')
    ap.add_argument('--gap-ms', type=float, default=0.0)
    ap.add_argument('--inject')
    ap.add_argument('--recreate', action='store_true', help='fresh oracle container per run (default: restart)')
    ap.add_argument('--env', action='append', default=[], help='KEY=VAL for the compose project (e.g. ORACLE_IMAGE)')
    ap.add_argument('--no-up', action='store_true')
    a = ap.parse_args()
    env = dict(kv.split('=', 1) for kv in a.env)
    if not a.no_up:
        lab.up('replay', env=env)
    else:
        lab._ENV.update(lab._gs_env('replay'))
        lab._ENV.update(env)
    inject = json.load(open(a.inject)) if a.inject else None
    base = lab.OUT / 'runs' / a.tag
    summary = []
    for i in range(a.n):
        r = lab.replay_once(Path(a.rec_dir) / (a.rec + '.srv.jsonl'), Path(a.rec_dir) / (a.rec + '.term.jsonl'), base / ('run-%02d' % i), policy=a.policy, gap_ms=a.gap_ms,
                            inject=inject, recreate=a.recreate)
        summary.append({'run': i, 'fake': r['fake'].get('status'), 'drive': r['drive'].get('status'),
                        'recv': r['drive'].get('recv_bytes'), 'total_s': r['total_s']})
        print('run %02d fake=%s drive=%s recv=%s %.1fs' % (i, r['fake'].get('status'), r['drive'].get('status'),
                                                          r['drive'].get('recv_bytes'), r['total_s']), flush=True)
    (base / 'study.json').write_text(json.dumps({'args': vars(a), 'runs': summary}, indent=1))


if __name__ == '__main__':
    main()
