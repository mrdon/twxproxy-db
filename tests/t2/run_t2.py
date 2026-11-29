#!/usr/bin/env python3
"""T2 (DB read) runner, stdlib only. Run from the repo root (build.mk test does).

1. Dump comparison: every input .xdb is dumped by the port (apps/twxdump, real Database unit)
   and by tests/t2/xdbdump.py (independent reader); the canonical JSON must be identical.
   Inputs: out/t2/oracle/*.xdb (made by the original: tests/t2/make_oracle_xdb.sh),
   test-results/phase0/oracle/xdb/data/*.xdb (an oracle session DB, if present),
   out/t2/port/*.xdb (written by the port's Database unit in the FPCUnit tests), and the
   port-created fresh database of step 2.
2. Fresh-database comparison: for each out/t2/oracle/fresh-<N>.xdb the port creates
   out/t2/port/fresh-<N>.xdb with `twxdump create` and the same Setup form values
   (fresh-<N>.json); the files must be byte-identical except in ALLOWED ranges (none are known:
   docs say the creation path writes no timestamp and the header is zeroed by GetBlankHeader).
   Every differing byte range is printed.
Oracle inputs are optional: their absence is reported and that part is skipped.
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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--twxdump', required=True)
    ap.add_argument('--out', default='out/t2')
    a = ap.parse_args()
    os.makedirs(os.path.join(a.out, 'port'), exist_ok=True)
    os.makedirs(os.path.join(a.out, 'dumps'), exist_ok=True)
    fails = 0

    oracle_fresh = sorted(glob.glob(os.path.join(a.out, 'oracle', 'fresh-*.xdb')))
    if not oracle_fresh:
        print('T2: no oracle databases in %s/oracle (run tests/t2/make_oracle_xdb.sh): '
              'fresh-database comparison SKIPPED' % a.out)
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
            fails += 1

    inputs = sorted(glob.glob(os.path.join(a.out, 'oracle', '*.xdb')))
    session = sorted(glob.glob('test-results/phase0/oracle/xdb/data/*.xdb'))
    if not session:
        print('T2: no oracle session database under test-results/phase0/oracle/xdb/data (optional)')
    inputs += session + sorted(glob.glob(os.path.join(a.out, 'port', '*.xdb')))
    for path in inputs:
        r = subprocess.run([a.twxdump, 'dump', path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        port_json = r.stdout.decode('latin-1')
        if os.name == 'nt' and port_json.endswith('\r\n'):
            # twxdump ends the document with WriteLn, which is CRLF on Windows; the canonical form's
            # terminator is a single LF (the JSON body itself never contains a raw CR: ensure_ascii)
            port_json = port_json[:-2] + '\n'
        py_json = xdbdump.canonical(xdbdump.dump(xdbdump.xdb.load(path)))
        tag = path.replace('/', '_').replace('\\', '_').replace(':', '_')
        with open(os.path.join(a.out, 'dumps', tag + '.port.json'), 'w', encoding='latin-1') as f:
            f.write(port_json)
        with open(os.path.join(a.out, 'dumps', tag + '.py.json'), 'w', encoding='latin-1') as f:
            f.write(py_json)
        ok = r.returncode == 0 and port_json == py_json
        print('T2 dump %-60s %s (%d bytes JSON)' % (path, 'identical' if ok else 'DIFFERENT', len(py_json)))
        if not ok:
            fails += 1
            if r.returncode != 0:
                print('   twxdump exit code %d' % r.returncode)
            else:
                i = next((k for k in range(min(len(port_json), len(py_json))) if port_json[k] != py_json[k]),
                         min(len(port_json), len(py_json)))
                print('   first difference at char %d:\n   port: %r\n   py:   %r'
                      % (i, port_json[max(0, i - 60):i + 60], py_json[max(0, i - 60):i + 60]))
    if not inputs:
        print('T2: no input databases at all')
        fails += 1
    print('T2: %s' % ('PASS' if fails == 0 else '%d FAILURE(S)' % fails))
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
