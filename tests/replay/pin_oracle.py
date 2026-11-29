#!/usr/bin/env python3
"""Replay committed sessions through the ORACLE with another clock pin, into a fixtures-shaped
directory under out/ that port_lab.py can compare against (never touches fixtures/).

  pin_oracle.py --clock '2026-03-14 15:09:26' --out out/twxf-pin [SESSION...]
  port_lab.py run --fixtures out/twxf-pin/fixtures --clock '2026-03-14 15:09:26' ...

Inputs (recordings, inject, scripts.txt) are copied from fixtures/golden/replay/<session>; the
expected/ files are what the oracle produced in this run (same names as the goldens). The oracle
runs in a private compose project (default `twxf-pin`). The runner keeps 10.77.0.10 (the port run
uses that address), so the lab refuses to start while another project holds 10.77.0.0/24.
"""
from __future__ import annotations

import argparse
import glob
import json
import os
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
FX = REPO / 'fixtures' / 'golden' / 'replay'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--clock', required=True)
    ap.add_argument('--out', default=str(REPO / 'out' / 'twxf-pin'))
    ap.add_argument('--project', default='twxf-pin')
    ap.add_argument('sessions', nargs='*')
    a = ap.parse_args()
    out = Path(a.out).resolve()
    os.environ['REPLAY_PROJECT'] = a.project
    os.environ['REPLAY_OUT'] = str(out)
    sys.path.insert(0, str(HERE))
    import lab
    import sessions as S
    names = a.sessions or sorted(p.name for p in FX.iterdir() if p.is_dir())
    lab.down()
    try:
        lab.up('replay', env={'REPLAY_FAKETIME': a.clock})
        for name in names:
            src = FX / name
            dst = out / 'fixtures' / name
            if dst.exists():
                shutil.rmtree(dst)
            (dst / 'expected').mkdir(parents=True)
            for f in ('server.srv.jsonl', 'terminal.term.jsonl', 'inject.json', 'scripts.txt'):
                if (src / f).exists():
                    shutil.copy(src / f, dst / f)
            scripts = S.read_scripts(src)
            inject = json.loads((src / 'inject.json').read_text()) if (src / 'inject.json').exists() else None
            run = out / 'runs' / name
            r = lab.replay_once(src / 'server.srv.jsonl', src / 'terminal.term.jsonl', run, policy=S.POLICY,
                                inject=inject, scripts=scripts)
            print('%-24s fake=%s drive=%s' % (name, r['fake'].get('status'), r['drive'].get('status')), flush=True)
            for key, where in S.EXPECTED.items():
                if not (src / 'expected' / key).exists():
                    continue    # compare the same files the goldens hold
                m = glob.glob(str(run / where))
                if m:
                    shutil.copy(m[0], dst / 'expected' / key)
        (out / 'fixtures' / 'replay.json').write_text(json.dumps({'clock': a.clock, 'policy': S.POLICY}))
    finally:
        lab.down()
    return 0


if __name__ == '__main__':
    sys.exit(main())
