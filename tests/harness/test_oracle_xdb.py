"""Validate the oracle-written .xdb that `make test-oracle` copied out (see Makefile).

Reads test-results/phase0/oracle/xdb/data/test.xdb and summary.json from the
preceding test_oracle.py run. Findings about docs/file-formats.md section 9
(V-items) are recorded in test-results/phase0/oracle/xdb-findings.json.
"""
from __future__ import annotations

import json
import struct

import pytest

import oracle
import xdb

D = oracle.artifact_dir()
XDB = D / 'xdb' / 'data' / 'test.xdb'


@pytest.fixture(scope='module')
def blob():
    if not XDB.exists():
        pytest.fail('%s missing: run `make test-oracle` (it copies the oracle data out after the session)' % XDB)
    return XDB.read_bytes()


@pytest.fixture(scope='module')
def summary():
    return json.loads((D / 'summary.json').read_text())


def test_xdb(blob, summary):
    F = {}   # findings for the report

    h = xdb.parse_header(blob)
    F['header'] = {k: v for k, v in h.__dict__.items() if k != 'raw'}
    # V8 / V2
    assert h.program == 'TWX DATABASE' and blob[0] == 12 and blob[1:13] == b'TWX DATABASE'
    assert h.version == 9, 'V8: Version byte %d' % h.version
    assert h.sectors == 1000
    assert h.address == 'twgs', h.address
    assert h.server_port == 23 and h.listen_port == 2300, (h.server_port, h.listen_port)
    F['V2_offsets_ok'] = {'server_port@104': h.server_port, 'listen_port@106': h.listen_port, 'address@22': h.address}

    # V1/V5: size == 720 + (N+1)*352 + dynamic area, records tile the file exactly
    recs, end = xdb.walk_dynamic(blob, h.sectors)
    base = xdb.dynamic_start(h.sectors)
    assert base == 720 + 1001 * 352 == 353072
    assert end == len(blob), 'V5: dynamic records end at %d but file is %d bytes' % (end, len(blob))
    assert all(r.size in (132, 48, 56) for r in recs), {r.size for r in recs}
    assert all(r.in_use in (0, 1) for r in recs)
    F['file_size'] = len(blob)
    F['dynamic_records'] = [(r.offset, r.size, r.in_use, r.next) for r in recs]

    # visited sectors must have warp data; sector 0 slot untouched; untouched sectors null
    visited = {int(k): v for k, v in summary['visited_sectors'].items()}
    for sec, warps in visited.items():
        s = xdb.parse_sector(blob, sec)
        assert s.warps == warps, 'sector %d: game said %r, xdb has %r' % (sec, warps, s.warps)
        assert s.warp_count == len(warps), (sec, s.warp_count)
        assert s.updated > 0, 'sector %d UpDate not set' % sec
        assert s.explored != 0, 'sector %d Explored=%d' % (sec, s.explored)
    F['visited_sectors'] = {str(k): vars_ for k, vars_ in visited.items()}
    F['visited_decoded'] = {str(k): {a: b for a, b in xdb.parse_sector(blob, k).__dict__.items() if a != 'raw'} for k in visited}
    s0 = xdb.parse_sector(blob, 0)
    assert s0.warps == [] and s0.density == -1, 'sector 0 slot should be NULLSector'
    # V3: Density = -1 in an untouched sector, at +324
    untouched = next(n for n in range(1, 1001) if n not in visited and not any(n in w for w in visited.values()))
    o = xdb.sector_offset(untouched)
    assert blob[o + 324:o + 328] == b'\xff\xff\xff\xff', 'V3: untouched sector density bytes'
    assert blob[o:o + 12] == bytes(12)
    F['V3_untouched_sector_density_ok'] = untouched

    # V6: Planets/Ships/Traders/Vars hold envelope offsets of walked records
    starts = {r.offset: r for r in recs}
    planet_names = []
    for sec in visited:
        sc = xdb.parse_sector(blob, sec)
        for field_ in ('ships', 'traders', 'planets', 'vars'):
            off = getattr(sc, field_)
            if off:
                assert off in starts, 'V6: sector %d %s=%d is not an envelope start' % (sec, field_, off)
        if sc.planets:
            rec = starts[sc.planets]
            assert rec.size == 48 and rec.in_use == 1, rec
            planet_names.append(xdb.pstring(rec.payload, 0, 40))
    F['V6_planet_names'] = planet_names
    assert any('Testhome' in n for n in planet_names), planet_names

    # V18: script variable file written by the shipped script's saveVar
    cfg = (XDB.parent / 'test.cfg').read_bytes()
    F['V18_test_cfg'] = cfg.decode('latin-1')
    assert cfg.startswith(b'[Variables]\r\n$ZTMMIN='), cfg

    # V3 port fields in a visited sector with a port
    ports = [k for k in visited if xdb.parse_sector(blob, k).port_name]
    for k in ports:
        pk = xdb.parse_sector(blob, k)
        assert 0 <= pk.port_class <= 9, pk
        # a sector display alone leaves port UpDate/amounts at 0; a CR report fills them
        if k == summary.get('port_report_sector'):
            assert pk.port_updated > 40000 and any(pk.port_amount), pk
    F['ports'] = {str(k): {a: b for a, b in xdb.parse_sector(blob, k).__dict__.items() if a in
                           ('port_name', 'port_class', 'port_updated', 'port_amount')} for k in ports}

    # V2: LastPortCIM at 712 (a double) vs 707. Only meaningful after a CIM report.
    F['V2_last_port_cim'] = {'@712': struct.unpack_from('<d', blob, 712)[0], 'bytes_707_715': blob[707:715].hex()}

    (D / 'xdb-findings.json').write_text(json.dumps(F, indent=2, default=str) + '\n')
