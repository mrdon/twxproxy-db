#!/usr/bin/env python3
"""Canonical JSON dump of a TWX 2.7 .xdb (v9), independent of the port (stdlib only).

Builds on tests/harness/xdb.py (layout constants, dynamic-area walk) without changing it, and
reproduces what apps/twxdump/twxdump.lpr prints through the port's Database unit. The canonical
form is defined in tests/t2/README.md:

  json.dumps(obj, ensure_ascii=True, separators=(',', ':')) + '\\n'
  strings  = the ShortString's bytes (length byte as stored, no clamping), decoded latin-1
  TDateTime = 16 lowercase hex digits of the IEEE-754 bits ("0000000000000000" = never)
  booleans/enums = the raw stored byte
"""
import json
import os
import struct
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'harness'))
import xdb  # noqa: E402  (tests/harness/xdb.py)


def sstr(b, off):
    """Delphi ShortString -> AnsiString: as many bytes as the length byte says."""
    n = b[off]
    return b[off + 1:off + 1 + n].decode('latin-1')


def u16(b, o):
    return struct.unpack_from('<H', b, o)[0]


def i32(b, o):
    return struct.unpack_from('<i', b, o)[0]


def dt(b, o):
    return '%016x' % struct.unpack_from('<Q', b, o)[0]


def space(r, o):
    return {'quantity': i32(r, o), 'owner': sstr(r, o + 4), 'type': r[o + 45]}


def record_list(b, first, size):
    """Database.ReadRecordList: follow envelope Next from the head; payload zero-extended."""
    out = []
    pos = first
    while pos != 0:
        n = u16(b, pos)
        payload = b[pos + xdb.ENVELOPE:pos + xdb.ENVELOPE + n]
        out.append(payload + bytes(max(0, size - len(payload))))
        pos = i32(b, pos + 3)
    return out


def var_payload(b, pos):
    return b[pos + 7:pos + 7 + 56]


def sector_vars(b, head):
    """ListSectorVars (64 entries max, names <> '') + GetSectorVar (first match from head)."""
    names = []
    pos, n = head, 0
    while pos > 0:
        n += 1
        if n > 64:
            break
        p = var_payload(b, pos)
        name = sstr(p, 0)
        if name != '':
            names.append(name)
        pos = i32(p, 52)
    out = []
    for name in names:
        pos, value = head, ''
        while pos > 0:
            p = var_payload(b, pos)
            if sstr(p, 0) == name:
                value = sstr(p, 11)
                break
            pos = i32(p, 52)
        out.append({'name': name, 'value': value})
    return out


def dump(b):
    h = xdb.HEADER_SIZE
    sectors = u16(b, 14)
    header = {
        'program': sstr(b, 0), 'version': b[13], 'sectors': sectors, 'stardock': u16(b, 16),
        'alpha_centauri': u16(b, 18), 'rylos': u16(b, 20), 'address': sstr(b, 22),
        'description': sstr(b, 63), 'server_port': u16(b, 104), 'listen_port': u16(b, 106),
        'login_script': sstr(b, 108), 'password': sstr(b, 364), 'login_name': sstr(b, 405),
        'game': chr(b[446]), 'icon_file': sstr(b, 447), 'use_rlogin': b[703], 'use_login': b[704],
        'rob_factor': b[705], 'steal_factor': b[706], 'last_port_cim': dt(b, 712)}

    raw = [b[xdb.sector_offset(i):xdb.sector_offset(i) + xdb.SECTOR_SIZE] for i in range(sectors + 1)]
    # TModDatabase.OpenDataBase builds the warp-in cache: sectors 1..N, warps until the first 0,
    # each origin prepended to the destination's list
    warps_in = [[] for _ in range(sectors + 1)]
    for i in range(1, sectors + 1):
        for w in struct.unpack_from('<6H', raw[i], 0):
            if w == 0:
                break
            warps_in[w].insert(0, i)

    out = []
    for i in range(1, sectors + 1):
        r = raw[i]
        s = {
            'index': i, 'warp': list(struct.unpack_from('<6H', r, 0)), 'warps': r[328],
            'port': {'name': sstr(r, 16), 'dead': r[57], 'build_time': r[58], 'class_index': r[59],
                     'buy_product': list(r[60:63]), 'product_percent': list(r[63:66]),
                     'product_amount': list(struct.unpack_from('<3H', r, 66)), 'update': dt(r, 72)},
            'navhaz': r[80], 'figs': space(r, 84), 'mines_armid': space(r, 132),
            'mines_limpet': space(r, 180), 'constellation': sstr(r, 228), 'beacon': sstr(r, 269),
            'update': dt(r, 312), 'anomaly': r[320], 'density': i32(r, 324), 'explored': r[329],
            'ships_ofs': i32(r, 332), 'traders_ofs': i32(r, 336), 'planets_ofs': i32(r, 340),
            'vars_ofs': i32(r, 344)}
        s['planets'] = [{'name': sstr(p, 0)} for p in record_list(b, s['planets_ofs'], 48)]
        s['traders'] = [{'name': sstr(p, 0), 'ship_type': sstr(p, 41), 'ship_name': sstr(p, 82),
                         'figs': i32(p, 124)} for p in record_list(b, s['traders_ofs'], 132)]
        s['ships'] = [{'name': sstr(p, 0), 'owner': sstr(p, 41), 'ship_type': sstr(p, 82),
                       'figs': i32(p, 124)} for p in record_list(b, s['ships_ofs'], 132)]
        s['vars'] = sector_vars(b, s['vars_ofs'])
        s['warps_in'] = warps_in[i]
        out.append(s)
    return {'header': header, 'sectors': out}


def canonical(obj):
    return json.dumps(obj, ensure_ascii=True, separators=(',', ':')) + '\n'


if __name__ == '__main__':
    sys.stdout.write(canonical(dump(xdb.load(sys.argv[1]))))
