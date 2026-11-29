#!/usr/bin/env python3
"""Ordering study: does the proxy print a server reply or "Script terminated" first, as a
function of how late the reply arrives? (script-dny_quicklogs ends with `send "*  "` + `halt`.)

  order_study.py oracle --delays 0 5 50 500 [--n 3] [--seq 125] [--clock ...] [--out DIR]
  order_study.py port   --delays 0 5 50 500 [--n 3] [--seq 125] [--target linux|win64] [--out DIR]
  order_study.py classify RUNDIR...

The oracle runs in a private compose project (`twxf-order`, subnet 10.79.0.0/24, runner
10.79.0.10: it never collides with `twx`/`twxreplay`), with delay_fake_server.py as the game
server. The port runs through port_lab.py (one throwaway container per replay). Inputs are read
from fixtures/golden/replay/script-dny_quicklogs (read only); outputs go under out/.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
SESSION = 'script-dny_quicklogs'
FX = REPO / 'fixtures' / 'golden' / 'replay' / SESSION


def classify(term: bytes) -> str:
    """'reply-first' | 'terminated-first' | '?' after the last <Computer deactivated>."""
    i = term.rfind(b'<Computer deactivated>')
    if i < 0:
        return '?'
    r = term.find(b'<Re-Display>', i)
    t = term.find(b'Script terminated', i)
    if r < 0 or t < 0:
        return '?'
    return 'reply-first' if r < t else 'terminated-first'


def oracle(a):
    os.environ.setdefault('REPLAY_PROJECT', 'twxf-order')
    os.environ.setdefault('REPLAY_SUBNET', '10.79.0.0/24')
    os.environ.setdefault('REPLAY_RUNNER_IP', '10.79.0.10')
    os.environ.setdefault('REPLAY_OUT', str(Path(a.out).resolve()))
    sys.path.insert(0, str(HERE))
    import lab
    scripts = [l.strip() for l in (FX / 'scripts.txt').read_text().splitlines() if l.strip()]
    inject = json.loads((FX / 'inject.json').read_text())
    rows = []
    lab.down()
    try:
        lab.up('replay', env={'REPLAY_FAKETIME': a.clock, 'GS_SCRIPT': 'delay_fake_server.py',
                              'GS_ARGS': '--listen 0.0.0.0:23 --arm ' + lab.cpath(lab.ARM)})
        for d in a.delays:
            for i in range(a.n):
                out = Path(a.out) / 'oracle' / ('d%g' % d) / ('run-%02d' % i)
                # lab.replay_once arms the fake server itself; add the delay keys to its arm file
                orig_arm = lab.arm

                def arm(**kw):
                    kw.update(delay_ms=d, delay_seqs=a.seq)
                    orig_arm(**kw)
                lab.arm = arm
                try:
                    r = lab.replay_once(FX / 'server.srv.jsonl', FX / 'terminal.term.jsonl', out, inject=inject,
                                        scripts=scripts)
                finally:
                    lab.arm = orig_arm
                term = (out / 'term.recv.raw').read_bytes() if (out / 'term.recv.raw').exists() else b''
                c = classify(term)
                rows.append((d, i, c, r['fake'].get('status'), r['drive'].get('status')))
                print('oracle delay %6g ms run %d: %-16s fake=%s drive=%s' % (d, i, c, rows[-1][3], rows[-1][4]),
                      flush=True)
    finally:
        lab.down()
    return rows


def port(a):
    rows = []
    for d in a.delays:
        for i in range(a.n):
            out = Path(a.out) / ('port-' + a.target) / ('d%g' % d) / ('run-%02d' % i)
            cmd = [sys.executable, str(HERE / 'port_lab.py'), 'run', '--target', a.target, '--out', str(out.parent / ('tmp-%02d' % i)),
                   '--clock', a.clock, '--fake-delay-ms', str(d), '--bin-root', a.bin_root]
            for s in a.seq:
                cmd += ['--fake-delay-seq', str(s)]
            cmd.append(SESSION)
            subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            src = out.parent / ('tmp-%02d' % i) / a.target / SESSION
            if out.exists():
                subprocess.run(['rm', '-rf', str(out)])
            out.parent.mkdir(parents=True, exist_ok=True)
            src.rename(out)
            subprocess.run(['rm', '-rf', str(out.parent / ('tmp-%02d' % i))])
            term = (out / 'term.recv.raw').read_bytes() if (out / 'term.recv.raw').exists() else b''
            res = json.loads((out / 'port-result.json').read_text()) if (out / 'port-result.json').exists() else {}
            c = classify(term)
            rows.append((d, i, c, res.get('fake', {}).get('status'), res.get('drive', {}).get('status')))
            print('port-%s delay %6g ms run %d: %-16s fake=%s drive=%s' % (a.target, d, i, c, rows[-1][3], rows[-1][4]),
                  flush=True)
    return rows


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    for name in ('oracle', 'port'):
        p = sub.add_parser(name)
        p.add_argument('--delays', type=float, nargs='+', default=[0, 5, 50, 500])
        p.add_argument('--n', type=int, default=3)
        p.add_argument('--seq', type=int, nargs='*', default=[125], help='recorded seqs whose send is delayed (empty: all)')
        p.add_argument('--clock', default='2026-03-14 12:00:00')
        p.add_argument('--out', default=str(REPO / 'out' / 'twxf-order'))
        p.add_argument('--target', default='linux')
        p.add_argument('--bin-root', default=str(REPO))
    c = sub.add_parser('classify')
    c.add_argument('runs', nargs='+')
    a = ap.parse_args()
    if a.cmd == 'classify':
        for r in a.runs:
            print(r, classify(Path(r, 'term.recv.raw').read_bytes()))
        return 0
    rows = oracle(a) if a.cmd == 'oracle' else port(a)
    tab = {}
    for d, _, c, *_ in rows:
        tab.setdefault(d, {}).setdefault(c, 0)
        tab[d][c] += 1
    print('\n| delay ms | ' + a.cmd + ' result |\n|---|---|')
    for d in sorted(tab):
        print('| %g | %s |' % (d, ', '.join('%s %d/%d' % (k, v, a.n) for k, v in sorted(tab[d].items()))))
    return 0


if __name__ == '__main__':
    sys.exit(main())
