"""Read-only reader for TWX Proxy 2.7 `.xdb` databases (version 9). Stdlib only.

Layout per docs/file-formats.md section 1 (Delphi {$A8} records):
  720-byte TDataHeader, then (Sectors+1) * 352-byte TSector, then dynamic
  records (7-byte envelope: Size u16, InUse u8, Next i32; then payload).
Offsets here are the documented ones; tests compare them against real
oracle-written files, so do not "fix" them silently: report disagreements.
"""
from __future__ import annotations

import struct
from dataclasses import dataclass, field

HEADER_SIZE = 720
SECTOR_SIZE = 352
ENVELOPE = 7


def pstring(b: bytes, off: int, maxlen: int) -> str:
    """Delphi string[maxlen]: length byte then up to maxlen chars."""
    n = min(b[off], maxlen)
    return b[off + 1:off + 1 + n].decode('cp437')


@dataclass
class Header:
    program: str
    version: int
    sectors: int
    stardock: int
    alpha: int
    rylos: int
    address: str
    description: str
    server_port: int
    listen_port: int
    login_script: str
    password: str
    login_name: str
    game: str
    icon_file: str
    use_rlogin: int
    use_login: int
    rob_factor: int
    steal_factor: int
    last_port_cim: float
    raw: bytes = field(repr=False, default=b'')


def parse_header(b: bytes) -> Header:
    if len(b) < HEADER_SIZE:
        raise ValueError('file shorter than a TDataHeader (%d bytes)' % len(b))
    sectors, stardock, alpha, rylos = struct.unpack_from('<4H', b, 14)
    sport, lport = struct.unpack_from('<2H', b, 104)
    return Header(
        program=pstring(b, 0, 12), version=b[13], sectors=sectors,
        stardock=stardock, alpha=alpha, rylos=rylos,
        address=pstring(b, 22, 40), description=pstring(b, 63, 40),
        server_port=sport, listen_port=lport,
        login_script=pstring(b, 108, 255), password=pstring(b, 364, 40),
        login_name=pstring(b, 405, 40), game=chr(b[446]) if b[446] else '',
        icon_file=pstring(b, 447, 255), use_rlogin=b[703], use_login=b[704],
        rob_factor=b[705], steal_factor=b[706],
        last_port_cim=struct.unpack_from('<d', b, 712)[0], raw=bytes(b[:HEADER_SIZE]))


@dataclass
class SpaceObject:
    """TSpaceObject (48 bytes): Quantity i32 @0, Owner string[40] @4, FigType u8 @45."""
    quantity: int
    owner: str
    fig_type: int


def space_object(raw: bytes, off: int) -> SpaceObject:
    return SpaceObject(struct.unpack_from('<i', raw, off)[0], pstring(raw, off + 4, 40), raw[off + 45])


@dataclass
class Sector:
    index: int
    warps: list
    warp_count: int
    port_name: str
    port_class: int
    port_updated: float
    port_amount: tuple
    navhaz: int
    constellation: str
    beacon: str
    updated: float
    density: int
    explored: int
    ships: int
    traders: int
    planets: int
    vars: int
    raw: bytes = field(repr=False, default=b'')
    figs: SpaceObject | None = None          # @84
    armid: SpaceObject | None = None         # Mines_Armid @132
    limpet: SpaceObject | None = None        # Mines_Limpet @180
    anomaly: int = 0                         # @320
    port_dead: int = 0                       # SPort.Dead @57
    port_buy: tuple = ()                     # BuyProduct[ore, org, equip] @60..62
    port_percent: tuple = ()                 # ProductPercent @63..65


def sector_offset(index: int) -> int:
    return HEADER_SIZE + index * SECTOR_SIZE


def parse_sector(b: bytes, index: int) -> Sector:
    o = sector_offset(index)
    raw = b[o:o + SECTOR_SIZE]
    if len(raw) < SECTOR_SIZE:
        raise ValueError('sector %d beyond end of file' % index)
    warps = []
    for w in struct.unpack_from('<6H', raw, 0):
        if w == 0:
            break
        warps.append(w)
    return Sector(
        index=index, warps=warps, warp_count=raw[328],
        port_name=pstring(raw, 16, 40), port_class=raw[59],
        port_updated=struct.unpack_from('<d', raw, 72)[0],
        port_amount=struct.unpack_from('<3H', raw, 66), navhaz=raw[80],
        constellation=pstring(raw, 228, 40), beacon=pstring(raw, 269, 40),
        updated=struct.unpack_from('<d', raw, 312)[0],
        density=struct.unpack_from('<i', raw, 324)[0], explored=raw[329],
        ships=struct.unpack_from('<i', raw, 332)[0],
        traders=struct.unpack_from('<i', raw, 336)[0],
        planets=struct.unpack_from('<i', raw, 340)[0],
        vars=struct.unpack_from('<i', raw, 344)[0], raw=bytes(raw),
        figs=space_object(raw, 84), armid=space_object(raw, 132), limpet=space_object(raw, 180),
        anomaly=raw[320], port_dead=raw[57], port_buy=tuple(raw[60:63]), port_percent=tuple(raw[63:66]))


@dataclass
class Record:
    offset: int     # file offset of the envelope
    size: int
    in_use: int
    next: int
    payload: bytes = field(repr=False, default=b'')


def dynamic_start(sectors: int) -> int:
    return HEADER_SIZE + (sectors + 1) * SECTOR_SIZE


def walk_dynamic(b: bytes, sectors: int):
    """Walk the dynamic record area. Returns (records, end_offset); end_offset
    equals len(b) when the records tile the file exactly."""
    pos = dynamic_start(sectors)
    recs = []
    while pos + ENVELOPE <= len(b):
        size, in_use, nxt = struct.unpack_from('<HBi', b, pos)
        if pos + ENVELOPE + size > len(b):
            break
        recs.append(Record(pos, size, in_use, nxt, bytes(b[pos + ENVELOPE:pos + ENVELOPE + size])))
        pos += ENVELOPE + size
    return recs, pos


def load(path: str) -> bytes:
    with open(path, 'rb') as f:
        return f.read()


def follow_chain(blob: bytes, head: int, via_payload_next_at: int | None = None, limit: int = 1000):
    """Walk a dynamic-record list from an envelope offset `head`. Planets/ships/traders chain through the
    envelope `Next` (via_payload_next_at=None); sector vars chain through the payload NextVar at
    `via_payload_next_at` (52). Returns a list of Record."""
    out, pos = [], head
    while pos and len(out) < limit:
        size, in_use, nxt = struct.unpack_from('<HBi', blob, pos)
        out.append(Record(pos, size, in_use, nxt, bytes(blob[pos + ENVELOPE:pos + ENVELOPE + size])))
        pos = nxt if via_payload_next_at is None else struct.unpack_from('<i', blob, pos + ENVELOPE + via_payload_next_at)[0]
    return out


def sector_var_chain(blob: bytes, sector: int) -> list:
    """[(name, value, record)] following Sector.Vars and each payload NextVar (docs/file-formats.md 1.5)."""
    head = parse_sector(blob, sector).vars
    return [(pstring(r.payload, 0, 10), pstring(r.payload, 11, 40), r) for r in follow_chain(blob, head, 52)]
