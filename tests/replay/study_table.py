#!/usr/bin/env python3
"""Markdown table of a set of study dirs: per stream, runs identical to the modal version, raw and masked.

  study_table.py out/replay-dryrun/runs/TAG [TAG...]
"""
import hashlib
import os
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import normalize  # noqa: E402

STREAMS = [('term.recv.raw', 'proxy->terminal'), ('p2s.raw', 'proxy->server'),
           ('oracle-data/data/test.xdb', '.xdb'), ('oracle-data/logs/*.log', 'log file'),
           ('var-dump.txt', 'var dump'), ('script-list.txt', 'script list')]


def load(run, s):
    f = run / s
    if '*' in s:
        hits = sorted(run.glob(s))
        f = hits[0] if hits else f
    return f.read_bytes() if f.exists() else None


def cell(runs, s, mask):
    vals = [load(r, s) for r in runs]
    vals = [v for v in vals if v is not None]
    if not vals:
        return None
    if mask:
        vals = [normalize.norm_for(s)(v) for v in vals]
    c = Counter(hashlib.sha1(v).hexdigest() for v in vals)
    return '%d/%d' % (c.most_common(1)[0][1], len(vals))


def main():
    print('| study | runs | status ok | ' + ' | '.join(n for _, n in STREAMS) + ' |')
    print('|---|---|---|' + '---|' * len(STREAMS))
    for d in sys.argv[1:]:
        runs = sorted(p for p in Path(d).glob('run-*') if p.is_dir())
        if not runs:
            continue
        ok = sum(1 for r in runs if (r / 'fake-result.json').exists() and '"ok"' in (r / 'fake-result.json').read_text()
                 and '"ok"' in (r / 'drive-result.json').read_text())
        for mask in (False, True):
            cells = [cell(runs, s, mask) for s, _ in STREAMS]
            if mask and cells == [cell(runs, s, False) for s, _ in STREAMS]:
                continue
            print('| %s%s | %d | %d | %s |' % (Path(d).name, ' (masked)' if mask else '', len(runs), ok,
                                            ' | '.join(c or '-' for c in cells)))


if __name__ == '__main__':
    main()
