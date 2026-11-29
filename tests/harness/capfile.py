"""Reader/writer for TWX Proxy `.cap` binary capture files (Log.pas). Stdlib only.

docs/file-formats.md section 5: frames of  u32 Timestamp (GetTickCount, ms, little-endian) + u16 EntrySize +
EntrySize payload bytes, simply concatenated.

Findings from real files (tests/harness/test_oracle.py, see its README): the original also appends
UNFRAMED text to a `.cap` through TModLog.WriteLog at three moments (TCP.pas), so a real capture contains
non-frame bytes between frames. `parse` recognises exactly those three texts; `parse_strict` does not and
shows what the original's own playback reader (which never skips them) sees.
"""
from __future__ import annotations

import re
import struct
from dataclasses import dataclass, field

HEADER = 6
MIN_FRAME = 7              # FormCap.MinFrameSize and the playback end test (Log.pas GetNextLogEntry)
MAX_PLAY_DELAY_MS = 10000  # TModLog default MaxPlayDelay
CUT_DELAY_MS = 5000
U32 = 0xFFFFFFFF

# TModLog.WriteLog texts (TCP.pas:1259, 1333, 1429): endl is CRLF; the date text is DateTimeToStr(Now)
MARKERS = [
    ('connection_accepted', re.compile(rb'\r\n\r\n-{80}\r\nConnection accepted\. \([^\r\n)]*\)\r\n')),
    ('connection_lost', re.compile(rb'\r\nConnection lost\. \([^\r\n)]*\)')),
    ('logging_renabled', re.compile(rb'\r\n\r\nLogging renabled\. \([^\r\n)]*\)\r\n\r\n')),
]


@dataclass
class Frame:
    offset: int
    timestamp: int
    size: int
    payload: bytes = field(repr=False)


@dataclass
class RawText:
    offset: int
    kind: str
    data: bytes


@dataclass
class Parsed:
    items: list                 # Frame and RawText, in file order
    consumed: int               # bytes accounted for
    total: int                  # file size
    trailing: bytes = b''       # bytes that are neither a frame nor a known marker (also set on overrun)

    @property
    def frames(self) -> list:
        return [i for i in self.items if isinstance(i, Frame)]

    @property
    def raw_texts(self) -> list:
        return [i for i in self.items if isinstance(i, RawText)]

    @property
    def tiles(self) -> bool:
        return self.consumed == self.total and not self.trailing

    def payload(self) -> bytes:
        return b''.join(f.payload for f in self.frames)


def parse(data: bytes, *, markers: bool = True) -> Parsed:
    """Split a capture into frames (and, if `markers`, the original's unframed WriteLog texts).

    Stops at the first thing that is neither (a partial header, an EntrySize that overruns the file, an
    unknown byte run): the rest is returned in `trailing`.
    """
    items: list = []
    pos, n = 0, len(data)
    while pos < n:
        if markers:
            for kind, rx in MARKERS:
                m = rx.match(data, pos)
                if m:
                    items.append(RawText(pos, kind, data[pos:m.end()]))
                    pos = m.end()
                    break
            else:
                m = None
            if m:
                continue
        if pos + HEADER > n:
            break
        ts, size = struct.unpack_from('<IH', data, pos)
        if pos + HEADER + size > n:
            break
        items.append(Frame(pos, ts, size, bytes(data[pos + HEADER:pos + HEADER + size])))
        pos += HEADER + size
    return Parsed(items, pos, n, bytes(data[pos:]))


def parse_strict(data: bytes) -> Parsed:
    return parse(data, markers=False)


def build(frames) -> bytes:
    """frames: iterable of (timestamp, payload_bytes)."""
    out = bytearray()
    for ts, payload in frames:
        out += struct.pack('<IH', ts & U32, len(payload)) + payload
    return bytes(out)


def play_delay_ms(last: int, ts: int, max_delay_ms: int = MAX_PLAY_DELAY_MS) -> tuple:
    """TModLog.GetNextLogEntry timer interval for a frame stamped `ts` after one stamped `last`
    (last == 0: nothing played yet). Returns (interval_ms, was_cut)."""
    if last == 0:
        return 1, False
    if last == ts:
        x = 1
    elif last > ts:
        x = (ts + (U32 - last)) & U32          # Cardinal arithmetic, as in the original
    else:
        x = ts - last
    if x > max_delay_ms:
        return CUT_DELAY_MS, True
    return x, False


def simulate_playback(data: bytes, max_delay_ms: int = MAX_PLAY_DELAY_MS) -> list:
    """Model of what the ORIGINAL's playback broadcasts for `data`, as a list of
    (interval_ms_before_it, payload, note). Implements Log.pas GetNextLogEntry literally, including its
    oddities (verified against the original in test_oracle_playback; see the report):
      * end of file test is `pos + 7 >= size` evaluated BEFORE reading a header, so a last frame whose
        total length is <= 7 bytes is never played;
      * an EntrySize larger than the rest of the file still plays: BlockRead gets what exists and the rest
        of the AllocMem'd buffer is zero bytes;
      * EntrySize = 0 frames are skipped and the NEXT real frame's timer is forced to 1 ms.
    """
    out = []
    pos, size, last = 0, len(data), 0
    force_1ms = False
    while True:
        if pos + MIN_FRAME >= size:
            break
        ts, n = struct.unpack_from('<IH', data, pos)
        pos += HEADER
        if n == 0:
            force_1ms = True
            continue
        body = bytes(data[pos:pos + n])
        body += b'\0' * (n - len(body))
        pos = min(pos + n, size)
        interval, cut = play_delay_ms(last, ts, max_delay_ms)
        note = 'cut' if cut else ''
        if force_1ms:
            interval, note, force_1ms = 1, (note + ' after-dud').strip(), False
        last = ts
        out.append((interval, body, note))
    return out
