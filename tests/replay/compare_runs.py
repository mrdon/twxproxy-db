#!/usr/bin/env python3
"""Compare the runs of one study (out/replay/runs/<tag>/run-NN) stream by stream.

  compare_runs.py RUNS_DIR [--streams term.recv.raw p2s.raw ...] [--max-diffs 12] [--json OUT]
                  [--expected DIR] [--mask]

Exit status: 0 only if every run is byte-identical (to the other runs, or with --expected to the files in DIR:
term.recv.raw p2s.raw test.xdb proxy.log script-list.txt var-dump.txt), every run has the same streams, and every
run's fake-result.json / drive-result.json say "ok". 1 on any difference or missing stream, 2 if there are no runs.

For each stream: how many runs are byte-identical to the most common version, and every
distinct difference (byte ranges vs. the reference run, with context), classified. For the
.xdb the difference is also reported per field (header / sector N field / dynamic area) using
the layout from docs/file-formats.md section 1.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import struct
import sys
from collections import Counter, defaultdict
from pathlib import Path

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'harness'))
import xdb  # noqa: E402
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import normalize  # noqa: E402

STREAMS = ['term.recv.raw', 'term.sent.raw', 'p2s.raw', 'oracle-data/data/test.xdb', 'oracle-data/logs/*.log',
           'script-list.txt', 'var-dump.txt']

HEADER_FIELDS = [  # (name, offset, size, kind)
    ('ProgramName', 0, 13, 's'), ('Version', 13, 1, 'b'), ('Sectors', 14, 2, 'w'), ('StarDock', 16, 2, 'w'),
    ('Alpha', 18, 2, 'w'), ('Rylos', 20, 2, 'w'), ('Address', 22, 41, 's'), ('Description', 63, 41, 's'),
    ('ServerPort', 104, 2, 'w'), ('ListenPort', 106, 2, 'w'), ('LoginScript', 108, 256, 's'),
    ('Password', 364, 41, 's'), ('LoginName', 405, 41, 's'), ('Game', 446, 1, 'b'), ('IconFile', 447, 256, 's'),
    ('UseRLogin', 703, 1, 'b'), ('UseLogin', 704, 1, 'b'), ('RobFactor', 705, 1, 'b'), ('StealFactor', 706, 1, 'b'),
    ('pad707', 707, 5, 'p'), ('LastPortCIM', 712, 8, 'd')]
SECTOR_FIELDS = [
    ('Warp', 0, 12, 'w'), ('pad12', 12, 4, 'p'), ('Port.Name', 16, 41, 's'), ('Port.Dead', 57, 1, 'b'),
    ('Port.BuildTime', 58, 1, 'b'), ('Port.Class', 59, 1, 'b'), ('Port.BuyProduct', 60, 3, 'b'),
    ('Port.Percent', 63, 3, 'b'), ('Port.Amount', 66, 6, 'w'), ('Port.UpDate', 72, 8, 'd'),
    ('NavHaz', 80, 1, 'b'), ('pad81', 81, 3, 'p'), ('Figs', 84, 48, 'o'), ('Armid', 132, 48, 'o'),
    ('Limpet', 180, 48, 'o'), ('Constellation', 228, 41, 's'), ('Beacon', 269, 41, 's'), ('pad310', 310, 2, 'p'),
    ('UpDate', 312, 8, 'd'), ('Anomaly', 320, 1, 'b'), ('pad321', 321, 3, 'p'), ('Density', 324, 4, 'i'),
    ('Warps', 328, 1, 'b'), ('Explored', 329, 1, 'b'), ('pad330', 330, 2, 'p'), ('Ships', 332, 4, 'i'),
    ('Traders', 336, 4, 'i'), ('Planets', 340, 4, 'i'), ('Vars', 344, 4, 'i'), ('pad348', 348, 4, 'p')]


def sha(b):
    return hashlib.sha256(b).hexdigest()[:12]


def diff_ranges(a: bytes, b: bytes):
    """Maximal ranges [i, j) where a and b differ (over the common length), plus a tail length diff."""
    out, i, n = [], 0, min(len(a), len(b))
    while i < n:
        if a[i] != b[i]:
            j = i
            gap = 0
            while j < n and (a[j] != b[j] or gap < 3):  # merge ranges closer than 3 equal bytes
                gap = 0 if a[j] != b[j] else gap + 1
                j += 1
            j -= gap if gap else 0
            out.append((i, j))
            i = j
        else:
            i += 1
    return out, (len(a), len(b))


def show(b: bytes, i, j, ctx=24):
    pre = b[max(0, i - ctx):i].decode('latin-1')
    mid = b[i:j].decode('latin-1')
    return '%r [%r] ' % (pre[-ctx:], mid[:80])


def xdb_fields(ref: bytes, other: bytes):
    """Differences in an .xdb grouped by header/sector field / dynamic area."""
    res = []
    if len(ref) != len(other):
        res.append(('SIZE', 'file size %d vs %d' % (len(ref), len(other))))
    n = min(len(ref), len(other))
    sectors = struct.unpack_from('<H', ref, 14)[0]
    ranges, _ = diff_ranges(ref[:n], other[:n])
    seen = set()
    for i, j in ranges:
        for p in range(i, j):
            if ref[p] == other[p]:
                continue
            key = loc(p, sectors, ref)
            seen.add(key)
    for key in sorted(seen):
        res.append(key)
    return res


def loc(p, sectors, ref):
    if p < xdb.HEADER_SIZE:
        for name, off, size, kind in HEADER_FIELDS:
            if off <= p < off + size:
                return ('header.' + name, '' if kind != 's' else slack_note(ref, off, size, p))
        return ('header.?', '@%d' % p)
    dyn = xdb.dynamic_start(sectors)
    if p < dyn:
        idx, off = divmod(p - xdb.HEADER_SIZE, xdb.SECTOR_SIZE)
        for name, o, size, kind in SECTOR_FIELDS:
            if o <= off < o + size:
                return ('sector[%d].%s' % (idx, name), '' if kind != 's' else slack_note(ref, xdb.HEADER_SIZE + idx * 352 + o, size, p))
        return ('sector[%d].?' % idx, '@%d' % off)
    return ('dynamic@%d' % ((p - dyn) // 1), '')


def slack_note(ref, start, size, p):
    n = min(ref[start], size - 1)
    return 'string slack (beyond length %d)' % n if p - start > n else 'string content'


def group_field_diffs(diffs):
    """collapse sector[i].Field -> sector[*].Field with counts"""
    c = Counter()
    ex = {}
    for k, note in diffs:
        g = k
        if k.startswith('sector['):
            g = 'sector[*].' + k.split('.', 1)[1]
        elif k.startswith('dynamic@'):
            g = 'dynamic area'
        c[(g, note)] += 1
        ex.setdefault((g, note), k)
    return c, ex


EXPECTED_NAME = {'term.recv.raw': 'term.recv.raw', 'p2s.raw': 'p2s.raw', 'oracle-data/data/test.xdb': 'test.xdb',
                 'oracle-data/logs/*.log': 'proxy.log', 'script-list.txt': 'script-list.txt', 'var-dump.txt': 'var-dump.txt'}


def load_expected(d):
    out = {f.name: f.read_bytes() for f in Path(d).iterdir() if f.is_file()}
    if (Path(d) / 'files').is_dir():         # scenario sessions: files the scripts wrote (expected/files/<path>)
        for f in sorted((Path(d) / 'files').rglob('*')):
            if f.is_file():
                out[f.relative_to(d).as_posix()] = f.read_bytes()
    return out


def file_streams(runs, expected):
    """files/<path> streams: every file any run (or the expected dir) has under files/ (scenario sessions only)."""
    names = set(k for k in (expected or {}) if k.startswith('files/'))
    for r in runs:
        if (r / 'files').is_dir():
            names |= {f.relative_to(r).as_posix() for f in (r / 'files').rglob('*') if f.is_file()}
    for n in names:
        EXPECTED_NAME.setdefault(n, n)
    return sorted(names)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('runs')
    ap.add_argument('--streams', nargs='*', default=None)
    ap.add_argument('--max-diffs', type=int, default=10)
    ap.add_argument('--mask', action='store_true', help='apply normalize.py masks (option B) before comparing')
    ap.add_argument('--json')
    ap.add_argument('--expected', help='directory with the expected files: every run must equal them byte for byte')
    a = ap.parse_args()
    runs = sorted(p for p in Path(a.runs).glob('run-*') if p.is_dir())
    report = {'runs': len(runs), 'streams': {}}
    print('%d runs in %s' % (len(runs), a.runs))
    failures = []
    if not runs:
        print('FAIL: no runs found')
        sys.exit(2)
    for r in runs:                       # the replay itself must have gone well in every run
        for fn, what in (('fake-result.json', 'fake server'), ('drive-result.json', 'terminal driver')):
            f = r / fn
            if not f.exists():
                failures.append('%s: no %s' % (r.name, fn))
            else:
                st = json.loads(f.read_text()).get('status')
                if st != 'ok':
                    failures.append('%s: %s status %r (see %s)' % (r.name, what, st, f))
    expected = load_expected(a.expected) if a.expected else None
    for s in (a.streams or ((list(EXPECTED_NAME) if a.expected else STREAMS) + file_streams(runs, expected))):
        data = {}
        for r in runs:
            f = r / s
            if '*' in s:
                hits = sorted(r.glob(s))
                f = hits[0] if hits else f
            if f.exists():
                data[r.name] = normalize.norm_for(s)(f.read_bytes()) if a.mask else f.read_bytes()
        exp_name = EXPECTED_NAME.get(s)
        if expected is not None and (exp_name in expected) != bool(data):
            failures.append('%s: %s' % (s, 'expected file exists but no run produced it' if exp_name in expected
                                        else 'runs produced it but there is no expected file'))
        if not data:
            continue
        if len(data) != len(runs):
            failures.append('%s: only %d of %d runs have it' % (s, len(data), len(runs)))
        groups = defaultdict(list)
        for name, b in data.items():
            groups[sha(b)].append(name)
        modal = max(groups.items(), key=lambda kv: len(kv[1]))
        ref = data[modal[1][0]]
        if len(groups) > 1:
            failures.append('%s: runs differ from each other (%d distinct versions)' % (s, len(groups)))
        if expected is not None and exp_name in expected:
            exp = expected[exp_name]
            if a.mask:
                exp = normalize.norm_for(s)(exp)
            ref = exp
            modal = (sha(exp), [n for n, b in data.items() if b == exp])
            bad = [n for n, b in data.items() if b != exp]
            if bad:
                failures.append('%s: %d of %d runs differ from the expected file (%s)' % (s, len(bad), len(data), ', '.join(bad[:3])))
        print('\n== %s%s: %d/%d runs byte-identical to %s (sha %s, %d bytes); %d distinct versions among the runs' % (
            s, ' (masked)' if a.mask else '', len(modal[1]), len(data),
            'the expected file' if (expected is not None and exp_name in expected) else 'the most common version',
            modal[0], len(ref), len(groups)))
        entry = {'identical': len(modal[1]), 'total': len(data), 'distinct': len(groups), 'size': len(ref), 'diffs': []}
        sigs = Counter()
        sample = {}
        for h, names in groups.items():
            if h == modal[0]:
                continue
            other = data[names[0]]
            ranges, (la, lb) = diff_ranges(ref, other)
            if la != lb:
                print('  version %s (%d runs, e.g. %s): length %d vs %d' % (h, len(names), names[0], la, lb))
            if s.endswith('.xdb'):
                fd = xdb_fields(ref, other)
                c, ex = group_field_diffs(fd)
                print('  version %s (%d runs, e.g. %s): %d differing fields' % (h, len(names), names[0], sum(c.values())))
                for (g, note), cnt in sorted(c.items()):
                    print('     %-34s x%-4d %s  (e.g. %s)' % (g, cnt, note, ex[(g, note)]))
                    entry['diffs'].append({'field': g, 'count': cnt, 'note': note})
            else:
                print('  version %s (%d runs, e.g. %s): %d differing ranges' % (h, len(names), names[0], len(ranges)))
                for i, j in ranges[:a.max_diffs]:
                    print('     @%-6d len %-3d ref %s' % (i, j - i, show(ref, i, j)))
                    print('                       got %s' % show(other, i, j))
                    entry['diffs'].append({'offset': i, 'len': j - i, 'ref': ref[i:j].decode('latin-1'),
                                           'got': other[i:j].decode('latin-1')})
        report['streams'][s] = entry
    if a.json:
        Path(a.json).write_text(json.dumps(report, indent=1))
    if failures:
        print('\nFAIL (%d problem%s):' % (len(failures), '' if len(failures) == 1 else 's'))
        for f in failures:
            print('  -', f)
        sys.exit(1)
    print('\nOK: %d runs, all streams byte-identical%s' % (len(runs), ' to the expected files' if expected is not None else ''))


if __name__ == '__main__':
    main()
