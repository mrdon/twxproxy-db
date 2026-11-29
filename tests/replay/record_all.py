#!/usr/bin/env python3
"""Host-side: record the sessions into out/replay/rec/ through the tap (docker + lab.py).

  record_all.py [new return clv quicklogs ports ansi menudata]
Each session starts from a freshly reset TWGS (except `return`, which follows `new`) and a
freshly restarted proxy (empty .xdb).
"""
import shutil
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lab  # noqa: E402

REC = lab.OUT / 'rec'


def record(scenario, name, reset_twgs=True):
    REC.mkdir(parents=True, exist_ok=True)
    for f in REC.glob(name + '.*'):
        shutil.rmtree(f, ignore_errors=True) if f.is_dir() else f.unlink()
    if reset_twgs:
        lab.compose('exec', '-T', 'twgs', '/opt/twgs/reset-twgs.sh', env=lab._ENV)
        time.sleep(3)
    lab.oracle_restart()
    lab.stage_scripts()
    srv = REC / (name + '.srv.jsonl')
    lab.arm(out='/work/out/replay/rec/%s.srv.jsonl' % name, meta={'scenario': scenario, 'name': name})
    r = lab.runner(['python3', '-u', 'tests/replay/record_session.py', scenario, name], check=False)
    # the tap writes its file when the proxy<->server connection is closed
    for _ in range(40):
        if srv.exists():
            break
        time.sleep(0.5)
    lab.copy_xdb(REC / (name + '.rec-run-oracle-data'))
    return r.returncode == 0 and srv.exists()


if __name__ == '__main__':
    todo = sys.argv[1:] or ['new', 'return', 'clv', 'quicklogs', 'ports', 'ansi', 'menudata']
    lab.up('record')
    ok = {}
    try:
        for sc in todo:
            ok[sc] = record(sc, 'sess-' + sc, reset_twgs=(sc != 'return'))
            print('RECORDED', sc, ok[sc], flush=True)
    finally:
        pass
    print(ok)
