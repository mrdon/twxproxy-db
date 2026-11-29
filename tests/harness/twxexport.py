"""Reader/writer for TWX Proxy `.TWX` export files (TWXExport.pas). Stdlib only.

Layout per docs/file-formats.md section 6: a 256-byte header, then one 96-byte record per sector
1..N. Fields are big-endian (htonl/htons) except `crc32`, which is the XOR of every 32-bit word of the
file read as native little-endian memory, stored raw at offset 32. As with xdb.py, the documented offsets
are what this module encodes; tests compare it with real files and report disagreements instead of
silently fixing them.
"""
from __future__ import annotations

import struct
import time
from dataclasses import dataclass, field

HEADER_SIZE = 256
SECTOR_SIZE = 96
UNIX_EPOCH_TDATETIME = 25569.0

# sector `info` byte
INFO_NO_PORT, INFO_UNEXPLORED, INFO_DESTROYED = 10, 11, 12


def to_unix(tdatetime: float) -> int:
    """TWXExport.ConvertToCTime: Round((TDateTime - 25569) * 86400).

    Observed in files written by the original (2.7.00a under Wine): the result is the FLOOR of the exact
    value, not round-half-even as docs/file-formats.md section 6 says: the x87 control word the program runs
    with is round-down, so Delphi's Round (FISTP) truncates toward minus infinity (e.g. 1795921341.874 -> ...341,
    1795921344.501 -> ...344). Computed exactly with rationals, so it does not depend on float rounding.
    """
    from fractions import Fraction
    x = (Fraction(tdatetime) - 25569) * 86400
    return x.numerator // x.denominator


def from_unix(ctime: int) -> float:
    return ctime / 86400 + UNIX_EPOCH_TDATETIME


@dataclass
class Header:
    id: bytes
    time_created: int
    ver: int
    sectors: int
    stardock: int
    cls0port_sol: int
    cls0port_alpha: int
    cls0port_rylos: int
    crc32: int          # unsigned, as stored (little-endian)
    reserved: bytes = field(repr=False, default=b'')


@dataclass
class Sector:
    index: int          # 1-based sector number
    info: int
    navhaz: int
    reserved2: int
    sector_update: int
    ftrs: int
    ftr_owner: int
    ftr_type: int
    anom: int
    armids: int         # int16 as stored (big-endian)
    armid_owner: int
    limpets: int
    limpet_owner: int
    port_amt: tuple
    port_per: tuple
    warps: int
    warp_sect: tuple
    port_update: int
    density: int
    reserved: bytes = field(repr=False, default=b'')
    raw: bytes = field(repr=False, default=b'')

    @property
    def warp_list(self) -> list:
        """Non-zero warps in order (the original's own readers stop at the first 0)."""
        out = []
        for w in self.warp_sect:
            if w <= 0:
                break
            out.append(w)
        return out


def xor_words(data: bytes) -> int:
    """XOR of all little-endian 32-bit words; a trailing partial word is ignored (sizes are always x4)."""
    acc = 0
    for (w,) in struct.iter_unpack('<I', data[:len(data) - len(data) % 4]):
        acc ^= w
    return acc


def parse_header(b: bytes) -> Header:
    if len(b) < HEADER_SIZE:
        raise ValueError('shorter than a header (%d bytes)' % len(b))
    id_ = bytes(b[0:4])
    tc, ver, sectors, sd, sol, alpha, rylos = struct.unpack_from('>7i', b, 4)[0:7]
    (crc,) = struct.unpack_from('<I', b, 32)
    return Header(id_, tc, ver, sectors, sd, sol, alpha, rylos, crc, bytes(b[36:HEADER_SIZE]))


def parse_sector(b: bytes, index: int) -> Sector:
    r = bytes(b)
    info, navhaz = struct.unpack_from('<bb', r, 0)
    (res2,) = struct.unpack_from('>h', r, 2)
    sector_update, ftrs = struct.unpack_from('>ii', r, 4)
    ftr_owner = struct.unpack_from('>h', r, 12)[0]
    ftr_type, anom = struct.unpack_from('<bb', r, 14)
    armids, armid_owner, limpets, limpet_owner = struct.unpack_from('>4h', r, 16)
    port_amt = struct.unpack_from('>3i', r, 24)
    port_per = struct.unpack_from('<3b', r, 36)
    (warps,) = struct.unpack_from('<b', r, 39)
    warp_sect = struct.unpack_from('>6i', r, 40)
    port_update, density = struct.unpack_from('>ii', r, 64)
    return Sector(index, info, navhaz, res2, sector_update, ftrs, ftr_owner, ftr_type, anom, armids,
                  armid_owner, limpets, limpet_owner, port_amt, port_per, warps, warp_sect,
                  port_update, density, r[72:96], r)


@dataclass
class Export:
    header: Header
    sectors: list           # list[Sector], sectors[0] is sector 1
    size: int
    crc_ok: bool            # XOR of every LE word of the whole file == 0
    crc_computed: int       # XOR of all words with the stored crc32 zeroed
    raw: bytes = field(repr=False, default=b'')

    def sector(self, n: int) -> Sector:
        return self.sectors[n - 1]


def parse(data: bytes) -> Export:
    h = parse_header(data)
    if h.id != b'TWEX':
        raise ValueError('bad id %r' % h.id)
    n = h.sectors
    expect = HEADER_SIZE + SECTOR_SIZE * n
    if len(data) != expect:
        raise ValueError('size %d != 256 + 96*%d = %d' % (len(data), n, expect))
    sectors = [parse_sector(data[HEADER_SIZE + i * SECTOR_SIZE:HEADER_SIZE + (i + 1) * SECTOR_SIZE], i + 1)
               for i in range(n)]
    zeroed = data[:32] + b'\0\0\0\0' + data[36:]
    return Export(h, sectors, len(data), xor_words(data) == 0, xor_words(zeroed), bytes(data))


def build(sectors: int, records: dict | None = None, *, stardock: int = 0, time_created: int | None = None,
          ver: int = 1) -> bytes:
    """Build a valid file (correct CRC). `records` maps sector number -> dict of Sector field overrides
    (info, navhaz, sector_update, ftrs, ftr_type, anom, armids, limpets, port_amt, port_per, warps,
    warp_sect, port_update, density). Unlisted sectors get what the original exports for a never-seen
    sector: info 11, navhaz 0, warps -1, port_amt/port_per -1, density -1, anom -1, ftr_type -1."""
    records = records or {}
    out = bytearray()
    hdr = bytearray(HEADER_SIZE)
    hdr[0:4] = b'TWEX'
    struct.pack_into('>7i', hdr, 4, int(time.time()) if time_created is None else time_created, ver,
                     sectors, stardock, -1, -1, -1)
    for n in range(1, sectors + 1):
        d = dict(info=INFO_UNEXPLORED, navhaz=0, sector_update=0, ftrs=0, ftr_owner=-1, ftr_type=-1,
                 anom=-1, armids=0, armid_owner=-1, limpets=0, limpet_owner=-1,
                 port_amt=(-1, -1, -1), port_per=(-1, -1, -1), warps=-1, warp_sect=(0,) * 6,
                 port_update=0, density=-1)
        d.update(records.get(n, {}))
        ws = tuple(d['warp_sect']) + (0,) * (6 - len(d['warp_sect']))
        r = bytearray(SECTOR_SIZE)
        struct.pack_into('<bb', r, 0, d['info'], d['navhaz'])
        struct.pack_into('>ii', r, 4, d['sector_update'], d['ftrs'])
        struct.pack_into('>h', r, 12, d['ftr_owner'])
        struct.pack_into('<bb', r, 14, d['ftr_type'], d['anom'])
        struct.pack_into('>4h', r, 16, d['armids'], d['armid_owner'], d['limpets'], d['limpet_owner'])
        struct.pack_into('>3i', r, 24, *d['port_amt'])
        struct.pack_into('<3b', r, 36, *d['port_per'])
        struct.pack_into('<b', r, 39, d['warps'])
        struct.pack_into('>6i', r, 40, *ws)
        struct.pack_into('>ii', r, 64, d['port_update'], d['density'])
        out += r
    crc = xor_words(bytes(hdr) + bytes(out))
    struct.pack_into('<I', hdr, 32, crc)
    return bytes(hdr) + bytes(out)


CRAFTED_FIRST = 900


def crafted_records(t0: int) -> dict:
    """Hand-built sector records used to pin the ORIGINAL's import (test_oracle.py imports them with
    keep-recent on: their sector_update/port_update `t0` must be newer than anything in the database).
    Sector -> field overrides for build(). See test_oracle_xdb.py for what is checked."""
    r = {}
    r[900] = dict(info=9, navhaz=3, sector_update=t0, port_amt=(5000, 6000, 7000), port_per=(50, 60, 70),
                  port_update=t0, warps=2, warp_sect=(899, 901), density=100, anom=0)          # StarDock
    for cls in range(1, 9):                                                                   # classes 1..8
        r[900 + cls] = dict(info=cls, sector_update=t0, port_amt=(100 * cls, 200 * cls, 300 * cls),
                            port_per=(cls, 2 * cls, 3 * cls), port_update=t0, warps=1, warp_sect=(900 + cls + 20,),
                            density=-1, anom=-1)
    r[909] = dict(info=12, sector_update=t0, port_amt=(1, 2, 3), port_per=(4, 5, 6), port_update=t0)   # port destroyed
    r[910] = dict(info=10, navhaz=25, sector_update=t0, ftrs=7, ftr_type=1, armids=5, limpets=9, density=300, anom=1)
    r[911] = dict(info=10, sector_update=t0, ftrs=11, ftr_type=2, armids=-1, limpets=300, density=0, anom=0)
    r[912] = dict(info=10, sector_update=t0, ftrs=12, ftr_type=3, armids=256, limpets=255, density=0, anom=0)
    r[913] = dict(info=10, sector_update=t0, ftrs=5, ftr_type=0, density=0, anom=0)             # Mercenary -> ftNone
    r[914] = dict(info=10, sector_update=t0, ftrs=0, ftr_type=-1, density=0, anom=0)
    r[915] = dict(info=11, sector_update=t0, density=500)                                       # unexplored, density known
    r[916] = dict(info=11, sector_update=t0, warps=2, warp_sect=(7, 3), density=-1)             # unexplored, warps known
    r[917] = dict(info=3, sector_update=t0, warps=3, warp_sect=(10, 5, 800), port_amt=(1, 2, 3),
                  port_per=(10, 20, 30), port_update=t0, density=-1, anom=-1)                   # unsorted warps
    return r
