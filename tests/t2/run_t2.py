#!/usr/bin/env python3
"""T2 (DB read) runner, stdlib only. Run from the repo root (build.mk test does).

1. REQUIRED dump comparison of the committed, oracle-written databases: every
   fixtures/golden/replay/<session>/expected/test.xdb listed in fixtures/golden/replay/MANIFEST.tsv
   (populated databases written by the ORIGINAL TWX under Wine). They are in git, so none can be
   skipped: a missing one is a failure, as is a manifest that lists fewer than MIN_REPLAY_DBS (the
   seven committed when this check was written; the number can only grow). Each is dumped by the port
   (apps/twxdump, real Database unit) and by tests/t2/xdbdump.py (independent reader); the canonical
   JSON must be identical. The files are read as found: another agent may regenerate one, T2 follows.
2. OPTIONAL dump comparison (same method) of files that exist only locally or after the unit tests:
   out/t2/oracle/*.xdb (tests/t2/make_oracle_xdb.sh), test-results/phase0/oracle/xdb/data/*.xdb (an
   oracle session DB), out/t2/port/*.xdb (port-rich.xdb is written by the FPCUnit tests, which run
   first in `make test`; the port's fresh database of step 3).
3. OPTIONAL fresh-database comparison: for each out/t2/oracle/fresh-<N>.xdb the port creates
   out/t2/port/fresh-<N>.xdb with `twxdump create` and the same Setup form values (fresh-<N>.json); the
   files must be byte-identical except in ALLOWED ranges (none are known: docs say the creation path
   writes no timestamp and the header is zeroed by GetBlankHeader). Every differing byte range is printed.

Every skipped optional part prints one `SKIPPED: T2 ...` line and is named in the summary line, e.g.
    T2: PASS (9 dumps compared; fresh-db-vs-oracle SKIPPED: no oracle file)
--strict (or T2_STRICT=1) turns every skip into a failure. Use it where all optional inputs exist (a
developer machine after make_oracle_xdb.sh and `make test`); CI has no Wine oracle image and runs
non-strict, but the committed databases of part 1 are required in both modes.
"""
import argparse
import glob
import json
import os
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import xdbdump  # noqa: E402

ALLOWED = []  # (start, end, reason) byte ranges allowed to differ in a fresh database


def ranges(a, b):
    out, i, n = [], 0, max(len(a), len(b))
    while i < n:
        if i < len(a) and i < len(b) and a[i] == b[i]:
            i += 1
            continue
        j = i
        while j < n and not (j < len(a) and j < len(b) and a[j] == b[j]):
            j += 1
        out.append((i, j))
        i = j
    return out


def where(off, sectors):
    if off < 720:
        return 'header +%d' % off
    s = (off - 720) // 352
    if s <= sectors:
        return 'sector %d +%d' % (s, (off - 720) % 352)
    return 'dynamic area'


MIN_REPLAY_DBS = 7


def replay_dbs():
    """(session, path) for every expected/test.xdb row of the committed replay manifest; (None, msg) when unreadable"""
    man = os.path.join('fixtures', 'golden', 'replay', 'MANIFEST.tsv')
    try:
        with open(man, encoding='utf-8') as f:
            rows = [ln.rstrip('\n').split('\t') for ln in f if ln.strip()]
    except OSError as e:
        return None, 'cannot read %s: %s' % (man, e)
    hdr, rows = rows[0], rows[1:]
    si, fi = hdr.index('session'), hdr.index('file')
    return [(r[si], os.path.join('fixtures', 'golden', 'replay', r[si], *r[fi].split('/')))
            for r in rows if r[fi].endswith('expected/test.xdb')], None


def compare_dump(a, path, fails, tag_prefix=''):
    """dump `path` with the port and with the independent reader; True when equal"""
    r = subprocess.run([a.twxdump, 'dump', path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    port_json = r.stdout.decode('latin-1')
    if os.name == 'nt' and port_json.endswith('\r\n'):
        # twxdump ends the document with WriteLn, which is CRLF on Windows; the canonical form's
        # terminator is a single LF (the JSON body itself never contains a raw CR: ensure_ascii)
        port_json = port_json[:-2] + '\n'
    try:
        py_json = xdbdump.canonical(xdbdump.dump(xdbdump.xdb.load(path)))
    except Exception as e:      # a truncated or corrupt file: report it as a failure, not a traceback
        print('T2 dump %-72s READER FAILED: %s: %s' % (path, type(e).__name__, e))
        fails.append('independent reader failed on %s' % path)
        return False
    tag = path.replace('/', '_').replace('\\', '_').replace(':', '_')
    with open(os.path.join(a.out, 'dumps', tag + '.port.json'), 'w', encoding='latin-1') as f:
        f.write(port_json)
    with open(os.path.join(a.out, 'dumps', tag + '.py.json'), 'w', encoding='latin-1') as f:
        f.write(py_json)
    ok = r.returncode == 0 and port_json == py_json
    print('T2 dump %-72s %s (%d bytes JSON)' % (path, 'identical' if ok else 'DIFFERENT', len(py_json)))
    if not ok:
        if r.returncode != 0:
            print('   twxdump exit code %d' % r.returncode)
        else:
            i = next((k for k in range(min(len(port_json), len(py_json))) if port_json[k] != py_json[k]),
                     min(len(port_json), len(py_json)))
            print('   first difference at char %d:\n   port: %r\n   py:   %r'
                  % (i, port_json[max(0, i - 60):i + 60], py_json[max(0, i - 60):i + 60]))
        fails.append('dump of %s differs' % path)
    return ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--twxdump', required=True)
    ap.add_argument('--out', default='out/t2')
    ap.add_argument('--strict', action='store_true', default=os.environ.get('T2_STRICT', '') not in ('', '0'),
                    help='any SKIPPED optional part is a failure (also T2_STRICT=1)')
    a = ap.parse_args()
    os.makedirs(os.path.join(a.out, 'port'), exist_ok=True)
    os.makedirs(os.path.join(a.out, 'dumps'), exist_ok=True)
    fails, skipped, compared = [], [], 0

    def skip(part, short, long):
        skipped.append('%s SKIPPED: %s' % (part, short))      # summary line
        print('SKIPPED: T2 %s: %s' % (part, long))             # the marked line `make test` repeats at the end

    # 1. required: the committed oracle-written replay databases
    dbs, err = replay_dbs()
    if dbs is None:
        fails.append(err)
        print('T2 FAIL: ' + err)
        dbs = []
    if len(dbs) < MIN_REPLAY_DBS:
        fails.append('replay manifest lists %d expected/test.xdb files, at least %d are committed' % (len(dbs), MIN_REPLAY_DBS))
        print('T2 FAIL: ' + fails[-1])
    for session, path in dbs:
        if not os.path.isfile(path):
            fails.append('committed database missing: ' + path)
            print('T2 FAIL: committed database missing: %s (session %s)' % (path, session))
            continue
        compared += 1
        compare_dump(a, path, fails)

    # 3. optional: fresh database made by the original vs the port's `twxdump create`
    oracle_fresh = sorted(glob.glob(os.path.join(a.out, 'oracle', 'fresh-*.xdb')))
    if not oracle_fresh:
        skip('fresh-db-vs-oracle', 'no oracle file',
             'no %s/oracle/fresh-*.xdb (run tests/t2/make_oracle_xdb.sh; needs the oracle image): the original\'s fresh '
             'database is not compared with `twxdump create`, nor dumped' % a.out)
    for orig in oracle_fresh:
        meta = json.load(open(orig[:-4] + '.json'))
        port = os.path.join(a.out, 'port', os.path.basename(orig))
        if os.path.exists(port):
            os.remove(port)
        args = [a.twxdump, 'create', port, str(meta['sectors'])] + \
               ['%s=%s' % kv for kv in meta['form'].items()]
        subprocess.run(args, check=True, stderr=subprocess.DEVNULL)
        ob, pb = xdbdump.xdb.load(orig), xdbdump.xdb.load(port)
        diff = ranges(ob, pb)
        bad = [d for d in diff if not any(s <= d[0] and d[1] <= e for s, e, _ in ALLOWED)]
        print('T2 fresh %s: %d bytes oracle, %d bytes port, %d differing range(s)'
              % (os.path.basename(orig), len(ob), len(pb), len(diff)))
        for s, e in diff:
            print('   [%d, %d) %s: oracle %s port %s' % (s, e, where(s, meta['sectors']),
                  ob[s:min(e, s + 16)].hex(), pb[s:min(e, s + 16)].hex()))
        if bad:
            fails.append('fresh database %s differs from the oracle' % os.path.basename(orig))

    # 2. optional dump comparisons
    oracle_dbs = sorted(glob.glob(os.path.join(a.out, 'oracle', '*.xdb')))
    session = sorted(glob.glob('test-results/phase0/oracle/xdb/data/*.xdb'))
    port_dbs = sorted(glob.glob(os.path.join(a.out, 'port', '*.xdb')))
    if not session:
        skip('oracle-session-db', 'none', 'no test-results/phase0/oracle/xdb/data/*.xdb (make test-oracle): '
             'the oracle session database is not dumped')
    if not [p for p in port_dbs if os.path.basename(p) == 'port-rich.xdb']:
        skip('port-rich', 'not written', 'no %s/port/port-rich.xdb (the FPCUnit tests write it: run them first): '
             'the port-written rich database is not dumped' % a.out)
    for path in oracle_dbs + session + port_dbs:
        compared += 1
        compare_dump(a, path, fails)

    if a.strict and skipped:
        fails.append('strict mode: %d optional part(s) skipped' % len(skipped))
    note = '; '.join(skipped) if skipped else 'nothing skipped'
    if fails:
        print('T2: %d FAILURE(S) (%d dumps compared; %s)' % (len(fails), compared, note))
        for f in fails:
            print('   - ' + f)
    else:
        print('T2: PASS (%d dumps compared; %s)%s' % (compared, note, ' [strict]' if a.strict else ''))
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
