#!/usr/bin/env python3
"""Recording tap: a TCP relay between the proxy and the real game server that records
the conversation in tests/replay/recfmt.py format (NAME.srv.jsonl).

    proxy --> tap (listen) --> real server (target)

Single-threaded select loop, so the recorded order is exactly the order in which the tap
read the bytes. One recording per accepted connection.

  tap.py --listen 0.0.0.0:23 --target twgs:23 --arm ARM.json [--out-dir DIR] [--once]

ARM.json (optional, re-read at every accept): {"out": "/path/NAME.srv.jsonl", "meta": {...}}.
Without it files are written to --out-dir as tap-NNN.srv.jsonl.
"""
from __future__ import annotations

import argparse
import json
import os
import select
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import recfmt  # noqa: E402


def hostport(s: str):
    h, _, p = s.rpartition(':')
    return h or '0.0.0.0', int(p)


def connect_retry(addr, secs=30):
    end = time.time() + secs
    while True:
        try:
            return socket.create_connection(addr, timeout=5)
        except OSError:
            if time.time() > end:
                raise
            time.sleep(0.5)


def relay(client: socket.socket, upstream: socket.socket) -> recfmt.Recording:
    rec = recfmt.Recording()
    t0 = time.monotonic()
    socks = {client: ('p2s', upstream), upstream: ('s2p', client)}
    open_ = {client, upstream}
    for s in socks:
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    while open_:
        r, _, _ = select.select(list(open_), [], [], 1.0)
        for s in r:
            direction, other = socks[s]
            try:
                data = s.recv(65536)
            except OSError:
                data = b''
            t = time.monotonic() - t0
            if data:
                rec.events.append(recfmt.Event(len(rec.events), direction, t, data))
                try:
                    other.sendall(data)
                except OSError:
                    pass
            else:
                rec.events.append(recfmt.Event(len(rec.events), direction, t, close=True))
                open_.discard(s)
                try:
                    other.shutdown(socket.SHUT_WR)
                except OSError:
                    pass
        # both ends gone or one end fully closed and drained: stop when no more input can come
    return rec.finish()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--listen', default='0.0.0.0:23')
    ap.add_argument('--target', required=True)
    ap.add_argument('--arm')
    ap.add_argument('--out-dir', default='.')
    ap.add_argument('--once', action='store_true')
    a = ap.parse_args()
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(hostport(a.listen))
    srv.listen(1)
    print('tap: listening on %s -> %s' % (a.listen, a.target), flush=True)
    n = 0
    while True:
        c, peer = srv.accept()
        meta = {'target': a.target, 'peer': peer[0]}
        out = os.path.join(a.out_dir, 'tap-%03d.srv.jsonl' % n)
        if a.arm and os.path.exists(a.arm):
            arm = json.load(open(a.arm))
            out = arm.get('out', out)
            meta.update(arm.get('meta', {}))
        print('tap: connection from %s, recording to %s' % (peer[0], out), flush=True)
        try:
            up = connect_retry(hostport(a.target))
        except OSError as e:
            print('tap: cannot reach target: %s' % e, flush=True)
            c.close()
            continue
        rec = relay(c, up)
        rec.meta = meta
        os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
        recfmt.save_server(out, rec)
        print('tap: saved %d events to %s' % (len(rec.events), out), flush=True)
        c.close()
        up.close()
        n += 1
        if a.once:
            return


if __name__ == '__main__':
    main()
