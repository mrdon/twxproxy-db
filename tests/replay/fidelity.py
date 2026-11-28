#!/usr/bin/env python3
"""How faithful is a replay to the LIVE session it was recorded from?

  fidelity.py rec/sess-new.rec-run.term.raw runs/A1-pinned-new/run-00/term.recv.raw

Compares the terminal byte stream captured during the live recording with a replay's, after the
option-B masks (clock text only). Prints PASS/FAIL and the first differing offsets.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import normalize  # noqa: E402

live = normalize.norm_term(open(sys.argv[1], 'rb').read())
rep = normalize.norm_term(open(sys.argv[2], 'rb').read())
n = min(len(live), len(rep))
bad = [i for i in range(n) if live[i] != rep[i]]
print('live %d bytes, replay %d bytes (after masks); first differing offsets: %s' % (len(live), len(rep), bad[:10]))
if live == rep:
    print('PASS: identical')
else:
    print('FAIL')
    if bad:
        i = bad[0]
        print('live  :', live[max(0, i - 30):i + 30])
        print('replay:', rep[max(0, i - 30):i + 30])
    sys.exit(1)
