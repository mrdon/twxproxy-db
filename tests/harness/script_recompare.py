#!/usr/bin/env python3
"""Re-run the comparison on artifacts already collected (after changing script_compare.py), rewrite summary.json and
report.md. Usage: script_recompare.py [RESULTS_DIR] [--out DIR] [scenario/name ...]

--out DIR writes the per-case summary.json files, summary.json and report.md under DIR (same layout) and leaves the
results directory untouched."""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import script_cases as SC  # noqa: E402
import script_compare as CMP  # noqa: E402
import script_report as REP  # noqa: E402


def main():
    args = sys.argv[1:]
    out_root = None
    if '--out' in args:
        i = args.index('--out')
        out_root = Path(args[i + 1])
        del args[i:i + 2]
    root = Path(args[0] if args else 'test-results/phase3/scripts')
    dest = out_root or root
    want = set(args[1:])
    out = []
    for sj in sorted(root.glob('*/*/summary.json')):
        key = '%s/%s' % (sj.parent.parent.name, sj.parent.name)
        if want and key not in want:
            continue
        if key not in SC.CASES:
            continue
        old = json.loads(sj.read_text())
        summ = CMP.compare_case(SC.CASES[key], sj.parent)
        summ['run'] = old.get('run', {})
        tgt = dest / sj.parent.parent.name / sj.parent.name / 'summary.json'
        tgt.parent.mkdir(parents=True, exist_ok=True)
        tgt.write_text(REP.scrub(json.dumps(summ, indent=1, default=str)) + '\n')
        out.append(summ)
        print('%-36s %s  %s' % (key, summ['status'], ','.join(c['check'] for c in summ['checks'] if c['status'] != 'PASS')))
    old = json.loads((root / 'summary.json').read_text()) if (root / 'summary.json').exists() else {}
    wall = old.get('wall_s', 0)
    dest.mkdir(parents=True, exist_ok=True)
    REP.write_report(dest, out, wall)
    if not want:
        (dest / 'summary.json').write_text(REP.scrub(json.dumps({'wall_s': wall, 'cases': out}, indent=1, default=str)) + '\n')


if __name__ == '__main__':
    main()
