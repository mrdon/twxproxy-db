#!/usr/bin/env python3
"""Self-test of the scenario script comparison (script_compare.py): mutate the PORT side of recorded, passing case
artifacts and check that the comparison FAILS. No Docker needed; stdlib only.

  python3 tests/harness/script_selftest.py RESULTS_DIR [SCENARIO/NAME ...] [--keep DIR] [--only M1,M3,...]

RESULTS_DIR is a `make verify-scripts` results directory (VS_OUT, e.g. test-results/phase3/scripts), holding
<scenario>/<case>/{oracle,port}/ with steps.json, terminal.transcript.txt and upstream-*.srv.jsonl. Each case whose
unmodified copy passes is copied to a scratch directory once per mutation; the copy's port side is changed and the
comparison re-run. A mutation "applies" when it changes what the comparison reads inside the compared window (the cut
window of the keys, the post-login terminal text); every applicable mutation must make the case FAIL. Exit status 1
when one does not (or when no case could be tested).

Mutations (the first five are those of the Phase 3 verifier, test-results/phase3/verifier-1/tools/mutate.py):
  M1  every key the port sent upstream is sent twice
  M2  the port sends nothing in the last quarter of its upstream key events (whole session)
  M2w the same within the compared window only (last quarter of the key events before the cut)
  M3  every number the port sends before a CR is changed (a 7 appended)
  M4  terminal: lines that occur once in the port transcript removed
  M5  terminal: the port transcript doubled
  M6  one action by the port only: one new key chunk sent once in the middle of the window and one new line shown once
  M7  one extra "Main> " menu prompt line, with no server data around it, in the port's terminal text
  D1-D8 the port's database (data/test.xdb): densities zeroed, explored flags cleared, a warp dropped, port
      percentages changed, full product amounts changed (D1-D5: Phase 3 verifier run 2, verifier-2/tools/smut.py),
      a density stored for a sector its server never described, a regenerating product amount changed, a port name
      changed; a database mutation applies when it changed at least one sector
"""
from __future__ import annotations

import json
import re
import shutil
import struct
import sys
import tempfile
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import script_cases as SC  # noqa: E402
import script_compare as CMP  # noqa: E402

IAC = re.compile(rb'^\xff')


def up_files(p: Path):
    return sorted(p.glob('upstream-*.srv.jsonl'))


def load_events(f: Path):
    lines = f.read_text().splitlines()
    return lines[0], [json.loads(x) for x in lines[1:]]


def save_events(f: Path, head, evs):
    f.write_text('\n'.join([head] + [json.dumps(e) for e in evs]) + '\n')


def key_event(e):
    return e.get('dir') == 'p2s' and e.get('hex') and not e['hex'].startswith('ff')


def mut_upstream(p: Path, fn):
    for f in up_files(p):
        head, evs = load_events(f)
        out = []
        for e in evs:
            out.extend(fn(e))
        save_events(f, head, out)


def window_key_seqs(case, d: Path):
    """seq numbers of the port's key events that lie inside the compared window (before the cut), per tap file."""
    side = CMP.Side(d / 'port', 'port')
    conns = side.upstream()
    win, _ = CMP.upstream_p2s(conns, case.cut)
    n = len(win)
    out = set()
    acc = 0
    for f in up_files(d / 'port'):
        _, evs = load_events(f)
        for e in evs:
            if e.get('dir') == 'p2s' and e.get('hex'):
                acc += len(bytes.fromhex(e['hex']))
                if acc <= n and key_event(e):
                    out.add((f.name, e['seq']))
    return out


# ---- the mutations: fn(case, d) -> bool (whether the compared window changed) -----------------------------------
def m1(case, d):
    def dbl(e):
        return [e, dict(e)] if key_event(e) else [e]
    mut_upstream(d / 'port', dbl)
    return True


def m2(case, d, window=False):
    p = d / 'port'
    win = window_key_seqs(case, d)
    keys = [(f.name, e['seq']) for f in up_files(p) for e in load_events(f)[1] if e.get('dir') == 'p2s' and e.get('hex')]
    pool = [k for k in keys if k in win] if window else keys
    drop = set(pool[int(len(pool) * 0.75):])
    for f in up_files(p):
        head, evs = load_events(f)
        save_events(f, head, [e for e in evs if (f.name, e.get('seq')) not in drop])
    return bool(drop & win)


def m3(case, d):
    changed = [False]
    win = window_key_seqs(case, d)
    for f in up_files(d / 'port'):
        head, evs = load_events(f)
        for e in evs:
            if e.get('dir') == 'p2s' and e.get('hex'):
                b = bytes.fromhex(e['hex'])
                b2 = re.sub(rb'(\d+)\r', rb'\g<1>7\r', b)
                if b2 != b:
                    e['hex'], e['len'] = b2.hex(), len(b2)
                    changed[0] |= (f.name, e['seq']) in win
        save_events(f, head, evs)
    return changed[0]


def _post_login_start(d):
    s = CMP.Side(d / 'port', 'port')
    return len(s.transcript) - len(s.post_login_text())


def m4(case, d):
    t = d / 'port' / 'terminal.transcript.txt'
    txt = t.read_text()
    ls = txt.split('\n')
    c = Counter(ls)
    new = '\n'.join(x for x in ls if c[x] > 1)
    t.write_text(new)
    return new != txt


def m5(case, d):
    t = d / 'port' / 'terminal.transcript.txt'
    txt = t.read_text()
    t.write_text(txt + txt)
    return True


def _window_mid(case, d):
    """A position in the middle of the port's compared terminal window (after the login, before the cut)."""
    s = CMP.Side(d / 'port', 'port')
    start = len(s.transcript) - len(s.post_login_text())
    w = s.post_login_text()
    if case.cut:
        w = CMP.cut_text(w, case.cut) or w
    mid = start + len(w) // 2
    nl = s.transcript.find('\n', mid)
    return s.transcript, (nl + 1 if nl >= 0 else mid)


def m6(case, d):
    # the terminal: one line nobody prints, once
    txt, pos = _window_mid(case, d)
    (d / 'port' / 'terminal.transcript.txt').write_text(txt[:pos] + 'You have been hit by a Quasar blast for 17 damage!\n' + txt[pos:])
    # upstream: one key chunk sent once, in the middle of the window
    win = sorted(window_key_seqs(case, d), key=lambda k: k[1])
    if win:
        fname, seq = win[len(win) // 2]
        f = d / 'port' / fname
        head, evs = load_events(f)
        out = []
        for e in evs:
            out.append(e)
            if e.get('seq') == seq:
                out.append(dict(e, hex=b'zq\r'.hex(), len=3))
        save_events(f, head, out)
    return True


def m7(case, d):
    s = CMP.Side(d / 'port', 'port')
    txt = s.transcript
    start = len(txt) - len(s.post_login_text())
    w = s.post_login_text()
    if case.cut:
        w = CMP.cut_text(w, case.cut) or w
    i = txt.find('\nMain> ', start, start + len(w))
    if i < 0:
        return False
    (d / 'port' / 'terminal.transcript.txt').write_text(txt[:i + 1] + 'Main> \n' + txt[i + 1:])
    return True


# ---- database mutations (D1-D5 are those of Phase 3 verifier run 2, test-results/phase3/verifier-2/tools/smut.py) ------
def _xdb_mut(d, fn):
    """Apply fn(buf, sector dump, sector offset) -> bool to the sectors of the port's test.xdb; True when one changed."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 't2'))
    import xdb
    import xdbdump
    f = d / 'port' / 'proxy' / 'data' / 'test.xdb'
    if not f.exists():
        return False
    b = bytearray(f.read_bytes())
    dump = xdbdump.dump(bytes(b))
    n = 0
    for s in dump['sectors']:
        if fn(b, s, xdb.sector_offset(s['index']), n):
            n += 1
    f.write_bytes(bytes(b))
    return n > 0


def d1(case, d):       # densities zeroed
    def fn(b, s, o, n):
        if s['density'] in (-1, 0):
            return False
        struct.pack_into('<i', b, o + 324, 0)
        return True
    return _xdb_mut(d, fn)


def d2(case, d):       # explored flags cleared
    def fn(b, s, o, n):
        if not s['explored']:
            return False
        b[o + 329] = 0
        return True
    return _xdb_mut(d, fn)


def d3(case, d):       # the last warp of up to 5 sectors dropped
    def fn(b, s, o, n):
        if s['warps'] < 3 or n >= 5:
            return False
        w = list(struct.unpack_from('<6H', b, o))
        w[s['warps'] - 1] = 0
        struct.pack_into('<6H', b, o, *w)
        b[o + 328] = s['warps'] - 1
        return True
    return _xdb_mut(d, fn)


def d4(case, d):       # fuel ore percentage of up to 5 ports changed
    def fn(b, s, o, n):
        if not s['port']['name'] or n >= 5:
            return False
        b[o + 63] = (b[o + 63] + 1) % 101
        return True
    return _xdb_mut(d, fn)


def d5(case, d):       # amount of a full (100%) product of up to 5 ports changed
    def fn(b, s, o, n):
        pp = s['port']['product_percent']
        if not s['port']['name'] or 100 not in pp or n >= 5:
            return False
        i = pp.index(100)
        struct.pack_into('<H', b, o + 66 + 2 * i, (s['port']['product_amount'][i] + 1) % 65536)
        return True
    return _xdb_mut(d, fn)


def d6(case, d):       # a density reading in a sector the port's server never described
    import xdbmodel
    seen = set(xdbmodel.replay(d / 'port').db)
    target = next((k for k in range(777, 1001) if k not in seen), None)

    def fn(b, s, o, n):
        if s['index'] != target:
            return False
        struct.pack_into('<i', b, o + 324, 1234)
        return True
    return _xdb_mut(d, fn)


def d7(case, d):       # amount of a product below 100% (regenerating stock) changed on one port
    def fn(b, s, o, n):
        pp = s['port']['product_percent']
        if not s['port']['name'] or n >= 1 or min(pp) >= 100 or not s['port']['update'].strip('0'):
            return False
        i = pp.index(min(pp))
        struct.pack_into('<H', b, o + 66 + 2 * i, (s['port']['product_amount'][i] + 17) % 65536)
        return True
    return _xdb_mut(d, fn)


def d8(case, d):       # the name of one port changed (same length)
    def fn(b, s, o, n):
        if not s['port']['name'] or n >= 1:
            return False
        b[o + 17] = ord('X') if b[o + 17] != ord('X') else ord('Y')
        return True
    return _xdb_mut(d, fn)


MUTATIONS = [('M1', 'port sends every key upstream twice', m1),
             ('M2', 'port sends nothing in the last quarter of its keys (session)', m2),
             ('M2w', 'port sends nothing in the last quarter of its keys (window)', lambda c, d: m2(c, d, True)),
             ('M3', 'port sends a different number at every numeric prompt', m3),
             ('M4', 'terminal: lines that occur once removed', m4),
             ('M5', 'terminal: port output doubled', m5),
             ('M6', 'one action (key chunk + line) by the port only, once', m6),
             ('M7', 'one extra Main> prompt with no cause', m7),
             ('D1', 'database: densities zeroed', d1),
             ('D2', 'database: explored flags cleared', d2),
             ('D3', 'database: a warp dropped (up to 5 sectors)', d3),
             ('D4', 'database: port percentages changed (up to 5 ports)', d4),
             ('D5', 'database: full product amounts changed (up to 5 ports)', d5),
             ('D6', 'database: density stored for a sector the server never described', d6),
             ('D7', 'database: a regenerating (below 100%) product amount changed', d7),
             ('D8', 'database: a port name changed', d8)]


def run(root: Path, want: list, only: set, keep: Path | None):
    scratch = Path(tempfile.mkdtemp(prefix='script-selftest-')) if keep is None else keep
    rows, bad, tested = [], [], 0
    for oracle in sorted(root.glob('*/*/oracle')):
        cd = oracle.parent
        key = '%s/%s' % (cd.parent.name, cd.name)
        if key not in SC.CASES or (want and key not in want and cd.name not in want):
            continue
        if not up_files(cd / 'port') or not (cd / 'port' / 'steps.json').exists():
            rows.append((key, '-', 'no full artifacts', ''))
            continue
        case = SC.CASES[key]
        base = CMP.compare_case(case, cd)
        if base['status'] != 'PASS':
            rows.append((key, 'base', 'baseline FAILS (%s): not usable' % ','.join(c['check'] for c in base['checks'] if c['status'] != 'PASS'), ''))
            continue
        tested += 1
        for mid, what, fn in MUTATIONS:
            if only and mid not in only:
                continue
            w = scratch / key.replace('/', '_') / mid
            if w.exists():
                shutil.rmtree(w)
            shutil.copytree(cd, w, ignore=shutil.ignore_patterns('summary.json'))
            applies = fn(case, w)
            s = CMP.compare_case(case, w)
            failed = [c['check'] for c in s['checks'] if c['status'] != 'PASS']
            verdict = ('caught' if failed else 'MISSED') if applies else ('n/a (window unchanged)' + (' but caught' if failed else ''))
            rows.append((key, mid, verdict, ','.join(failed)))
            if applies and not failed:
                bad.append((key, mid))
            if keep is None:
                shutil.rmtree(w, ignore_errors=True)
    if keep is None:
        shutil.rmtree(scratch, ignore_errors=True)
    print('| case | mutation | result | failing checks |')
    print('|---|---|---|---|')
    for r in rows:
        print('| %s | %s | %s | %s |' % r)
    print()
    print('%d cases tested, %d applicable mutations missed%s' % (tested, len(bad), (': ' + ', '.join('%s %s' % b for b in bad)) if bad else ''))
    return 1 if bad or not tested else 0


def main():
    args = sys.argv[1:]
    if not args or args[0].startswith('-'):
        print(__doc__)
        return 2
    keep = None
    only = set()
    if '--keep' in args:
        i = args.index('--keep')
        keep = Path(args[i + 1])
        del args[i:i + 2]
    if '--only' in args:
        i = args.index('--only')
        only = set(args[i + 1].split(','))
        del args[i:i + 2]
    return run(Path(args[0]), args[1:], only, keep)


if __name__ == '__main__':
    sys.exit(main())
