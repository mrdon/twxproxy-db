"""Check the files the original wrote during test_oracle.py against docs/file-formats.md (sections 1, 6, 7, 9).

Reads /oracle-out/oracle-files/{xdb,twx}/* (the oracle's volume, read-only in the runner) and
summary.json from test_oracle.py. Findings for the V-items are recorded in
test-results/phase0/oracle/xdb-findings.json and vitems.json (what was observed, per item).
"""
from __future__ import annotations

import json
import struct

import pytest

import oracle
import twxexport
import xdb

D = oracle.artifact_dir()
XD = oracle.OFILES / 'xdb'
TW = oracle.OFILES / 'twx'
F: dict = {}          # findings
V: dict = {}          # V-item -> {'status': 'confirmed'|'corrected'|'open', 'evidence': str}


def vitem(key: str, status: str, evidence: str) -> None:
    V[key] = {'status': status, 'evidence': evidence}


@pytest.fixture(scope='module')
def summary():
    return json.loads((D / 'summary.json').read_text())


def load(name: str) -> bytes:
    p = XD / (name + '.xdb')
    if not p.exists():
        pytest.fail('%s missing: run through oracle_flow.sh (make test-oracle)' % p)
    return p.read_bytes()


def expected_twx(blob: bytes, n: int) -> dict:
    """What TWXExport.ExportTWXFile writes for sector n of this database (derived from the Pascal source)."""
    s = xdb.parse_sector(blob, n)
    raw = s.raw
    warps = struct.unpack_from('<6H', raw, 0)
    cls = s.port_class
    if s.explored != 3 and cls == 0:
        info = 11
    elif s.port_dead:
        info = 12
    elif s.port_name == '':
        info = 10
    else:
        info = cls
    q = s.figs.quantity
    ft = {0: 1, 1: 3, 2: 2, 3: 0}.get(s.figs.fig_type, 0)
    r = dict(
        info=info, navhaz=struct.unpack_from('<b', raw, 80)[0],
        sector_update=0 if s.updated == 0 else twxexport.to_unix(s.updated),
        ftrs=q, ftr_owner=-1, ftr_type=-1 if q == 0 else ft,
        anom=-1 if s.density == -1 else (1 if s.anomaly else 0),
        armids=s.armid.quantity, armid_owner=-1, limpets=s.limpet.quantity, limpet_owner=-1,
        warps=-1 if s.warp_count == 0 else s.warp_count, warp_sect=tuple(warps), density=s.density)
    if cls == 0:
        r.update(port_amt=(-1, -1, -1), port_per=(-1, -1, -1), port_update=0)
    else:
        r.update(port_amt=tuple(s.port_amount), port_per=tuple(s.port_percent),
                 port_update=0 if s.port_updated == 0 else twxexport.to_unix(s.port_updated))
    return r


def compare_twx_xdb(blob: bytes, e: twxexport.Export) -> list:
    """Every disagreement between a .TWX and the .xdb it was exported from: (sector, field, twx, expected)."""
    out = []
    for n in range(1, e.header.sectors + 1):
        got, exp = e.sector(n), expected_twx(blob, n)
        for k, want in exp.items():
            have = getattr(got, k)
            if have != want:
                out.append((n, k, have, want))
    return out


def test_xdb_header_and_layout(summary):
    blob = load('final')
    F['final_size'] = len(blob)
    h = xdb.parse_header(blob)
    F['header'] = {k: v for k, v in h.__dict__.items() if k != 'raw'}
    assert h.program == 'TWX DATABASE' and blob[0] == 12 and blob[1:13] == b'TWX DATABASE'
    assert h.version == 9, 'V8: Version byte %d' % h.version
    assert h.sectors == 1000 and h.address in ('twgs', 'twgs-tap')
    assert h.server_port == 23 and h.listen_port == 2300, (h.server_port, h.listen_port)
    vitem('V8', 'confirmed', 'byte 13 = 9; ProgramName length byte 12 + "TWX DATABASE"')
    # V2: offsets of every header field that Setup/Process wrote
    assert blob[22] == len(h.address) and blob[104:108] == struct.pack('<HH', 23, 2300)
    F['V2_header_bytes'] = {'0..13': blob[0:14].hex(), '22..40': blob[22:40].hex(), '104..108': blob[104:108].hex(),
                            '108..120 LoginScript': blob[108:120].hex(), '446 Game': blob[446], '700..720': blob[700:720].hex()}
    assert h.login_script == 'Login.ts' and blob[108] == 8
    # StarDock was set by the import of crafted class-9 sector 900, which also rewrote the header (WriteHeader)
    assert h.stardock == 900, h.stardock
    assert h.last_port_cim > 40000, 'LastPortCIM @712 should hold the CIM time (set in memory by the CIM report, written by WriteHeader)'
    F['V2_last_port_cim'] = {'@712': h.last_port_cim, 'bytes_704_720': blob[704:720].hex(), 'bytes@707..711': blob[707:712].hex()}
    vitem('V2', 'confirmed',
          'size/offsets: Address@22 (len byte 4 "twgs"), ports 0x0017/0x090C at 104/106, LoginScript "Login.ts" at 108, '
          'Game byte @446 = 0x%02x, StarDock@16 = 900, LastPortCIM @712 = %r (a CIM report ran 0.0 before: only persisted by '
          'the next WriteHeader, here triggered by SaveSector seeing class 9); bytes 707..711 = %s'
          % (blob[446], h.last_port_cim, blob[707:712].hex()))
    # V1/V5: size and tiling
    recs, end = xdb.walk_dynamic(blob, h.sectors)
    assert xdb.dynamic_start(h.sectors) == 720 + 1001 * 352 == 353072
    assert end == len(blob), 'V5: dynamic records end at %d but file is %d bytes' % (end, len(blob))
    assert all(r.size in (132, 48, 56) for r in recs) and all(r.in_use in (0, 1) for r in recs)
    F['dynamic_records'] = [(r.offset, r.size, r.in_use, r.next) for r in recs]
    assert recs[0].offset == 353072
    vitem('V1', 'confirmed', 'fresh database = 353,072 bytes (720 + 1001*352); first dynamic record at 353072; checked again '
          'by tests/t2 against a port-created file')
    vitem('V5', 'confirmed', 'dynamic area walked with Size/InUse/Next: sizes seen %s; pos += Size+7 lands exactly on EOF (%d)'
          % (sorted({r.size for r in recs}), end))
    # V3: untouched sector
    visited = {int(k): v for k, v in summary['visited_sectors'].items()}
    untouched = next(n for n in range(1, 900) if n not in visited and not any(n in w for w in visited.values()))
    o = xdb.sector_offset(untouched)
    assert blob[o + 324:o + 328] == b'\xff\xff\xff\xff' and blob[o:o + 12] == bytes(12)
    F['V3_untouched_sector'] = untouched
    s0 = xdb.parse_sector(blob, 0)
    assert s0.warps == [] and s0.density == -1


def test_visited_and_planets(summary):
    blob = load('pre_export')
    visited = {int(k): v for k, v in summary['visited_sectors'].items()}
    for sec, warps in visited.items():
        s = xdb.parse_sector(blob, sec)
        assert s.warps == warps and s.warp_count == len(warps), (sec, s.warps, warps)
        assert s.updated > 0 and s.explored != 0
    F['visited_decoded'] = {str(k): {a: b for a, b in xdb.parse_sector(blob, k).__dict__.items() if a != 'raw'} for k in visited}
    # V6: planet list head/envelope offsets, planet name layout
    recs, _ = xdb.walk_dynamic(blob, 1000)
    starts = {r.offset: r for r in recs}
    home = summary['start_sector']
    sc = xdb.parse_sector(blob, home)
    assert sc.planets in starts, 'Planets=%d is not an envelope start' % sc.planets
    rec = starts[sc.planets]
    assert rec.size == 48 and rec.in_use == 1
    chain = xdb.follow_chain(blob, sc.planets)
    names = [xdb.pstring(r.payload, 0, 40) for r in chain]
    F['planets_home_sector'] = names
    assert names == ['(M) Testhome'] or any('Testhome' in n for n in names), names
    for fld in ('ships', 'traders', 'planets', 'vars'):
        for sec in visited:
            off = getattr(xdb.parse_sector(blob, sec), fld)
            assert off == 0 or off in starts, (sec, fld, off)
    vitem('V6', 'confirmed',
          'Sector.Planets @340 = %d = envelope start of the 48-byte planet record (Size=48, InUse=1, Next=0), payload name '
          '"%s" (the class letter is part of the stored name); a second planet could not be created in this game, so the '
          'Next chain order of planets/ships/traders remains unseen; sector-var chain checked below' % (sc.planets, names[0]))


def test_ports_and_fighters(summary):
    blob = load('pre_export')
    ports = summary['port_sectors']
    assert ports, 'the walk did not find a port sector'
    for k in ports:
        pk = xdb.parse_sector(blob, k)
        assert pk.port_name and 1 <= pk.port_class <= 9 and pk.port_updated > 40000
        assert any(pk.port_amount), pk
        o = xdb.sector_offset(k)
        assert blob[o + 59] == pk.port_class
        assert struct.unpack_from('<3H', blob, o + 66) == tuple(pk.port_amount)
        F.setdefault('ports', {})[str(k)] = {a: b for a, b in pk.__dict__.items() if a in
                                               ('port_name', 'port_class', 'port_updated', 'port_amount', 'port_percent', 'port_buy')}
    # fighters deployed with F: Quantity@84 Owner@88 FigType@129
    fs = xdb.parse_sector(blob, summary['fighter_sector'])
    o = xdb.sector_offset(fs.index)
    assert struct.unpack_from('<i', blob, o + 84)[0] == 1 and blob[o + 88] == len('yours') and blob[o + 89:o + 94] == b'yours'
    assert blob[o + 129] == 1           # ftDefensive
    F['figs'] = {'sector': fs.index, 'quantity': fs.figs.quantity, 'owner': fs.figs.owner, 'fig_type': fs.figs.fig_type,
                 'bytes@84..132': blob[o + 84:o + 132].hex()}
    vitem('V3', 'confirmed',
          'port sector %s: ClassIndex@59 = %d, ProductAmount words @66 = %s, port UpDate double @72 > 40000, Name pstring @16 = %r; '
          'untouched sector: Density -1 (FF FF FF FF) @324 and bytes 0..11 zero; BuyProduct@60..62 = %s, ProductPercent@63..65 = %s'
          % (ports[0], xdb.parse_sector(blob, ports[0]).port_class, xdb.parse_sector(blob, ports[0]).port_amount,
             xdb.parse_sector(blob, ports[0]).port_name, xdb.parse_sector(blob, ports[0]).port_buy,
             xdb.parse_sector(blob, ports[0]).port_percent))
    vitem('V4a', 'confirmed',
          'fighters (real game): Quantity i32 @84 = 1, Owner length byte @88 = 5 "yours", FigType @129 = 1 (ftDefensive); '
          'TSpaceObject is 48 bytes (next object, Mines_Armid, starts at 132)')


def test_twx_header_and_sectors_match_xdb(summary):
    for name, twx in (('pre_export', 'session'), ('final', 'final')):
        raw = (TW / (twx + '.twx')).read_bytes()
        e = twxexport.parse(raw)           # raises on size / id problems
        assert e.size == 256 + 96 * 1000 and e.crc_ok, 'V16: CRC/size'
        blob = load(name)
        diffs = compare_twx_xdb(blob, e)
        F['twx_vs_xdb_' + twx] = {'size': e.size, 'crc_stored': e.header.crc32, 'crc_computed_with_zero': e.crc_computed,
                                  'header': {k: v for k, v in e.header.__dict__.items() if k != 'reserved'},
                                  'disagreements': diffs[:50], 'n_disagreements': len(diffs)}
        assert e.header.ver == 1 and e.header.sectors == 1000
        assert e.header.cls0port_sol == e.header.cls0port_alpha == e.header.cls0port_rylos == -1
        assert e.header.reserved == bytes(220)
        assert e.header.stardock == xdb.parse_header(blob).stardock
        assert not diffs, 'TWX vs xdb disagreements: %r' % diffs[:10]
        # time_created is "now" at export: within the test's session
        assert 1.7e9 < e.header.time_created < 2.1e9
    vitem('V16', 'confirmed',
          'size 256+96*1000 = 96,256 bytes; crc32@32 (LE) makes the XOR of all LE words 0; all 1000 sector records equal what '
          'TWXExport.pas derives from the same-moment .xdb snapshot (info/navhaz/update/ftrs/ftr_type/anom/mines/port_amt/'
          'port_per/warps/warp_sect/port_update/density); header: TWEX, ver 1, cls0 ports -1, reserved zero')


def test_sector_vars_and_free_records(summary):
    sec = summary['probe_sector']
    snaps = {i: load('probe_%d' % i) for i in (1, 2, 3, 4, 5, 6)}
    snaps['5b'] = load('probe_5b')

    def chain(b):
        return [(n, v, r.offset, r.in_use) for n, v, r in xdb.sector_var_chain(b, sec)]
    c1 = chain(snaps[1])
    assert [x[0] for x in c1] == ['P_ONE', 'P_TWO', 'P_THREE'] and all(x[3] == 1 for x in c1)
    base = xdb.parse_sector(snaps[1], sec).vars
    r_one, r_two, r_three = (x[2] for x in c1)
    assert base == r_one
    # V6: Vars -> record -> payload NextVar (offset 52) = envelope offset of the next var
    p = xdb.walk_dynamic(snaps[1], 1000)[0]
    byoff = {r.offset: r for r in p}
    assert struct.unpack_from('<i', byoff[r_one].payload, 52)[0] == r_two and struct.unpack_from('<i', byoff[r_two].payload, 52)[0] == r_three
    assert byoff[r_one].next == 0 and all(r.next == 0 for r in p), 'envelope Next of var records is always 0'
    assert byoff[r_one].size == 56 and byoff[r_two].offset - byoff[r_one].offset == 63
    vitem('V6b', 'confirmed',
          'after setSectorParameter x3: Sector.Vars=%d (first var envelope); payload NextVar @52 of each record = envelope offset '
          'of the next (%d -> %d -> %d -> 0); envelope Next = 0 for all; each 63 bytes apart (7 + 56); VarName string[10] @0, '
          'Value string[40] @11' % (base, r_one, r_two, r_three))
    # stage 2: delete a middle var
    c2 = chain(snaps[2])
    assert [x[0] for x in c2] == ['P_ONE', 'P_THREE']
    rs2 = {r.offset: r for r in xdb.walk_dynamic(snaps[2], 1000)[0]}
    assert rs2[r_two].in_use == 0, 'a deleted middle var is flagged InUse=0'
    assert len(snaps[2]) == len(snaps[1])
    # stage 3: new var of the same size must NOT reuse the freed slot (DeleteSectorVar never adds to the free cache)
    rs3 = {r.offset: r for r in xdb.walk_dynamic(snaps[3], 1000)[0]}
    c3 = chain(snaps[3])
    assert [x[0] for x in c3] == ['P_ONE', 'P_THREE', 'P_FOUR']
    p_four = c3[-1][2]
    appended = p_four == len(snaps[2])
    # stage 4: delete head
    c4 = chain(snaps[4])
    assert [x[0] for x in c4] == ['P_THREE', 'P_FOUR']
    rs4 = {r.offset: r for r in xdb.walk_dynamic(snaps[4], 1000)[0]}
    head_still_in_use = rs4[r_one].in_use
    assert xdb.parse_sector(snaps[4], sec).vars == r_three
    # stage 5: append after a head delete grows the file
    c5 = chain(snaps[5])
    assert [x[0] for x in c5] == ['P_THREE', 'P_FOUR', 'P_FIVE'] and len(snaps[5]) == len(snaps[4]) + 63
    # reopen (import) rebuilds the free-record cache; stage 6 then reuses the freed slot
    c6 = chain(snaps[6])
    assert [x[0] for x in c6] == ['P_THREE', 'P_FOUR', 'P_FIVE', 'ABCDEFGHIJ']
    reused = c6[-1][2] == r_two and len(snaps[6]) == len(snaps[5])
    F['probe'] = {'sector': sec, 'file_sizes': {k: len(v) for k, v in snaps.items()}, 'chains': {str(k): chain(v) for k, v in snaps.items()},
                  'freed_middle_record': r_two, 'p_four_at': p_four, 'p_four_appended_at_eof_not_reusing_freed': appended,
                  'head_deleted_record_in_use': head_still_in_use, 'stage6_reused_freed_slot_after_reopen': reused}
    assert appended, 'stage 3: P_FOUR landed at %d, EOF was %d (freed slot %d)' % (p_four, len(snaps[2]), r_two)
    assert head_still_in_use == 1
    assert reused, 'stage 6: ABCDEFGHIJ at %d; freed slot %d; sizes %d/%d' % (c6[-1][2], r_two, len(snaps[5]), len(snaps[6]))
    assert c6[1][1] == 'four' and c6[0][1] == 'THREE-UPDATED'
    assert c6[-1][1] == '1234567890123456789012345678901234567890'
    vitem('V19', 'confirmed', 'deleting the head var (P_ONE) left its record at %d with InUse=1 and only rewrote Sector.Vars (%d -> %d)'
          % (r_one, r_one, r_three))
    vitem('V7', 'corrected',
          'a freed var record (InUse=0 at %d after deleting the MIDDLE var) is NOT reused by the next same-size insert while the '
          'database stays open (P_FOUR was appended at EOF %d, file grew 63 bytes): DeleteSectorVar writes InUse=0 directly and '
          'never adds the slot to the free-record cache. After the database was closed and reopened (the tray Import TWX does that) '
          'CacheEmptyRecords rebuilt the cache and the next same-size insert (ABCDEFGHIJ) took exactly the freed slot %d, file size '
          'unchanged. Reuse by PurgeRecordList (ship/trader/planet list rewrites) could not be provoked: no ships/traders and a '
          'single planet in this game.' % (r_two, len(snaps[2]), r_two))
    vitem('V6c', 'confirmed', 'in-place value update (P_THREE) rewrote the same record; a 10-char name and a 40-char value are stored whole '
          '(VarName pstring length 10, Value length 40)')


def test_cfg_file(summary):
    cfg = (XD / 'final.cfg').read_bytes()
    F['V18_final_cfg'] = cfg.decode('latin-1')
    assert cfg.startswith(b'[Variables]\r\n') and b'$PROBE_NOTE=stage one\r\n' in cfg and cfg.endswith(b'\r\n'), cfg
    assert f"$SEC={summary['probe_sector']}\r\n".encode() in cfg
    vitem('V18', 'confirmed', 'data\\test.cfg: "[Variables]\\r\\n$PROBE_NOTE=stage one\\r\\n$SEC=%s\\r\\n" (46 bytes): CRLF, '
          'no quoting, no blank line, no trailing blank; section header first; key = variable name with the $ kept'
          % summary['probe_sector'])


def test_crafted_import_into_xdb(summary):
    """The crafted .TWX imported mid-session (keep-recent) decoded straight from the .xdb: pins ImportTWXFile."""
    blob = load('final')
    t0 = 2000000000
    sec = lambda n: xdb.parse_sector(blob, n)          # noqa: E731
    exp_buy = {1: (1, 1, 0), 2: (1, 0, 1), 3: (0, 1, 1), 4: (0, 0, 1), 5: (0, 1, 0), 6: (1, 0, 0), 7: (0, 0, 0), 8: (1, 1, 1)}
    got = {}
    s900 = sec(900)
    got['900'] = {'class': s900.port_class, 'name': s900.port_name, 'buy': s900.port_buy, 'amt': s900.port_amount,
                  'pct': s900.port_percent, 'explored': s900.explored, 'constellation': s900.constellation.encode('latin-1').hex(),
                  'figs_owner': s900.figs.owner, 'updated': s900.updated, 'navhaz': s900.navhaz, 'density': s900.density}
    assert xdb.parse_header(blob).stardock == 900
    assert s900.port_class == 9 and s900.port_name == '???' and s900.port_buy == (1, 1, 1)
    assert s900.port_amount == (5000, 6000, 7000) and s900.port_percent == (50, 60, 70)
    assert s900.explored == 3 and s900.figs.owner == 'Unknown' and s900.beacon == ''
    assert abs(s900.updated - twxexport.from_unix(t0)) < 1e-6 and abs(s900.port_updated - twxexport.from_unix(t0)) < 1e-6
    assert s900.navhaz == 3 and s900.density == 100 and s900.anomaly == 0 and s900.warps == [899, 901]
    assert s900.constellation.startswith('???') and s900.constellation.endswith(' (data import only)')
    for cls, buy in exp_buy.items():
        s = sec(900 + cls)
        got[str(900 + cls)] = {'class': s.port_class, 'buy': s.port_buy, 'amt': s.port_amount, 'pct': s.port_percent}
        assert s.port_class == cls and s.port_buy == buy and s.port_amount == (100 * cls, 200 * cls, 300 * cls) \
            and s.port_percent == (cls, 2 * cls, 3 * cls) and s.port_name == '???', (cls, s)
    assert sec(909).port_dead == 1 and sec(909).port_name == '' and sec(909).port_class == 0
    s = sec(910)
    got['910'] = [s.figs, s.armid, s.limpet, s.navhaz, s.density, s.anomaly]
    assert (s.figs.quantity, s.figs.fig_type, s.figs.owner) == (7, 0, 'Unknown')        # Toll=1 in file -> ftToll=0
    assert (s.armid.quantity, s.armid.owner) == (5, 'Unknown') and (s.limpet.quantity, s.limpet.owner) == (9, 'Unknown')
    assert s.navhaz == 25 and s.density == 300 and s.anomaly == 1
    s = sec(911)
    got['911'] = [s.figs, s.armid, s.limpet]
    assert (s.figs.quantity, s.figs.fig_type) == (11, 2)                                   # Offensive
    F['V17_armids_ffff'] = {'armid_quantity': s.armid.quantity, 'limpets_300': s.limpet.quantity}
    s = sec(912)
    got['912'] = [s.figs, s.armid, s.limpet]
    assert (s.figs.quantity, s.figs.fig_type) == (12, 1) and (s.armid.quantity, s.limpet.quantity) == (256, 255)
    assert sec(913).figs.fig_type == 3 and sec(913).figs.quantity == 5                      # file 0 (mercenary) -> ftNone
    assert sec(914).figs.fig_type == 3 and sec(914).figs.quantity == 0
    assert sec(915).explored == 2 and sec(915).density == 500                               # density known -> etDensity
    assert sec(916).explored == 1                                                           # warps known -> etCalc
    assert sec(917).port_class == 3 and sec(917).explored == 3
    # UNSORTED warps in the file: ImportTWXFile's insertion path indexes S.Warp[0] (out of range) and loses warps.
    # Observed (not asserted: it reads stack memory): 916 file (7,3) -> warps []; Warp[2]=7; 917 file (10,5,800) -> [5, 800]
    F['import_unsorted_warps'] = {'916_file_7_3': [sec(916).warps, sec(916).raw[0:12].hex()],
                                  '917_file_10_5_800': [sec(917).warps, sec(917).raw[0:12].hex()]}
    F['crafted_import_decoded'] = {k: (v if not isinstance(v, list) else [str(x) for x in v]) for k, v in got.items()}
    # V17: the 16-bit armids/limpets "-1" sentinel
    vitem('V4b', 'confirmed',
          'TSpaceObject offsets from imported data: Mines_Armid Quantity @132 (sector 910: 5), Owner pstring @136 ("Unknown"), '
          'Mines_Limpet @180 (9), Figs @84 (7) with FigType @129 (file Toll=1 -> ftToll 0, Offensive 2 -> 2, Defensive 3 -> 1, '
          'Mercenary 0 and anything else -> ftNone 3); real-game fighters seen in V4a')
    q = sec(911).armid.quantity
    vitem('V17', 'confirmed' if q == 0 else 'corrected',
          'file armids = FFFF (-1) imports as Mines_Armid.Quantity = %d (limpets=300 -> %d); 256/255 -> 256/255 (BE 16-bit read '
          'correctly via ntohs). The ntohl-on-16-bit sentinel test therefore %s'
          % (sec(911).armid.quantity, sec(911).limpet.quantity,
             'behaves as intended (-1 -> 0)' if q == 0 else 'does NOT map -1 to 0'))


def teardown_module(module):
    (D / 'xdb-findings.json').write_text(json.dumps(F, indent=2, default=str) + '\n')
    (D / 'vitems.json').write_text(json.dumps(V, indent=2, default=str) + '\n')
