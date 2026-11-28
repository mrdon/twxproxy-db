"""On-disk formats of the capture/replay harness (stdlib only). See README.md.

Two JSON-lines files per recording, line 1 of each is a header object:

  NAME.srv.jsonl   server conversation as seen by the tap (proxy <-> game server)
      {"format":"twx-replay-recording","version":1,"kind":"server","meta":{...}}
      {"seq":0,"dir":"s2p","t":0.0123,"len":5,"hex":"fffd..."}     bytes server -> proxy
      {"seq":1,"dir":"p2s","t":0.2210,"len":2,"hex":"fffb.."}      bytes proxy -> server
      {"seq":7,"dir":"s2p","t":9.5,"close":true}                    server closed its side
  NAME.term.jsonl  what the terminal sent, with the sync anchor for each send
      {"format":"twx-replay-recording","version":1,"kind":"terminal","meta":{...}}
      {"seq":0,"hex":"24","label":"$","anchor":"<hex of last bytes received>","count":1,"pos":812,"t":3.1}

`seq` is the tap's global order of events. `t` is seconds since the tap accepted the
connection (informational only: never used for sync). Payloads are lowercase hex.
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field

FORMAT = 'twx-replay-recording'
VERSION = 1
ANCHOR_LEN = 40


@dataclass
class Event:
    seq: int
    dir: str            # 's2p' | 'p2s'
    t: float
    data: bytes = b''
    close: bool = False
    p2s_before: int = 0  # filled by Recording: p2s bytes preceding this event in tap order


@dataclass
class Recording:
    meta: dict = field(default_factory=dict)
    events: list = field(default_factory=list)

    def finish(self) -> 'Recording':
        n = 0
        for e in self.events:
            e.p2s_before = n
            if e.dir == 'p2s':
                n += len(e.data)
        return self

    @property
    def p2s_stream(self) -> bytes:
        return b''.join(e.data for e in self.events if e.dir == 'p2s')

    @property
    def s2p_stream(self) -> bytes:
        return b''.join(e.data for e in self.events if e.dir == 's2p')


def _line(o) -> str:
    return json.dumps(o, separators=(',', ':'))


def header(kind: str, meta: dict) -> str:
    return _line({'format': FORMAT, 'version': VERSION, 'kind': kind, 'meta': dict(sorted(meta.items()))})


def event_line(e: Event) -> str:
    o = {'seq': e.seq, 'dir': e.dir, 't': round(e.t, 4)}
    if e.close:
        o['close'] = True
    else:
        o['len'] = len(e.data)
        o['hex'] = e.data.hex()
    return _line(o)


def save_server(path, rec: Recording) -> None:
    with open(path, 'w', newline='\n') as f:
        f.write(header('server', rec.meta) + '\n')
        for e in rec.events:
            f.write(event_line(e) + '\n')


def load_server(path) -> Recording:
    rec = Recording()
    with open(path) as f:
        h = json.loads(f.readline())
        check_header(h, 'server')
        rec.meta = h['meta']
        for ln in f:
            o = json.loads(ln)
            rec.events.append(Event(o['seq'], o['dir'], o['t'], bytes.fromhex(o.get('hex', '')), bool(o.get('close'))))
    return rec.finish()


def check_header(h: dict, kind: str) -> None:
    if h.get('format') != FORMAT or h.get('version') != VERSION or h.get('kind') != kind:
        raise ValueError('not a %s v%d %s file: %r' % (FORMAT, VERSION, kind, h))


# ---- terminal side ---------------------------------------------------------
@dataclass
class Key:
    seq: int
    data: bytes
    label: str
    anchor: bytes       # tail of the terminal output (raw wire bytes) at the moment of sending
    count: int          # occurrences of `anchor` ending in [prev_pos, pos] in the recorded stream
    pos: int            # length of the terminal stream when it was sent
    t: float = 0.0


def save_terminal(path, meta: dict, keys: list) -> None:
    with open(path, 'w', newline='\n') as f:
        f.write(header('terminal', meta) + '\n')
        for k in keys:
            f.write(_line({'seq': k.seq, 'hex': k.data.hex(), 'label': k.label, 'anchor': k.anchor.hex(),
                           'count': k.count, 'pos': k.pos, 't': round(k.t, 3)}) + '\n')


def load_terminal(path):
    keys = []
    with open(path) as f:
        h = json.loads(f.readline())
        check_header(h, 'terminal')
        for ln in f:
            o = json.loads(ln)
            keys.append(Key(o['seq'], bytes.fromhex(o['hex']), o.get('label', ''), bytes.fromhex(o['anchor']),
                            o['count'], o['pos'], o.get('t', 0.0)))
    return h['meta'], keys


def count_ends(stream, anchor: bytes, start: int, stop: int | None = None) -> list:
    """End offsets of every (possibly overlapping) occurrence of `anchor` in `stream`
    whose end lies in [start, stop] (stop None = no limit)."""
    ends = []
    i = max(0, start - len(anchor))
    n = len(anchor)
    while True:
        j = stream.find(anchor, i)
        if j < 0:
            break
        e = j + n
        if stop is not None and e > stop:
            break
        if e >= start:
            ends.append(e)
        i = j + 1
    return ends
