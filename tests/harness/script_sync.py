"""Server-aligned comparison of a scenario script case (stdlib only; used by script_compare.py).

Both proxies talk to their own game server restored from the same snapshot, so as long as what the two servers SENT is
the same (after the named normalisations below), the two proxies had the same information and must have sent the
same keys, byte for byte and in order, and must have shown the same terminal text. The two runs only part where the
game rolls dice / moves an NPC on its own clock (the servers' output differs) or where the script draws a random
number (the proxies' output differs first, with identical server data). This module finds that point:

  sync end    the first server-side divergence (first differing normalised server line), or the case's cut marker,
              whichever comes first in the server stream
  upstream    every CR-terminated key chunk a proxy had sent before the sync end must equal the other side's chunk at
              that index (the longer of the two prefixes is required on both sides)
  proxy-first if the keys part BEFORE the servers do, the proxies decided differently on the same data: a failure,
              unless the case names a script-random rule that explains this very difference (SCRIPT_RANDOM_WARP:
              both sides sent a sector that is an adjacent warp of the sector the side's own server displayed;
              RANDOM_MOTTO_ANNOUNCE: Zedbot announced its random motto on one side); the sync then ends there
  terminal    the terminal text after the login, up to the terminal position where the last server line before the
              sync end was shown, must be equal after the normalisations of the exact mode

Normalisations of the server stream used ONLY to find the divergence point (each named and counted):
  CLOCK, TIP, INTRO, LAG, TWGS_REGISTRATION (see livecmp.NORMS), PORT_REGEN (port product amounts below 100%),
  PLANET_REGEN (planet product amounts) and the case's own named norms (Zedbot motto/code).
"""
from __future__ import annotations

import json
import re
from pathlib import Path

STRIP = re.compile(rb'\x1b\[[0-9;?]*[A-Za-z]|\xff[\xfb-\xfe].|\xff[\xf0-\xfa]|\x00')
IAC = re.compile(rb'\xff[\xfb-\xfe].|\xff[\xf0-\xfa]')

SYNC_NORMS = {
    'PLANET_REGEN': 'planets produce with game time: the planet amount column of a planet\'s product table (e.g. 5,000 vs 5,001) differs by the ticks between the runs; masked only to find where the servers\' output diverges',
    'SCRIPT_RANDOM_WARP': 'the script picks its next sector at random (scripts that roam): the first keys that differ on identical server data are accepted only when the sector each side sent is an adjacent warp of the sector its own server displayed; the exact comparison ends there',
    'RANDOM_MOTTO_ANNOUNCE': 'Zedbot announces its random motto as a general announcement (Computer A) only now and then, on either proxy: a key chunk "c a <MOTTO>" sent by one side only ends the exact comparison there',
    'SYNC_SERVER_DIVERGED': 'the two game servers\' output differs (dice, NPC moves, turns): the exact comparison of keys and terminal text ends at the first differing server line; counted per case',
}


def _mapped_text(chunks):
    """[(bytes, event index)] -> (text, per-char event index): ANSI/telnet/NUL stripped, CP437, CR LF / lone CR -> LF
    (as tnclient.to_text does for the terminal)."""
    raw = bytearray()
    src = []
    for data, ev in chunks:
        raw += data
        src.extend([ev] * len(data))
    raw = bytes(raw)
    out = bytearray()
    omap = []
    pos = 0
    for m in STRIP.finditer(raw):
        out += raw[pos:m.start()]
        omap.extend(src[pos:m.start()])
        pos = m.end()
    out += raw[pos:]
    omap.extend(src[pos:])
    txt = out.decode('cp437')
    t2 = []
    m2 = []
    i = 0
    n = len(txt)
    while i < n:
        ch = txt[i]
        if ch == '\r':
            if i + 1 < n and txt[i + 1] == '\n':
                i += 1
                continue
            ch = '\n'
        t2.append(ch)
        m2.append(omap[i])
        i += 1
    return ''.join(t2), m2


class Stream:
    """One side's upstream taps (all connections, in order)."""

    def __init__(self, side_dir: Path, case_norm):
        self.events = []
        for f in sorted(Path(side_dir).glob('upstream-*.srv.jsonl')):
            with open(f) as fh:
                fh.readline()
                for ln in fh:
                    o = json.loads(ln)
                    if 'hex' in o and o.get('hex'):
                        self.events.append((o['dir'], bytes.fromhex(o['hex'])))
        self.text, self.cmap = _mapped_text([(d, i) for i, (dr, d) in enumerate(self.events) if dr == 's2p'])
        self.lines = []          # (start char, line text)
        st = 0
        for k, ch in enumerate(self.text):
            if ch == '\n':
                self.lines.append((st, self.text[st:k]))
                st = k + 1
        self.lines.append((st, self.text[st:]))
        # key chunks: CR-terminated, telnet commands removed, case norms applied per chunk
        raw = bytearray()
        src = []
        for i, (dr, d) in enumerate(self.events):
            if dr == 'p2s':
                raw += d
                src.extend([i] * len(d))
        raw = bytes(raw)
        keep = bytearray()
        ksrc = []
        pos = 0
        for m in IAC.finditer(raw):
            keep += raw[pos:m.start()]
            ksrc.extend(src[pos:m.start()])
            pos = m.end()
        keep += raw[pos:]
        ksrc.extend(src[pos:])
        self.chunks = []         # (normalised text, raw bytes, event index of the last byte, event index per byte)
        st = 0
        for k, b in enumerate(keep):
            if b == 13:
                c = bytes(keep[st:k + 1])
                self.chunks.append((case_norm(c.decode('latin-1')), c, ksrc[k], ksrc[st:k + 1]))
                st = k + 1
        if st < len(keep):
            c = bytes(keep[st:])
            self.chunks.append((case_norm(c.decode('latin-1')), c, ksrc[-1], ksrc[st:]))
        self.p2s_len = len(keep)

    def event_at(self, char_pos):
        return self.cmap[char_pos] if char_pos < len(self.cmap) else len(self.events)

    def chunks_before(self, ev):
        return sum(1 for c in self.chunks if c[2] < ev)

    def server_before(self, ev):
        """Server text received before event `ev`."""
        k = 0
        lo, hi = 0, len(self.cmap)
        while lo < hi:
            mid = (lo + hi) // 2
            if self.cmap[mid] < ev:
                lo = mid + 1
            else:
                hi = mid
        k = lo
        return self.text[:k]


_LINE_NORMS = [
    ('CLOCK', re.compile(r'TL=\d\d:\d\d:\d\d'), 'TL=<T>'),
    ('CLOCK', re.compile(r'\b\d{1,2}:\d{2}(:\d{2})? ?[AP]M\b'), '<TIME>'),
    ('CLOCK', re.compile(r'(?<!\d)\d{2}:\d{2}:\d{2}(?!\d)'), '<TIME24>'),
    ('CLOCK', re.compile(r'\b(Mon|Tue|Wed|Thu|Fri|Sat|Sun) (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{1,2}, \d{4}\b'), '<DATE>'),
    ('CLOCK', re.compile(r'\b\d{1,2}/\d{1,2}/\d{2,4}\b'), '<DATE>'),
    ('LAG', re.compile(r'((?:Average|Maximum) Interval Lag:\s+)\d+ ms \(\d+%\)'), r'\1<N>'),
    ('TWGS_REGISTRATION', re.compile(r'([Rr]egistered to) .*'), r'\1 <REGISTERED>'),
    ('PORT_REGEN', re.compile(r'^((?:Fuel Ore|Organics|Equipment)\s+(?:Buying|Selling)\s+)\d+(\s+(?:\d|[1-9]\d)%)'), r'\1<AMT>\2'),
    ('PLANET_REGEN', re.compile(r'^((?:Fuel Ore|Organics|Equipment)\s+[\d,]+\s+[\d,]+\s+[\d,]+\s+)[\d,]+'), r'\1<AMT>'),
]


def norm_lines(lines, case_norm, hit):
    """Normalised server lines: [(text, index into `lines`)]; the TIP and INTRO blocks collapse to one line each."""
    out = []
    block = None
    for i, (_, ln) in enumerate(lines):
        if block:
            if '[Pause]' in ln or 'Enter your choice:' in ln:
                block = None
            continue
        if 'This copy of TW2002 is Registered to' in ln:
            block = 'TIP'
        elif 'Use ANSI graphics? Yes' in ln or 'module now loading.' in ln:
            block = 'INTRO'
        if block:
            hit(block)
            out.append(('<%s>' % block, i))
            continue
        for name, rx, rep in _LINE_NORMS:
            ln, n = rx.subn(rep, ln)
            if n:
                hit(name, n)
        out.append((case_norm(ln), i))
    return out


def divergence(so: Stream, sp: Stream, case_norm, hit):
    """(char pos oracle, char pos port, info) of the first server-side difference; None when identical."""
    no, np_ = norm_lines(so.lines, case_norm, hit), norm_lines(sp.lines, case_norm, hit)
    n = min(len(no), len(np_))
    k = next((i for i in range(n) if no[i][0] != np_[i][0]), n)
    if k == n and len(no) == len(np_):
        return None
    lo = no[k][1] if k < len(no) else len(so.lines)
    lp = np_[k][1] if k < len(np_) else len(sp.lines)
    a = so.lines[lo][1] if lo < len(so.lines) else ''
    b = sp.lines[lp][1] if lp < len(sp.lines) else ''
    c = next((i for i in range(min(len(a), len(b))) if a[i] != b[i]), min(len(a), len(b)))
    po = so.lines[lo][0] + c if lo < len(so.lines) else len(so.text)
    pp = sp.lines[lp][0] + c if lp < len(sp.lines) else len(sp.text)
    return po, pp, {'server_line': k, 'oracle': a[:160], 'port': b[:160]}


def cut_pos(s: Stream, cut):
    if not cut:
        return None
    rx, n = cut
    ms = list(re.finditer(rx, s.text, re.S))
    return ms[n - 1].end() if len(ms) >= n else None


# ---- script-random explanations -----------------------------------------------------------------------------
def _warps_of(text: str, sector: int):
    """Adjacent sectors of `sector` from the side's own server text: its latest 'Warps to Sector(s)' line and the rows
    of a density scan / holo scan taken while it was the current sector."""
    ws = set()
    for m in re.finditer(r'Sector\s+:\s+%d in [^\n]*\n(?:[^\n]*\n){0,12}?Warps to Sector\(s\)\s*:([^\n]*)' % sector, text):
        ws = {int(x) for x in re.findall(r'\d+', m.group(1))}
    # density scan rows printed after the last command prompt in that sector
    last = None
    for m in re.finditer(r'Command \[TL=[^\]]*\]:\[%d\] \(\?=Help\)\?' % sector, text):
        last = m.start()
    if last is not None:
        seg = text[last:]
        for m in re.finditer(r'Sector\s+\(?\s*(\d+)\)?\s+==>', seg):
            ws.add(int(m.group(1)))
    return ws


def _current_sector(text: str):
    m = None
    for m in re.finditer(r'Command \[TL=[^\]]*\]:\[(\d+)\] \(\?=Help\)\?', text):
        pass
    return int(m.group(1)) if m else None


def explain_random(rules, so: Stream, sp: Stream, i: int, hit):
    """Named explanation of a key difference at chunk i on identical server data, or None."""
    ca, cb = so.chunks[i], sp.chunks[i]
    if 'RANDOM_MOTTO_ANNOUNCE' in rules and ('c a <MOTTO>\r' in ca[0]) != ('c a <MOTTO>\r' in cb[0]):
        hit('RANDOM_MOTTO_ANNOUNCE')
        return 'RANDOM_MOTTO_ANNOUNCE'
    if 'SCRIPT_RANDOM_WARP' in rules:
        na, nb = re.findall(r'\d+', ca[0]), re.findall(r'\d+', cb[0])
        # the first number that differs
        k = next((j for j in range(min(len(na), len(nb))) if na[j] != nb[j]), None)
        if k is not None:
            ok = True
            why = []
            for s, ch, nums in ((so, ca, na), (sp, cb, nb)):
                # the server text that side had received when it sent the first digit of that number
                ms = list(re.finditer(rb'\d+', ch[1]))
                ev = ch[3][ms[k].start()] if k < len(ms) else ch[2]
                txt = s.server_before(ev)
                cur = _current_sector(txt)
                ws = _warps_of(txt, cur) if cur is not None else set()
                if int(nums[k]) not in ws:
                    ok = False
                why.append('%s at %s (warps %s)' % (nums[k], cur, sorted(ws)[:12]))
            if ok:
                hit('SCRIPT_RANDOM_WARP')
                return 'SCRIPT_RANDOM_WARP: ' + '; '.join(why)
            return None
    return None


class SyncResult:
    def __init__(self):
        self.reason = ''           # 'identical' | 'cut' | 'server' | 'random:<rule>'
        self.chunks = 0            # key chunks compared exactly
        self.end_o = self.end_p = None   # server char positions of the sync end
        self.info = {}
        self.fail = None


def sync(case, d: Path, case_norm, hit) -> SyncResult:
    r = SyncResult()
    so, sp = Stream(d / 'oracle', case_norm), Stream(d / 'port', case_norm)
    r.streams = (so, sp)
    if not so.events or not sp.events:
        r.fail = 'no upstream capture: oracle %s, port %s' % (bool(so.events), bool(sp.events))
        return r
    dv = divergence(so, sp, case_norm, hit)
    co, cp_ = cut_pos(so, case.cut), cut_pos(sp, case.cut)
    if dv is None and co is None:
        r.reason, r.end_o, r.end_p = 'identical', len(so.text), len(sp.text)
    elif co is not None and cp_ is not None and (dv is None or (co <= dv[0] and cp_ <= dv[1])):
        r.reason, r.end_o, r.end_p = 'cut', co, cp_
    elif dv is not None:
        r.reason, r.end_o, r.end_p = 'server', dv[0], dv[1]
        r.info['server_divergence'] = dv[2]
        hit('SYNC_SERVER_DIVERGED')
    else:
        r.fail = 'cut marker reached on one side only (oracle %s, port %s) while the servers\' output did not differ' % (co is not None, cp_ is not None)
        return r
    eo, ep = so.event_at(r.end_o), sp.event_at(r.end_p)
    no, np_ = so.chunks_before(eo), sp.chunks_before(ep)
    need = max(no, np_)
    r.info.update(sync_end=r.reason, key_chunks_before_end={'oracle': no, 'port': np_},
                  key_chunks_total={'oracle': len(so.chunks), 'port': len(sp.chunks)})
    for i in range(need):
        a = so.chunks[i][0] if i < len(so.chunks) else None
        b = sp.chunks[i][0] if i < len(sp.chunks) else None
        if a == b:
            continue
        why = explain_random(getattr(case, 'sync_random', ()), so, sp, i, hit) if a is not None and b is not None else None
        if why:
            r.reason = 'random'
            r.info['random_draw'] = why
            r.chunks = i
            # the terminal comparison ends where the side had received the server data that prompted this chunk
            r.end_o = _server_pos_before(so, so.chunks[i][3][0])
            r.end_p = _server_pos_before(sp, sp.chunks[i][3][0])
            r.info['key_chunks_exact'] = i
            return r
        ctx = lambda s: ''.join(c[0] for c in s.chunks[max(0, i - 4):i])
        r.fail = ('the proxies sent different keys while their game servers had sent the same data (key chunk %d of %d '
                  'required before the %s):\n  before: %r\n  oracle: %r\n  port:   %r\n  oracle had seen: %r\n  port had seen:   %r' % (
                      i, need, {'identical': 'end', 'cut': 'cut marker', 'server': 'first server difference'}[r.reason], ctx(so)[-160:],
                      a, b, so.server_before(so.chunks[i][2] + 1)[-240:] if i < len(so.chunks) else '',
                      sp.server_before(sp.chunks[i][2] + 1)[-240:] if i < len(sp.chunks) else ''))
        return r
    # the chunk in progress at the sync end: the bytes each side had sent of it must agree (the longer prefix on both)
    if need < len(so.chunks) or need < len(sp.chunks):
        ra = bytes(b for b, ev in zip(so.chunks[need][1], so.chunks[need][3]) if ev < eo) if need < len(so.chunks) else b''
        rb = bytes(b for b, ev in zip(sp.chunks[need][1], sp.chunks[need][3]) if ev < ep) if need < len(sp.chunks) else b''
        fa = so.chunks[need][1] if need < len(so.chunks) else b''
        fb = sp.chunks[need][1] if need < len(sp.chunks) else b''
        longer = ra if len(ra) >= len(rb) else rb
        plain = all(c[0] == c[1].decode('latin-1') for c in (so.chunks[need:need + 1] + sp.chunks[need:need + 1]))
        if longer and plain and not (fa.startswith(longer) and fb.startswith(longer)):
            why = explain_random(getattr(case, 'sync_random', ()), so, sp, need, hit) if fa and fb else None
            if why:
                r.reason = 'random'
                r.info['random_draw'] = why
                r.end_o = _server_pos_before(so, so.chunks[need][3][0])
                r.end_p = _server_pos_before(sp, sp.chunks[need][3][0])
                r.chunks = need
                r.info['key_chunks_exact'] = need
                return r
            r.fail = ('the proxies sent different keys while their game servers had sent the same data (key chunk %d, the one in '
                      'progress at the %s):\n  oracle had sent %r of %r\n  port had sent   %r of %r\n  oracle had seen: %r\n  port had seen:   %r' % (
                          need, r.reason, ra, fa, rb, fb, so.server_before(eo)[-240:], sp.server_before(ep)[-240:]))
            return r
    r.chunks = need
    r.info['key_chunks_exact'] = need
    return r


def _server_pos_before(s: Stream, ev: int) -> int:
    """Server text position of what the side had received before key event `ev` was sent."""
    return len(s.server_before(ev))


def terminal_end(s: Stream, transcript: str, end: int):
    """Position in the terminal transcript where the side's terminal had shown the server text up to `end`: the end of
    the m-th terminal line equal to the last complete server line (>= 8 chars) before `end`, m being its occurrence
    count in the server text. None when it cannot be located."""
    from collections import Counter
    lines = [ln for st, ln in s.lines if st + len(ln) < end]
    tl = transcript.split('\n')
    tc, sc = Counter(tl), Counter(ln for st, ln in s.lines)
    # the anchor: the last complete server line before `end` that the terminal shows exactly as often as the server
    # sent it in the whole session (no proxy-made line looks like it), so its m-th occurrence is the same line
    for back in range(len(lines) - 1, max(-1, len(lines) - 400), -1):
        x = lines[back]
        if len(x.strip()) >= 8 and tc[x] == sc[x]:
            break
    else:
        return None
    m = sum(1 for ln in lines[:back + 1] if ln == x)
    pos = 0
    seen = 0
    for ln in tl:
        if ln == x:
            seen += 1
            if seen == m:
                return _extend_to_byte(s, transcript, pos + len(ln) + 1, back, end)
        pos += len(ln) + 1
    return None


def _extend_to_byte(s: Stream, transcript: str, tpos: int, back: int, end: int) -> int:
    """The anchor line only fixes the terminal position at a line end. The sync end is a server BYTE position: what the
    server sent after the anchor line up to `end` (the shared lines in front of the first differing byte, even when
    they arrived in the same packet as it) was shown by the terminal as well, so the cut moves forward over it. Which
    line a side's anchor is differs per side (an anchor must occur as often in the terminal as in the server text), so
    cutting at the anchor alone would drop a shared line from one side only. The terminal must show that text exactly;
    if it does not, the anchor position is kept (the comparison then reports whatever differs)."""
    st, ln = s.lines[back]
    rest = s.text[st + len(ln) + 1:end]
    if rest and transcript.startswith(rest, tpos):
        return tpos + len(rest)
    return tpos
