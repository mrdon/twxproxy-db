#!/usr/bin/env python3
"""Fake game server: replays the server side of a recording, causally.

    terminal driver <-> proxy under test <-> THIS (replays NAME.srv.jsonl)

CAUSAL RULE. A recorded server chunk (s2p) is sent only after the proxy has sent every byte
that preceded that chunk in the recording (p2s_before). No timing is used for ordering. The
bytes the proxy sends are compared as a STREAM (not chunk by chunk) with the recorded
proxy->server stream, byte by byte as they arrive. On the first byte that differs, or when the
proxy sends more than the recording holds, or when it stops sending what the recording expects
(stall), the server fails loudly: it logs, writes the divergence (stream offset, expected vs
got, nearby recorded events) to OUT/fake-result.json, and closes the connection.

CHUNK POLICY (--policy):
  recorded   every recorded s2p chunk is its own send(), `--gap-ms` apart
  coalesce   consecutive s2p chunks with no p2s byte between them (same gate) are merged into ONE send()
  split:N    like coalesce, then every send is cut into pieces of at most N bytes (stress test for chunk sensitivity)
OUT/p2s.raw always receives everything the proxy sent.

  fake_server.py --listen 0.0.0.0:23 --arm ARM.json        # daemon; arm file re-read per connection
  fake_server.py --listen 0.0.0.0:23 --recording R.srv.jsonl --out DIR [--policy coalesce] [--once]

REPLY HOLD (per-session setting, `reply_hold` in fixtures/golden/replay/replay.json). `--hold-event SEQ --hold-ms MS`
(arm file: "hold": {"event": SEQ, "ms": MS}) delays the ONE send() that carries recorded server event SEQ: it leaves
MS milliseconds after the moment its gate opened (the proxy has sent every byte that preceded it in the recording),
instead of immediately. Everything else (causal gates, policy, divergence detection while holding) is unchanged.
No hold configured = no delay anywhere.

ARM.json: {"recording": "...srv.jsonl", "out": "DIR", "policy": "coalesce", "gap_ms": 0, "hold": {"event": 125, "ms": 20}}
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


class Unit:
    def __init__(self, gate, data=b'', close=False, seqs=()):
        self.gate, self.data, self.close, self.seqs = gate, data, close, list(seqs)
        self.hold = 0.0     # seconds to wait after the gate opened before sending (reply_hold)
        self.after_proxy_close = False   # recorded after the proxy's close: sent never, the proxy's close ends it


def apply_hold(units, hold):
    """hold = {'event': recorded seq, 'ms': N} or None. Marks the unit that carries that s2p event."""
    if not hold:
        return
    hit = [u for u in units if hold['event'] in u.seqs]
    if not hit:
        raise ValueError('reply_hold event %r is not a server event of this recording' % (hold['event'],))
    # split:N cuts that send into pieces that all carry the event: the first piece is held, the
    # rest follow it as usual
    hit[0].hold = float(hold['ms']) / 1000.0


def apply_reply_delay(units, ms):
    """REPLY LATENCY (scenario sessions, session.json "reply_delay_ms"): EVERY send leaves `ms` milliseconds after its
    gate opened (or after the previous send), like a server that answers after a short delay instead of at once.
    0 / None = no delay anywhere (the default; the top-level sessions never set it)."""
    if not ms:
        return
    for u in units:
        u.hold = max(u.hold, float(ms) / 1000.0)


def build_units(rec: recfmt.Recording, policy: str, max_chunk: int = 1 << 20) -> list:
    if policy.startswith('split:'):      # coalesce, then cut every send into pieces of at most N bytes (stress policy)
        n = int(policy.split(':', 1)[1])
        out = []
        for u in build_units(rec, 'coalesce', max_chunk):
            if u.close or len(u.data) <= n:
                out.append(u)
            else:
                out += [Unit(u.gate, u.data[i:i + n], seqs=u.seqs) for i in range(0, len(u.data), n)]
        return out
    units = []
    for e in rec.events:
        if e.dir != 's2p':
            continue
        if e.close:
            units.append(Unit(e.p2s_before, close=True, seqs=[e.seq]))
        elif (policy == 'coalesce' and units and not units[-1].close and units[-1].gate == e.p2s_before
              and len(units[-1].data) + len(e.data) <= max_chunk):
            units[-1].data += e.data
            units[-1].seqs.append(e.seq)
        else:
            units.append(Unit(e.p2s_before, e.data, seqs=[e.seq]))
    return units


def log(msg):
    print('fake: ' + msg, flush=True)


def serve_one(conn: socket.socket, rec: recfmt.Recording, out: str, policy: str, gap: float,
              stall: float, linger: float, hold=None, reply_delay_ms=0.0) -> dict:
    os.makedirs(out, exist_ok=True)
    units = build_units(rec, policy)
    apply_hold(units, hold)
    apply_reply_delay(units, reply_delay_ms)
    # server events recorded AFTER the proxy closed its side (a `$ c` disconnect: no byte marks it in the stream) are
    # never sent while the proxy is still connected; the proxy's own close is their gate
    p2s_close = next((e.seq for e in rec.events if e.dir == 'p2s' and e.close), None)
    for u in units:
        u.after_proxy_close = p2s_close is not None and min(u.seqs) > p2s_close
    held_since = None      # when the gate of the unit being held opened
    exp = rec.p2s_stream
    got = bytearray()
    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    conn.setblocking(False)
    idx = 0
    next_ok = 0.0
    last_progress = time.monotonic()
    result = {'status': None, 'policy': policy, 'gap_ms': gap * 1000, 'units_total': len(units),
              'expected_p2s_len': len(exp)}
    if hold:
        result['hold'] = dict(hold)
    if reply_delay_ms:
        result['reply_delay_ms'] = reply_delay_ms
    proxy_closed = False
    sent_close = False
    f_raw = open(os.path.join(out, 'p2s.raw'), 'wb')

    def diverge(kind, offset, extra=None):
        nxt = units[idx] if idx < len(units) else None
        result['status'] = kind
        result['divergence'] = {
            'p2s_offset': offset,
            'expected_hex': exp[offset:offset + 32].hex(),
            'got_hex': bytes(got[offset:offset + 32]).hex(),
            'expected_text': exp[max(0, offset - 40):offset + 40].decode('latin-1'),
            'got_text': bytes(got[max(0, offset - 40):offset + 40]).decode('latin-1'),
            'next_unit_index': idx,
            'next_unit_recording_seqs': nxt.seqs if nxt else None,
            'next_unit_waits_for_p2s_bytes': nxt.gate if nxt else None,
            **(extra or {})}
        log('FAIL %s at proxy->server offset %d: expected %r got %r' % (
            kind, offset, exp[offset:offset + 16], bytes(got[offset:offset + 16])))

    while result['status'] is None:
        now = time.monotonic()
        # ---- send everything whose gate is open --------------------------------------------
        while idx < len(units) and len(got) >= units[idx].gate and now >= next_ok:
            u = units[idx]
            if u.after_proxy_close:
                break
            if u.hold:
                if held_since is None:
                    held_since = now
                if now - held_since < u.hold:
                    break
                held_since = None
            try:
                if u.close:
                    conn.shutdown(socket.SHUT_WR)
                    sent_close = True
                else:
                    conn.setblocking(True)
                    conn.sendall(u.data)
                    conn.setblocking(False)
            except OSError as e:
                if proxy_closed:
                    break
                result['status'] = 'send-error'
                result['error'] = str(e)
                break
            idx += 1
            last_progress = now
            next_ok = now + gap
            now = time.monotonic()
        if result['status']:
            break
        # ---- receive -------------------------------------------------------------------------
        wait = 0.02
        if idx < len(units) and len(got) >= units[idx].gate and gap > 0:
            wait = max(0.0005, min(wait, next_ok - time.monotonic()))
        if held_since is not None and idx < len(units):
            wait = max(0.0005, min(wait, held_since + units[idx].hold - time.monotonic()))
        r, _, _ = select.select([conn], [], [], wait)
        if r:
            try:
                data = conn.recv(65536)
            except (BlockingIOError, InterruptedError):
                data = None
            except OSError:
                data = b''
            if data == b'':
                proxy_closed = True
                break
            if data:
                last_progress = time.monotonic()
                start = len(got)
                got += data
                f_raw.write(data)
                f_raw.flush()
                n = min(len(data), max(0, len(exp) - start))
                if data[:n] != exp[start:start + n]:
                    k = next(i for i in range(n) if data[i] != exp[start + i])
                    diverge('diverged', start + k)
                elif len(got) > len(exp):
                    diverge('extra-bytes', len(exp))
        # ---- completion / stall --------------------------------------------------------------
        idle = time.monotonic() - last_progress
        if idx >= len(units) and not result['status'] and idle > linger:
            break
        if idx < len(units) and units[idx].after_proxy_close and len(got) >= len(exp) and idle > stall:
            diverge('stalled', len(got), {'note': 'the recording has the proxy closing the connection here, but it '
                                                  'stayed connected for %.0fs' % idle})
        elif idx < len(units) and len(got) < units[idx].gate and idle > stall:
            diverge('stalled', len(got), {'note': 'proxy sent nothing for %.0fs but the recording expects %d more '
                                                  'bytes before the next server chunk' % (idle, units[idx].gate - len(got))})
    if result['status'] is None:
        # the recording itself has the PROXY closing first (a `$ c` disconnect ends the scenario sessions): what is
        # left are server events recorded after that close; every expected byte has arrived, so this is the recorded end
        if (idx < len(units) and proxy_closed and len(got) == len(exp)
                and all(u.after_proxy_close for u in units[idx:])):
            result['proxy_closed_first_as_recorded'] = True
            idx_left = len(units) - idx
            result['units_after_recorded_proxy_close'] = idx_left
            idx = len(units)
        if idx < len(units):
            result['status'] = 'proxy-closed-early'
            diverge('proxy-closed-early', len(got))
        elif len(got) < len(exp):
            result['status'] = 'short'
            diverge('short', len(got), {'note': 'proxy sent fewer bytes than recorded'})
        else:
            result['status'] = 'ok'
    result.update(units_sent=idx, p2s_len=len(got), proxy_closed=proxy_closed, server_close_sent=sent_close)
    f_raw.close()
    with open(os.path.join(out, 'fake-result.json'), 'w') as f:
        json.dump(result, f, indent=1)
    try:
        conn.close()
    except OSError:
        pass
    log('connection finished: %s (units %d/%d, p2s %d/%d bytes)' % (
        result['status'], idx, len(units), len(got), len(exp)))
    return result


def hostport(s):
    h, _, p = s.rpartition(':')
    return h or '0.0.0.0', int(p)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--listen', default='0.0.0.0:23')
    ap.add_argument('--arm')
    ap.add_argument('--recording')
    ap.add_argument('--out')
    ap.add_argument('--policy', default='coalesce', help='recorded | coalesce | split:N')
    ap.add_argument('--gap-ms', type=float, default=0.0)
    ap.add_argument('--stall-timeout', type=float, default=30.0)
    ap.add_argument('--linger', type=float, default=1.5, help='idle seconds to wait for the proxy to close after the last chunk')
    ap.add_argument('--hold-event', type=int, help='recorded server event seq whose send is held (see REPLY HOLD)')
    ap.add_argument('--hold-ms', type=float, default=0.0)
    ap.add_argument('--reply-delay-ms', type=float, default=0.0, help='every send leaves this long after its gate opened (see REPLY LATENCY)')
    ap.add_argument('--once', action='store_true')
    a = ap.parse_args()
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(hostport(a.listen))
    srv.listen(1)
    log('listening on %s' % a.listen)
    while True:
        conn, peer = srv.accept()
        cfg = {'recording': a.recording, 'out': a.out, 'policy': a.policy, 'gap_ms': a.gap_ms,
               'hold': {'event': a.hold_event, 'ms': a.hold_ms} if a.hold_event is not None and a.hold_ms else None}
        if a.arm and os.path.exists(a.arm):
            cfg.update(json.load(open(a.arm)))
        if not cfg['recording'] or not cfg['out']:
            log('connection from %s but no recording armed; closing' % peer[0])
            conn.close()
            continue
        log('connection from %s: replaying %s (policy %s, gap %.1f ms, hold %s) -> %s' % (
            peer[0], cfg['recording'], cfg['policy'], cfg['gap_ms'], cfg.get('hold') or 'none', cfg['out']))
        rec = recfmt.load_server(cfg['recording'])
        serve_one(conn, rec, cfg['out'], cfg['policy'], cfg['gap_ms'] / 1000.0, a.stall_timeout, a.linger,
                  hold=cfg.get('hold'), reply_delay_ms=cfg.get('reply_delay_ms', a.reply_delay_ms))
        if a.once:
            return


if __name__ == '__main__':
    main()
