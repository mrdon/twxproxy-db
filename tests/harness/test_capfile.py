"""Offline tests for capfile.py and twxexport.py (no Docker needed): pytest tests/harness/test_capfile.py"""
import struct

import capfile
import twxexport


def test_build_parse_roundtrip():
    frames = [(1000, b'abc'), (1500, b'\x1b[1mhi\r\n'), (0xFFFFFFF0, b'x' * 300)]
    data = capfile.build(frames)
    p = capfile.parse_strict(data)
    assert p.tiles and [(f.timestamp, f.payload) for f in p.frames] == frames
    assert p.frames[2].offset == (6 + 3) + (6 + 8)


def test_markers_are_recognised_but_strict_parse_chokes():
    pre = b'\r\n\r\n' + b'-' * 80 + b'\r\nConnection accepted. (11/29/2026 2:17:09 AM)\r\n'
    post = b'\r\nConnection lost. (11/29/2026 2:20:00 AM)'
    data = pre + capfile.build([(5, b'Hello')]) + post
    p = capfile.parse(data)
    assert p.tiles
    assert [r.kind for r in p.raw_texts] == ['connection_accepted', 'connection_lost']
    assert p.payload() == b'Hello'
    assert not capfile.parse_strict(data).tiles


def test_overrun_is_reported_as_trailing():
    data = capfile.build([(1, b'ok')]) + struct.pack('<IH', 2, 100) + b'short'
    p = capfile.parse(data)
    assert len(p.frames) == 1 and not p.tiles and p.trailing.startswith(b'\x02\0\0\0')


def test_play_delay_rules():
    assert capfile.play_delay_ms(0, 5) == (1, False)
    assert capfile.play_delay_ms(7, 7) == (1, False)
    assert capfile.play_delay_ms(100, 350) == (250, False)
    assert capfile.play_delay_ms(100, 100 + 10001) == (5000, True)
    assert capfile.play_delay_ms(100, 100 + 10000) == (10000, False)          # not cut: only > MaxPlayDelay
    assert capfile.play_delay_ms(0xFFFFFF00, 0x10) == (0x10 + 0xFF, False)    # wrap: ts + (High - last)


def test_simulate_last_short_frame_never_plays_and_dud_forces_1ms():
    data = capfile.build([(10, b'AAAA'), (2010, b''), (4010, b'BB'), (6010, b'C')])
    sim = capfile.simulate_playback(data)
    assert [p for _, p, _ in sim] == [b'AAAA', b'BB']       # 'C' (7 bytes total, final) never plays
    assert sim[0][0] == 1 and sim[1][0] == 1 and 'after-dud' in sim[1][2]


def test_twx_build_parse_and_crc():
    recs = {5: dict(info=3, sector_update=1700000000, warps=2, warp_sect=(4, 9), port_amt=(10, 20, 30),
                    port_per=(1, 2, 3), density=100, anom=0, armids=-1, ftrs=7, ftr_type=3)}
    raw = twxexport.build(10, recs, time_created=1700000001)
    e = twxexport.parse(raw)
    assert e.size == 256 + 96 * 10 and e.crc_ok and e.header.sectors == 10
    s = e.sector(5)
    assert (s.info, s.warp_list, s.port_amt, s.port_per, s.armids, s.ftrs, s.ftr_type) == \
        (3, [4, 9], (10, 20, 30), (1, 2, 3), -1, 7, 3)
    assert e.sector(1).info == 11 and e.sector(1).warps == -1
    bad = bytearray(raw); bad[300] ^= 1
    assert not twxexport.parse(bytes(bad)).crc_ok


def test_twx_time_conversion():
    assert twxexport.to_unix(25569.5) == 43200
    # the original's Round runs with the x87 round-down control word: 1.5 -> 1, 1.99 -> 1 (observed, test_oracle_xdb)
    assert twxexport.to_unix(25569.0 + 1.5 / 86400) == 1
    assert twxexport.to_unix(25569.0 + 1.99 / 86400) == 1
