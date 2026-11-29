#!/usr/bin/env python3
"""Re-run the comparison on artifacts already collected (after changing script_compare.py), rewrite summary.json and
report.md. Usage: script_recompare.py [RESULTS_DIR] [scenario/name ...]"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import script_cases as SC  # noqa: E402
import script_compare as CMP  # noqa: E402
import script_report as REP  # noqa: E402


def main():
    root = Path(sys.argv[1] if len(sys.argv) > 1 else 'test-results/phase3/scripts')
    want = set(sys.argv[2:])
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
        sj.write_text(REP.scrub(json.dumps(summ, indent=1, default=str)) + '\n')
        out.append(summ)
        print('%-36s %s  %s' % (key, summ['status'], ','.join(c['check'] for c in summ['checks'] if c['status'] != 'PASS')))
    old = json.loads((root / 'summary.json').read_text()) if (root / 'summary.json').exists() else {}
    wall = old.get('wall_s', 0)
    REP.write_report(root, out, wall)
    if not want:
        (root / 'summary.json').write_text(REP.scrub(json.dumps({'wall_s': wall, 'cases': out}, indent=1, default=str)) + '\n')


if __name__ == '__main__':
    main()
