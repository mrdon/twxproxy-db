#!/usr/bin/env python3
"""fake_server.py with delayed server replies (ordering experiments; never used by the goldens).

NOT the golden mechanism: the per-session `reply_hold` of the goldens is implemented in fake_server.py itself
(--hold-event/--hold-ms, arm key "hold"); this wrapper is the study tool that sleeps in send() and is only
reached through port_lab's experimental --fake-delay-ms or order_study.py.

Same command line as fake_server.py plus:
  --delay-ms D        sleep D ms before every server send()
  --delay-seq N ...   only delay the send()s that carry recorded event seq N (default: all)
The arm file may also hold "delay_ms" and "delay_seqs" (they override the command line), so a
lab project can change the delay per connection without restarting the fake server.

The causal rule is unchanged: a chunk is still sent only after its gate opened; the delay only
widens the time between "the proxy's bytes arrived" and "the reply leaves".
"""
from __future__ import annotations

import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fake_server  # noqa: E402


def take(argv, name, many=False):
    vals, out, i = [], [], 0
    while i < len(argv):
        if argv[i] == name:
            i += 1
            while i < len(argv) and not argv[i].startswith('--'):
                vals.append(argv[i])
                i += 1
                if not many:
                    break
            continue
        out.append(argv[i])
        i += 1
    return vals, out


class DelayConn:
    def __init__(self, conn, delay, payloads):
        self._c, self._delay, self._payloads = conn, delay, payloads
        self.log = []

    def __getattr__(self, n):
        return getattr(self._c, n)

    def fileno(self):
        return self._c.fileno()

    def sendall(self, data):
        if self._delay > 0 and (self._payloads is None or bytes(data) in self._payloads):
            time.sleep(self._delay)
        self.log.append((time.monotonic(), len(data)))
        return self._c.sendall(data)


def main():
    argv = sys.argv[1:]
    d, argv = take(argv, '--delay-ms')
    seqs, argv = take(argv, '--delay-seq', many=True)
    arm_path = None
    if '--arm' in argv:
        arm_path = argv[argv.index('--arm') + 1]
    base = {'delay_ms': float(d[0]) if d else 0.0, 'delay_seqs': [int(s) for s in seqs]}
    orig = fake_server.serve_one

    def serve_one(conn, rec, out, policy, gap, stall, linger, hold=None):
        cfg = dict(base)
        if arm_path and os.path.exists(arm_path):
            a = json.load(open(arm_path))
            cfg.update({k: a[k] for k in ('delay_ms', 'delay_seqs') if k in a})
        payloads = None
        if cfg['delay_seqs']:
            want = set(cfg['delay_seqs'])
            payloads = {bytes(u.data) for u in fake_server.build_units(rec, policy) if want & set(u.seqs)}
        fake_server.log('delay %.1f ms on %s' % (cfg['delay_ms'], 'seqs %s' % sorted(cfg['delay_seqs'])
                                                if cfg['delay_seqs'] else 'every send'))
        wrapped = DelayConn(conn, cfg['delay_ms'] / 1000.0, payloads)
        return orig(wrapped, rec, out, policy, gap, stall, linger, hold=hold)

    fake_server.serve_one = serve_one
    sys.argv = [sys.argv[0]] + argv
    fake_server.main()


if __name__ == '__main__':
    main()
