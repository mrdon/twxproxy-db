#!/usr/bin/env python3
"""Stability over several `make verify-scripts` runs: python3 tests/harness/script_stability.py RUN_DIR... > table (markdown).
Reads <run>/summary.json written by verify_scripts.py."""
import json
import sys
from pathlib import Path


def main():
    runs = [Path(a) for a in sys.argv[1:]]
    data = [json.loads((r / 'summary.json').read_text()) for r in runs]
    keys = sorted({c['case'] for d in data for c in d['cases']})
    print('| scenario/script | mode | ' + ' | '.join(r.name for r in runs) + ' | failing checks (per run) |')
    print('|---|---|' + '---|' * len(runs) + '---|')
    for k in keys:
        row, fails, mode = [], [], ''
        for d in data:
            c = next((x for x in d['cases'] if x['case'] == k), None)
            if not c:
                row.append('-')
                fails.append('')
                continue
            mode = c.get('mode', mode)
            row.append('%s (%ss)' % (c['status'], c.get('run', {}).get('wall_s', '?')))
            fails.append(','.join(x['check'] for x in c.get('checks', []) if x['status'] != 'PASS') or '-')
        print('| %s | %s | %s | %s |' % (k, mode, ' | '.join(row), ' / '.join(fails)))
    print()
    print('wall time per run: ' + ', '.join('%s %ss' % (r.name, d.get('wall_s')) for r, d in zip(runs, data)))


if __name__ == '__main__':
    main()
