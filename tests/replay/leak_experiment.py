#!/usr/bin/env python3
"""Host-side experiment: does proxy state leak between terminal clients / replays on ONE proxy process?

  leak_experiment.py          (needs `lab.up('replay', ...)` already running; uses the pinned-clock image)
1. replay sess-new twice on the same proxy without restarting; diff the second run against a fresh one
2. open the proxy menu, drop the terminal without closing the menu, connect a second terminal
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lab  # noqa: E402

lab._ENV.update(lab._gs_env('replay'))
rec = lab.OUT / 'rec'
base = lab.OUT / 'runs' / 'leak'
r0 = lab.replay_once(rec / 'sess-new.srv.jsonl', rec / 'sess-new.term.jsonl', base / 'fresh', restart=True)
print('fresh :', r0['fake']['status'], r0['drive']['status'])
r1 = lab.replay_once(rec / 'sess-new.srv.jsonl', rec / 'sess-new.term.jsonl', base / 'second', restart=False)
print('second:', r1['fake']['status'], r1['drive']['status'], r1['drive'].get('error', '')[:300])

SNIP = r'''
import sys, time
sys.path.insert(0, "/work/tests/replay"); sys.path.insert(0, "/work/tests/harness")
import oracle
from tnclient import TelnetClient, to_text
a = TelnetClient("oracle", 2300); b1 = to_text(a.expect_plain(oracle.BANNER_END, 20))
a.send("$"); a.expect_plain(rb"Main> ", 10)
a.send("d"); a.expect_plain(rb"Data> ", 10)          # leave the menu open at the Data> level, then drop
a.sock.close(); time.sleep(1)
b = TelnetClient("oracle", 2300); b2 = to_text(b.expect_plain(oracle.BANNER_END, 20))
print("--- second client banner tail:"); print(b2[-200:])
b.send("d"); time.sleep(0.5)
print("--- after pressing d on a fresh client:", repr(to_text(b.read_idle(0.7))))
b.send("$"); time.sleep(0.5)
print("--- after pressing $:", repr(to_text(b.read_idle(0.7))))
'''
lab.oracle_restart()
out = lab.runner(['python3', '-c', SNIP], capture=True, check=False)
(base / 'menu-leak.txt').write_text(out)
print(out)
