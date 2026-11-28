#!/usr/bin/env python3
"""Terminal driver: replays a recorded terminal side causally against a proxy and records
everything the proxy sends to the terminal.

  drive.py --host oracle --port 2300 --keys NAME.term.jsonl --out DIR [--inject inject.json]

Outputs in DIR:
  term.recv.raw    every wire byte the proxy sent to the terminal (incl. telnet commands)
  term.sent.raw    every wire byte the terminal sent (keys + automatic telnet replies)
  term.transcript.txt  readable version (ANSI stripped, CP437)
  <capture>.txt    injected-step captures (e.g. the variable dump)
  drive-result.json  {"status": "ok"|"stalled"|..., ...}
The sync rule is in termrec.py. The proxy under test is just --host/--port.

inject.json: {"<key index>" | "end": [ {"send": "$", "expect": "Main> ", "timeout": 10, "capture": "x"}, ... ]}
(steps run after the output preceding key <index> has arrived, before that key is sent)
"""
import argparse
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import termrec  # noqa: E402
import recfmt  # noqa: E402
from tnclient import ExpectTimeout, TelnetClient, to_text  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--host', default=os.environ.get('ORACLE_HOST', 'oracle'))
    ap.add_argument('--port', type=int, default=int(os.environ.get('ORACLE_PORT', '2300')))
    ap.add_argument('--keys', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--inject')
    ap.add_argument('--key-timeout', type=float, default=60.0)
    ap.add_argument('--verbose', action='store_true')
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    meta, keys = recfmt.load_terminal(a.keys)
    inject = json.load(open(a.inject)) if a.inject else None
    res = {'status': 'ok', 'keys': len(keys)}
    c = TelnetClient(a.host, a.port)
    t0 = time.time()
    try:
        termrec.replay_keys(c, keys, inject, a.out, a.key_timeout, log=(print if a.verbose else None))
        termrec.wait_quiet(c, 0.7)
    except (termrec.ReplayStall, ExpectTimeout) as e:
        res['status'] = 'stalled'
        res['error'] = str(e)[-1500:]
        print('DRIVE FAILED:', e, flush=True)
    finally:
        res['seconds'] = round(time.time() - t0, 1)
        with open(os.path.join(a.out, 'term.recv.raw'), 'wb') as f:
            f.write(bytes(c.raw_received))
        with open(os.path.join(a.out, 'term.sent.raw'), 'wb') as f:
            f.write(bytes(c.raw_sent))
        with open(os.path.join(a.out, 'term.transcript.txt'), 'w', encoding='utf-8') as f:
            f.write(to_text(bytes(c.received)))
        res['recv_bytes'] = len(c.raw_received)
        res['sent_bytes'] = len(c.raw_sent)
        c.close()
    with open(os.path.join(a.out, 'drive-result.json'), 'w') as f:
        json.dump(res, f, indent=1)
    sys.exit(0 if res['status'] == 'ok' else 1)


if __name__ == '__main__':
    main()
