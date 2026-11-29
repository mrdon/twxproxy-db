#!/usr/bin/env python3
"""One scenario script case through ONE proxy (oracle or port); runs inside the runner container.

  script_session.py --side oracle|port --case SCENARIO/NAME --out DIR

Exit status 0 even when steps failed (failures are data; the comparison decides). Artifacts in DIR: steps.json,
readable.txt, terminal.{recv,sent}.raw, terminal.transcript.txt (livelib.Session.save) and case.json.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import livelib as L  # noqa: E402
import script_cases as SC  # noqa: E402
from scriptlib import Ctx  # noqa: E402

SIDES = {'oracle': ('ORACLE_HOST', 'twx-original', 'ORACLE_PORT'), 'port': ('PORT_HOST', 'twx-port', 'PORT_PORT')}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--side', required=True, choices=sorted(SIDES))
    ap.add_argument('--case', required=True)
    ap.add_argument('--out', required=True)
    a = ap.parse_args()
    case = SC.CASES[a.case]
    hostvar, hostdef, portvar = SIDES[a.side]
    host, port = os.environ.get(hostvar, hostdef), int(os.environ.get(portvar, '2300'))
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    s = L.Session(host, port, out)
    s.connect()
    s.run('telnet_negotiation', lambda: s.note(negotiation=s.c.settle_negotiation()))
    scen = {'player': SC.PLAYERS[case.scenario], 'scenario': case.scenario, 'use_login': case.use_login}
    x = Ctx(s, scen)
    s.note(side=a.side, case=a.case, mode=case.mode, t0_epoch=s.t0)
    try:
        case.fn(x)
    except Exception as e:      # a harness bug must not lose the transcript
        import traceback
        s.steps.append({'id': len(s.steps), 'name': 'HARNESS_ERROR', 'error': repr(e) + '\n' + traceback.format_exc()[-1500:],
                        't': round(time.time() - s.t0, 1), 'raw': b'', 'sent': b'', 'text': ''})
    finally:
        s.note(duration_s=round(time.time() - s.t0, 1), end_epoch=time.time())
        time.sleep(1)
        s.save()
        if s.c:
            s.c.close()
    bad = [x_ for x_ in s.steps if x_.get('error')]
    print('%s %s: %d steps, %d with errors, %.0fs' % (a.side, a.case, len(s.steps), len(bad), time.time() - s.t0))
    for x_ in bad[:20]:
        print('  step %s: %s' % (x_['name'], x_['error'].splitlines()[0][:200]))


if __name__ == '__main__':
    main()
