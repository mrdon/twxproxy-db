#!/usr/bin/env python3
"""Record ONE scenario script case live through the original, in one container (scn_replay.py record starts it).

Runs inside a `twx/twx-original-pinned` container that is attached to a private docker network holding a TWGS
container (alias `twgs`, restored to the case's scenario):

    recorder (this, 10.77.0.10)  -->  TWXP.exe (Wine, :2300)  --gameserver:23-->  tap.py  -->  twgs:23 (real TWGS)

10.77.0.10 is an alias on `lo` and `gameserver` is that address in /etc/hosts (docker --add-host), exactly as in
oracle_inner.py, so the banner and the database header are those of every replay. The clock is pinned with
REPLAY_FAKETIME (the same pin the replays use, so whatever a script reads from the clock and sends upstream is what
the pinned replay sends again).

The case is the harness's own case function (tests/harness/script_cases.py, imported read only) run with a recording
client: every key it types is recorded with its sync anchor (termrec.RecClient rules; when output does not go quiet
before a key within --max-settle seconds the key is sent anyway and its label says `[busy]`). After the case: if the
game connection is still up, `$` `c` disconnects (so the conversation has an end the replay can reproduce).

Outputs in --out: server.srv.jsonl (tap, one per connection: tap-NNN.srv.jsonl when there were several),
terminal.term.jsonl, live/ (livelib Session.save: steps, transcripts), oracle-data/, files/ (files the run wrote
in the program dir, Scripts/ mapped to scripts/), record-result.json.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

REPO = Path('/repo')
HERE = REPO / 'tests' / 'replay'
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / 'tests' / 'harness'))
import oracle_inner as OI  # noqa: E402  (add_alias, chown_tree)
import recfmt  # noqa: E402
import termrec  # noqa: E402

ALIAS_IP = OI.ALIAS_IP
WINDIR = OI.WINDIR


class ScnRecClient(termrec.RecClient):
    """RecClient whose settle is bounded: a running script may never let the output go quiet."""

    def __init__(self, *a, max_settle: float = 4.0, **kw):
        super().__init__(*a, **kw)
        self.max_settle = max_settle
        self.busy = 0

    def settle(self) -> bool:
        end = time.time() + self.max_settle
        while time.time() < end:
            if not self._pump(self.idle):
                return True
        return False

    def send(self, data, label=None):
        if isinstance(data, str):
            data = data.encode('latin-1')
        quiet = self.settle()
        pos = len(self.raw_received)
        anchor = bytes(self.raw_received[max(0, pos - recfmt.ANCHOR_LEN):pos])
        cnt = len(recfmt.count_ends(self.raw_received, anchor, self._prev, pos))
        lab = label if label is not None else (self.next_label or data.decode('latin-1').strip() or 'ENTER')
        self.next_label = ''
        if not quiet:
            self.busy += 1
            lab += ' [busy]'
        self.keys.append(recfmt.Key(len(self.keys), data, lab, anchor, cnt, pos, time.time() - self._t0))
        self._prev = pos
        termrec.TelnetClient.send(self, data)


def connection_up(c) -> bool:
    c._update_plain()
    t = bytes(c.plain)
    # TWX's own messages carry the date: "Connection accepted. (3/14/2026 ...)" (a trigger listing may name the text)
    ms = list(re.finditer(rb'Connection (accepted|lost)\. \(\d+/\d+/\d+', t))
    return bool(ms) and ms[-1].group(1) == b'accepted'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--case', required=True)
    ap.add_argument('--out', default='/out')
    ap.add_argument('--stage')
    ap.add_argument('--script', action='append', default=[])
    ap.add_argument('--target', default='twgs:23')
    ap.add_argument('--idle', type=float, default=0.5)
    ap.add_argument('--max-settle', type=float, default=4.0)
    ap.add_argument('--ready-timeout', type=float, default=150.0)
    ap.add_argument('--chown')
    a = ap.parse_args()
    out = Path(a.out)
    res = {'status': 'ok', 'case': a.case}
    t0 = time.time()
    OI.add_alias(ALIAS_IP)
    log = open(out / 'inner.log', 'w')
    tap = subprocess.Popen([sys.executable, '-u', str(HERE / 'tap.py'), '--listen', '0.0.0.0:23', '--target', a.target,
                            '--out-dir', str(out)], stdout=log, stderr=subprocess.STDOUT)
    ent = subprocess.Popen(['twx-oracle-entrypoint'], stdout=open(out / 'entrypoint.log', 'w'), stderr=subprocess.STDOUT)
    ready = Path('/work/out/.ready')
    while not ready.exists():
        if ent.poll() is not None or time.time() - t0 > a.ready_timeout:
            res['status'] = 'oracle-not-ready'
            break
        time.sleep(0.25)
    res['ready_s'] = round(time.time() - t0, 1)
    if res['status'] == 'ok':
        OI.stage(a.stage, a.script)
        import livelib as L
        import script_cases as SC
        from scriptlib import Ctx
        case = SC.CASES[a.case]
        c = ScnRecClient(ALIAS_IP, OI.LISTEN_PORT, idle=a.idle, max_settle=a.max_settle)
        s = L.Session(ALIAS_IP, OI.LISTEN_PORT, out / 'live')
        s.c = c
        (out / 'live').mkdir(exist_ok=True)
        x = Ctx(s, {'player': SC.PLAYERS[case.scenario], 'scenario': case.scenario, 'use_login': case.use_login})
        meta = {'case': a.case, 'scenario': case.scenario, 'title': case.title, 'clock': os.environ.get('REPLAY_FAKETIME', '')}
        try:
            s.run('telnet_negotiation', lambda: s.note(negotiation=c.settle_negotiation()))
            case.fn(x)
        except Exception as e:      # noqa: BLE001 - a harness error must not lose the recording
            import traceback
            res['harness_error'] = repr(e) + '\n' + traceback.format_exc()[-1500:]
        # end the game connection the way a replay can reproduce: quit (the case did it) or `$` `c`
        try:
            if connection_up(c) and not c.closed:
                c.send('$', label='epilogue $')
                c.expect_plain(rb'Main> ', 10)
                c.send('c', label='epilogue disconnect')
                c.expect_plain(rb'Connection lost', 20)
                meta['epilogue'] = 'disconnected with $ c'
            else:
                meta['epilogue'] = 'game connection already closed by the case'
            c.settle()
        except Exception as e:      # noqa: BLE001
            meta['epilogue_error'] = repr(e)[:500]
            res['status'] = 'epilogue-failed'
        meta['keys'] = len(c.keys)
        meta['busy_keys'] = c.busy
        meta['duration_s'] = round(time.time() - t0, 1)
        c.save(str(out / 'terminal.term.jsonl'), meta)
        (out / 'rec.term.raw').write_bytes(bytes(c.raw_received))
        try:
            s.save()
        except Exception as e:      # noqa: BLE001
            res['save_error'] = repr(e)[:300]
        c.close()
        res.update(keys=len(c.keys), busy_keys=c.busy, epilogue=meta.get('epilogue'))
        res['step_errors'] = [st['name'] + ': ' + st['error'].splitlines()[0][:200] for st in s.steps if st.get('error')]
        # the tap saves a connection when both sides are closed
        for _ in range(60):
            if list(out.glob('tap-*.srv.jsonl')) and not connection_up(c):
                break
            time.sleep(0.5)
        time.sleep(1.0)
        res['files'] = OI.collect_files(out / 'files')
        subprocess.run(['twx-copy-data', str(out / 'oracle-data')], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    taps = sorted(out.glob('tap-*.srv.jsonl'))
    res['connections'] = len(taps)
    if len(taps) == 1:
        taps[0].rename(out / 'server.srv.jsonl')
    res['total_s'] = round(time.time() - t0, 1)
    (out / 'record-result.json').write_text(json.dumps(res, indent=1))
    if ent.poll() is None:
        ent.send_signal(signal.SIGTERM)
        try:
            ent.wait(timeout=8)
        except subprocess.TimeoutExpired:
            ent.kill()
    tap.terminate()
    if a.chown:
        OI.chown_tree(out, a.chown)
    return 0


if __name__ == '__main__':
    sys.exit(main())
