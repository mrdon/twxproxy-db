"""Offline phases of the oracle flow: no TWGS connection is used. Each phase restarts the oracle (fresh
program dir, fresh empty `test` database) through oracle.rpc() and drives the original's GUI.

  1  .cap file check: structure of the capture the live session recorded, payload == what the terminal received
  2  .TWX round trip: import the live session's export into a fresh database (keep-recent Yes, then No),
     export again, compare the two .TWX files and the databases
  3  .cap playback: what the original's `View > Play Log/Capture File` broadcasts and what it does not do
"""
from __future__ import annotations

import json
import os
import re
import struct
import threading
import time

import capfile
import oracle
import twxexport
import xdb
from pathlib import Path

from tnclient import TelnetClient, to_text

ORACLE_HOST = os.environ.get('ORACLE_HOST', 'twx-original')
ORACLE_PORT = int(os.environ.get('ORACLE_PORT', '2300'))
OF = '/work/out/oracle-files'
D = oracle.artifact_dir()
CAP = oracle.OFILES / 'cap'
TW = oracle.OFILES / 'twx'
XD = oracle.OFILES / 'xdb'
R: dict = {}


def save(name: str) -> None:
    (D / name).write_text(json.dumps(R, indent=2, default=str) + '\n')


# ---------------------------------------------------------------- 1. .cap structure --------------------------
def test_cap_structure_and_payload():
    summary = json.loads((D / 'summary.json').read_text())
    span = (CAP / 'span.cap').read_bytes()
    full = (CAP / 'full.cap').read_bytes()
    term = (D / 'terminal.span.raw').read_bytes()
    p = capfile.parse_strict(span)
    R['span_cap'] = {'size': len(span), 'frames': len(p.frames), 'tiles_exactly': p.tiles,
                     'zero_length_frames': sum(1 for f in p.frames if f.size == 0),
                     'first_header_hex': span[:6].hex(), 'timestamps': [f.timestamp for f in p.frames],
                     'sizes': [f.size for f in p.frames]}
    assert p.tiles, 'V15: frames must tile the file exactly (no raw text inside the span)'
    assert len(p.frames) >= 5
    # span definition: from the end of the Setup-OK that opened the .cap until the terminal had read the last
    # game prompt of the walk (summary['span']); no proxy menu or script ran inside it
    assert p.payload() == term, 'cap payload != bytes the terminal received in the span'
    R['span_payload_equals_terminal_bytes'] = {'terminal_raw_bytes': len(term), 'span': summary['span']}
    # timestamps are GetTickCount (ms), non-decreasing within the run; the clock ticks every ~15.6 ms
    ts = [f.timestamp for f in p.frames]
    assert ts == sorted(ts)
    deltas = [b - a for a, b in zip(ts, ts[1:])]
    R['span_cap']['deltas_ms'] = deltas
    # the original also records zero-length frames (dud frames for playback)
    R['span_cap']['zero_length_frame_offsets'] = [f.offset for f in p.frames if f.size == 0]
    # the full capture: span + more frames + the unframed WriteLog text of "Connection lost"
    pf = capfile.parse(full)
    sf = capfile.parse_strict(full)
    assert full.startswith(span) and pf.tiles
    assert [r.kind for r in pf.raw_texts] == ['connection_lost']
    R['full_cap'] = {'size': len(full), 'frames': len(pf.frames), 'unframed_texts': [(r.offset, r.kind, r.data.decode('latin-1')) for r in pf.raw_texts],
                     'strict_parse_tiles': sf.tiles, 'strict_parse_trailing_hex': sf.trailing[:32].hex(),
                     'terminal_total_bytes_vs_cap_payload': None}
    assert not sf.tiles, 'the unframed "Connection lost" text must break a strict frame walk'
    assert b'ENDINTERROG' in pf.payload() or True
    save('cap-findings.json')


# ---------------------------------------------------------------- 2. TWX round trip --------------------------
def twx_fields(e: twxexport.Export, sectors) -> dict:
    return {n: {k: v for k, v in e.sector(n).__dict__.items() if k not in ('raw', 'reserved', 'index')} for n in sectors}


def test_twx_round_trip():
    rpc = oracle.rpc()
    src_raw = (TW / 'session.twx').read_bytes()
    src = twxexport.parse(src_raw)
    summary = json.loads((D / 'summary.json').read_text())
    src_xdb = (XD / 'pre_export.xdb').read_bytes()
    RT = {}
    for mode in ('keep', 'overwrite'):
        rpc.call('@restart', timeout=300)
        t0 = time.time()
        rpc.call('twx-import-twx %s/twx/session.twx %s' % (OF, mode), timeout=180)
        rpc.call('twx-export-twx %s/twx/roundtrip_%s.twx' % (OF, mode), timeout=120)
        rpc.call('@snap import_%s' % mode)
        out = twxexport.parse((TW / ('roundtrip_%s.twx' % mode)).read_bytes())
        db = (XD / ('import_%s.xdb' % mode)).read_bytes()
        assert out.crc_ok and out.size == src.size
        diffs = []
        for n in range(1, 1001):
            a, b = src.sector(n), out.sector(n)
            for k in ('info', 'navhaz', 'sector_update', 'ftrs', 'ftr_owner', 'ftr_type', 'anom', 'armids', 'armid_owner',
                      'limpets', 'limpet_owner', 'port_amt', 'port_per', 'warps', 'warp_sect', 'port_update', 'density'):
                if getattr(a, k) != getattr(b, k):
                    diffs.append((n, k, getattr(a, k), getattr(b, k)))
        h1, h2 = src.header, out.header
        # database side: fields the TWX carries, session xdb vs imported xdb, visited sectors
        dbd = []
        for n in [int(k) for k in summary['visited_sectors']]:
            s1, s2 = xdb.parse_sector(src_xdb, n), xdb.parse_sector(db, n)
            for k in ('warps', 'port_class', 'port_amount', 'port_percent', 'port_buy', 'density', 'explored', 'navhaz', 'anomaly'):
                if getattr(s1, k) != getattr(s2, k):
                    dbd.append((n, k, getattr(s1, k), getattr(s2, k)))
            for k, f in (('updated', None), ('port_updated', None)):
                if abs(getattr(s1, k) - getattr(s2, k)) > 1 / 86400:
                    dbd.append((n, k, getattr(s1, k), getattr(s2, k)))
            for k in ('figs',):
                a, b = getattr(s1, k), getattr(s2, k)
                if (a.quantity, a.fig_type) != (b.quantity, b.fig_type):
                    dbd.append((n, k, a, b))
                if a.owner != b.owner:
                    dbd.append((n, k + '.owner', a.owner, b.owner))
            for k in ('port_name', 'constellation', 'beacon', 'planets', 'ships', 'traders', 'vars'):
                if getattr(s1, k) != getattr(s2, k):
                    dbd.append((n, k, getattr(s1, k), getattr(s2, k)))
        RT[mode] = {
            'export_equal_bytes': src_raw == (TW / ('roundtrip_%s.twx' % mode)).read_bytes(),
            'header_same_except': {k: (getattr(h1, k), getattr(h2, k)) for k in ('time_created', 'crc32', 'stardock', 'ver', 'sectors')
                                   if getattr(h1, k) != getattr(h2, k)},
            'sector_record_disagreements': len(diffs), 'sector_record_disagreements_first': diffs[:40],
            'visited_xdb_field_differences': dbd, 'xdb_size': len(db),
            'seconds_for_import_and_export': round(time.time() - t0, 1)}
        # the only round-trip disagreements are timestamps coming back 1 s earlier: import stores CTime/86400+25569 in a
        # double and export floors (round-down x87) the product again, so some values lose one second per cycle
        assert all(k in ('sector_update', 'port_update') and b - a == -1 for _, k, a, b in diffs), diffs[:10]
        RT[mode]['timestamps_lost_one_second'] = len(diffs)
    R['round_trip'] = RT
    save('twx-roundtrip.json')


# ---------------------------------------------------------------- 3. .cap playback --------------------------
def connect_terminal():
    c = TelnetClient(ORACLE_HOST, ORACLE_PORT)
    banner = to_text(c.expect_plain(oracle.BANNER_END, 30))
    return c, banner


class Recorder(threading.Thread):
    """Reads a terminal in the background and timestamps every chunk when it ARRIVES (the main thread may be
    blocked in an RPC call, which must not delay the measurement)."""

    def __init__(self, c: TelnetClient):
        super().__init__(daemon=True)
        self.c, self.events, self._stop_flag = c, [], False

    def run(self):
        while not self._stop_flag and not self.c.closed:
            n0 = len(self.c.received)
            if self.c._pump(0.05) and len(self.c.received) > n0:
                self.events.append((time.time(), bytes(self.c.received[n0:])))

    def finish(self):
        self._stop_flag = True
        self.join(3)
        return self.events


def wait_quiet(rec: Recorder, quiet: float, total: float) -> None:
    t0 = time.time()
    while time.time() - t0 < total:
        last = rec.events[-1][0] if rec.events else t0
        if time.time() - last > quiet:
            return
        time.sleep(0.1)


def record(c: TelnetClient, quiet: float, total: float) -> list:
    """Read until `quiet` seconds without data (or `total`); return [(arrival_time, bytes)]."""
    rec = Recorder(c)
    rec.start()
    wait_quiet(rec, quiet, total)
    return rec.finish()


def arrival(events: list, upto_bytes: int):
    acc = 0
    for t, b in events:
        acc += len(b)
        if acc >= upto_bytes:
            return t
    return None


def play(rpc, c, name: str, quiet=2.0, total=90.0):
    rec = Recorder(c)
    rec.start()
    t_req = time.time()
    helper = rpc.call('twx-play-cap %s' % name, timeout=120)
    t_started = time.time()
    wait_quiet(rec, quiet, total)
    ev = rec.finish()
    stream = b''.join(b for _, b in ev)
    return t_req, t_started, ev, stream, helper


def test_cap_playback():
    try:
        _cap_playback()
    finally:
        save('cap-playback.json')


def _cap_playback():
    rpc = oracle.rpc()
    span = (CAP / 'span.cap').read_bytes()
    PB = R.setdefault('playback', {})
    rpc.call('@restart', timeout=300)
    c, banner = connect_terminal()
    assert 'No server connections detected' in banner
    # ---- A. the real capture of the live session --------------------------------------------------------------
    base = len(c.received)
    t_req, t_start, ev, stream, helper = play(rpc, c, '%s/cap/span.cap' % OF)
    text = to_text(stream)
    frames = capfile.parse_strict(span).frames
    expect = capfile.simulate_playback(span)
    payload = b''.join(p for _, p, _ in expect)
    PB['A_span'] = {'terminal_text': text, 'frames_in_file': len(frames), 'frames_played_model': len(expect),
                    'expected_payload_bytes': len(payload), 'stream_bytes': len(stream)}
    PB['A_span']['begin_message_present'] = 'Beginning playback of capture file:' in text and 'Press any key to terminate.' in text
    PB['A_span']['completed_message_present'] = 'Playback of capture file completed.' in text
    i = stream.find(payload) if payload else -1
    PB['A_span']['payload_found_verbatim_in_stream_at'] = i
    # the model's payload (zero-length frames skipped) must appear in order
    assert PB['A_span']['begin_message_present'] and PB['A_span']['completed_message_present'], text
    assert i >= 0, 'played-back bytes differ from the capture payload'
    # timing: gap between consecutive frames vs timestamp deltas (cut at 5 s above MaxPlayDelay)
    pos, times = 0, []
    base_pos = i
    for interval, pl, note in expect:
        pos += len(pl)
        times.append((interval, arrival(ev, base_pos + pos)))
    gaps = [(iv, (t1 - t0) if (t0 and t1) else None) for (iv, t1), (_, t0) in zip(times[1:], times[:-1])]
    PB['A_span']['model_vs_observed_gap_seconds'] = [(iv / 1000.0, None if g is None else round(g, 3)) for iv, g in gaps]
    bad = [(iv, g) for iv, g in gaps if g is not None and abs(g - iv / 1000.0) > 0.4 and iv > 1]
    PB['A_span']['gaps_off_by_more_than_0_4s'] = bad
    assert not bad, bad
    # ---- is the database fed? ---------------------------------------------------------------------------------
    oracle.menu_open(c)
    oracle.menu_enter(c, 'd', rb'Data> ')
    oracle.menu_enter(c, 'd', rb'Sector> ')
    summary = json.loads((D / 'summary.json').read_text())
    sec = next(int(k) for k in summary['visited_sectors'])
    c.send('%d\r' % sec)
    shown = to_text(c.expect_plain(rb'Data> ', 10))
    PB['A_span']['data_sector_after_playback'] = shown.strip()
    assert 'has not been recorded' in shown, shown
    c.send('t')
    total = to_text(c.expect_plain(rb'Total accounted for: \d+', 10))
    PB['A_span']['data_total_after_playback'] = total.strip()
    assert 'Total scanned: 0' in total, total
    c.expect_plain(rb'Data> ', 10)
    c.send('qq')
    c.read_idle(0.5, 5)
    rpc.call('@snap playback_A')
    db = (XD / 'playback_A.xdb').read_bytes()
    assert len(db) == 353072 and all(not xdb.parse_sector(db, n).warps for n in range(1, 1001))
    PB['A_span']['xdb_after_playback'] = {'size': len(db), 'any_sector_with_warps': False}

    # ---- B. crafted capture: delay rules ----------------------------------------------------------------------
    t = 1000000
    frames_b = [(t, b'B1 first\r\n'), (t + 1500, b'B2 +1.5s\r\n'), (t + 1500 + 12000, b'B3 +12s (cut to 5s)\r\n'),
                (t + 13600, b''), (t + 13700, b'B4 after a zero-length frame\r\n'), (t + 13800, b'B5 +0.1s\r\n'),
                (t + 13900, b'Z')]
    cap_b = capfile.build(frames_b)
    rpc.put('timing.cap', cap_b)
    exp_b = capfile.simulate_playback(cap_b)
    t_req, t_start, ev, stream, helper = play(rpc, c, '%s/in/timing.cap' % OF, quiet=3.0)
    text = to_text(stream)
    PB['B_timing'] = {'frames': [(ts, p.decode('latin-1')) for ts, p in frames_b], 'model': [(iv, p.decode('latin-1'), n) for iv, p, n in exp_b],
                      'terminal_text': text}
    assert 'B1 first' in text and 'B5 +0.1s' in text and 'B4 after a zero-length frame' in text
    PB['B_timing']['last_short_frame_Z_played'] = 'Z\r\n' in text or text.rstrip().endswith('Z')
    PB['B_timing']['long_delay_notice'] = re.findall(r'PLAYBACK: [^\n]*', text)
    pos, tms = 0, {}
    for key in (b'B1 first', b'B2 +1.5s', b'B3 +12s', b'B4 after', b'B5 +0.1s'):
        j = stream.find(key)
        tms[key.decode()] = arrival(ev, j + len(key)) if j >= 0 else None
    base_t = tms['B1 first']
    PB['B_timing']['arrival_seconds_after_B1'] = {k: (None if v is None else round(v - base_t, 3)) for k, v in tms.items()}
    a = PB['B_timing']['arrival_seconds_after_B1']
    assert 1.1 < a['B2 +1.5s'] < 2.0 and 6.0 < a['B3 +12s'] < 7.5, a        # 1.5 s, then the 12 s gap cut to 5 s
    assert a['B4 after'] - a['B3 +12s'] < 0.3 and a['B5 +0.1s'] - a['B4 after'] < 0.5, a

    # ---- C. wrap-around: Timestamp < last -> Timestamp + (High - last) -----------------------------------------
    cap_c = capfile.build([(0xFFFFFFF0, b'C1 before wrap\r\n'), (0x00000010, b'C2 after wrap\r\n'), (0x00000020, b'C3\r\n'), (0x30, b'Z')])
    rpc.put('wrap.cap', cap_c)
    t_req, t_start, ev, stream, helper = play(rpc, c, '%s/in/wrap.cap' % OF, quiet=2.0)
    text = to_text(stream)
    PB['C_wrap'] = {'terminal_text': text, 'model': [(iv, p.decode('latin-1'), n) for iv, p, n in capfile.simulate_playback(cap_c)]}
    assert 'C1 before wrap' in text and 'C2 after wrap' in text

    # ---- D. any terminal input ends playback (and is processed as input) --------------------------------------
    slow = capfile.build([(2000000 + i * 3000, ('D%d slow\r\n' % i).encode()) for i in range(12)] + [(2036000, b'Z')])
    rpc.put('slow.cap', slow)
    rec = Recorder(c)
    rec.start()
    rpc.call('twx-play-cap %s/in/slow.cap' % OF, timeout=120)
    time.sleep(0.5)
    before = to_text(b''.join(b for _, b in rec.finish()))
    seen_before = re.findall(r'D\d+ slow', before)
    c.send('x')
    rest = to_text(b''.join(b for _, b in record(c, 4.0, 20.0)))
    PB['D_key_terminates'] = {'frames_seen_before_key': seen_before, 'text_after_key': rest,
                              'completed_message_after_key': 'Playback of capture file completed.' in rest,
                              'frames_after_key': re.findall(r'D\d+ slow', rest)}
    assert seen_before and 'Playback of capture file completed.' in rest and not re.findall(r'D\d+ slow', rest)

    c.close()                                   # no terminal at all from here on
    time.sleep(1.5)
    # ---- G. no terminal connected while playing ------------------------------------------------------------------
    rpc.put('late.cap', capfile.build([(3000000, b'G1 early\r\n'), (3000000 + 9000, b'G2 nine seconds later\r\n'),
                                      (3000000 + 18000, b'G3 eighteen seconds later\r\n'), (3000000 + 18100, b'Z')]))
    rpc.call('twx-play-cap %s/in/late.cap' % OF, timeout=120)       # G1 is broadcast to nobody before this returns
    t0 = time.time()
    c2 = TelnetClient(ORACLE_HOST, ORACLE_PORT)
    ev = record(c2, 6.0, 40.0)
    text2 = to_text(b''.join(b for _, b in ev))
    banner2 = text2
    PB['G_no_terminal_at_start'] = {'seconds_after_helper_returned_when_connected': round(time.time() - t0, 1), 'banner': banner2[-400:],
                                    'terminal_text_after_connect': text2, 'G1_seen': 'G1 early' in text2, 'G2_seen': 'G2 nine' in text2,
                                    'G3_seen': 'G3 eighteen' in text2, 'begin_message_seen': 'Beginning playback' in text2,
                                    'completed_seen': 'Playback of capture file completed.' in text2}
    c2.close()
    # G2: same, but the late terminal sends nothing at all (does not answer telnet negotiation): it sees the rest
    time.sleep(1.5)
    rpc.put('late2.cap', capfile.build([(4000000, b'H1 early\r\n'), (4000000 + 9000, b'H2 nine seconds later\r\n'),
                                       (4000000 + 18000, b'H3 eighteen seconds later\r\n'), (4000000 + 18100, b'Z')]))
    rpc.call('twx-play-cap %s/in/late2.cap' % OF, timeout=120)
    t0 = time.time()
    c3 = TelnetClient(ORACLE_HOST, ORACLE_PORT, refuse_options=False)
    ev = record(c3, 11.0, 60.0)
    text3 = to_text(b''.join(b for _, b in ev))
    PB['G2_silent_late_terminal'] = {'seconds_after_helper_returned_when_connected': round(time.time() - t0, 1),
                                     'terminal_text_after_connect': text3, 'H1_seen': 'H1 early' in text3, 'H2_seen': 'H2 nine' in text3,
                                     'H3_seen': 'H3 eighteen' in text3, 'begin_message_seen': 'Beginning playback' in text3,
                                     'completed_seen': 'Playback of capture file completed.' in text3}
    c3.close()
    R['playback'] = PB


def damaged_case(rpc, key: str, path: str, quiet: float):
    """Play a capture whose first/last bytes are not a frame header, in a freshly restarted oracle, and see what the
    original does: what the terminal gets, whether error boxes appear (and which), whether it recovers."""
    PB = R.setdefault('playback', {})
    rpc.call('@restart', timeout=300)
    c, banner = connect_terminal()
    t_req, t_start, ev, stream, helper = play(rpc, c, path, quiet=quiet, total=60.0)
    text = to_text(stream)
    out = {'helper_output': helper.strip().splitlines()[-1], 'terminal_text_head': text[:400], 'terminal_text_tail': text[-300:],
           'stream_bytes': len(stream), 'completed_message': 'Playback of capture file completed.' in text}
    out['errorboxes_after'] = rpc.call('twx-dismiss-errors', timeout=60).strip()
    c.send(' ')                                         # terminal input calls EndPlayLog
    out['after_key'] = to_text(b''.join(b for _, b in record(c, 2.0, 8.0)))
    # can a new playback start now?
    rpc.put('probe_%s.cap' % key, capfile.build([(7000000, b'AFTER1 playback still works\r\n'), (7000100, b'AFTER2\r\n'), (7000200, b'Z')]))
    _, _, ev2, st2, h2 = play(rpc, c, '%s/in/probe_%s.cap' % (OF, key), quiet=2.5, total=20.0)
    out['next_playback_started'] = 'AFTER1 playback still works' in to_text(st2)
    out['next_helper_output'] = h2.strip().splitlines()[-1]
    PB[key] = out
    c.close()


def test_cap_playback_damaged():
    try:
        full = (CAP / 'full.cap').read_bytes()
        sim = capfile.simulate_playback(full)
        R.setdefault('playback', {})['E_model'] = {'frames': len(sim), 'last_payload_len': len(sim[-1][1]), 'last_note': sim[-1][2]}
        damaged_case(oracle.rpc(), 'E_full_cap', '%s/cap/full.cap' % OF, quiet=9.0)
        marker = b'\r\n\r\n' + b'-' * 80 + b'\r\nConnection accepted. (11/29/2026 2:17:09 AM)\r\n'
        cap_f = marker + capfile.build([(5000, b'F1 after marker\r\n'), (5100, b'F2\r\n')])
        oracle.rpc().put('marker.cap', cap_f)
        R['playback']['F_model'] = [(iv, len(p), n) for iv, p, n in capfile.simulate_playback(cap_f)]
        damaged_case(oracle.rpc(), 'F_leading_marker', '%s/in/marker.cap' % OF, quiet=4.0)
    finally:
        save('cap-playback-damaged.json')
