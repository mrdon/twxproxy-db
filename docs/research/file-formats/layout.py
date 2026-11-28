#!/usr/bin/env python3
"""Compute Delphi 2007 (Win32, {$A8} {$Z1}) record layouts for the TWX 2.7 on-disk records.

Usage:  python3 layout.py            # print all tables + run assertions
        python3 layout.py --md       # print markdown tables only

Rules implemented (non-packed records, {$A8}):
  * a field is aligned to min(natural alignment, 8); record alignment = max member alignment;
    record size is rounded up to its alignment
  * ShortString / string[N] = N+1 bytes, alignment 1
  * Boolean/Byte/ShortInt/AnsiChar/enum({$Z1}) = 1; Word/SmallInt = 2; Integer/LongInt/Cardinal/pointer = 4
  * Double/TDateTime/Int64 = 8 (aligned to 8)
  * array of T: size n*size(T), alignment = alignment of T
Source of each declaration is noted in the 'src' strings (Database.pas / TWXExport.pas / ScriptCmp.pas).
"""
import sys

class T:
    def __init__(s, name, size, align): s.name, s.size, s.align = name, size, align
BYTE = T('Byte', 1, 1); BOOL = T('Boolean', 1, 1); CHAR = T('Char', 1, 1)
WORD = T('Word', 2, 2); SMALL = T('SmallInt', 2, 2); SHORT = T('ShortInt', 1, 1)
INT = T('LongInt', 4, 4); PTR = T('Pointer', 4, 4)
DT = T('TDateTime', 8, 8)
def sstr(n): return T('string[%d]' % n, n + 1, 1)
def arr(t, n, name=None): return T(name or 'array[%d] of %s' % (n, t.name), t.size * n, t.align)
def enum(name): return T(name, 1, 1)

class Rec(T):
    def __init__(s, name, fields, pack=8):
        s.name = name; s.fields = []; off = 0; al = 1
        for fname, ft in fields:
            a = min(ft.align, pack)
            pad = (-off) % a
            off += pad
            s.fields.append((fname, ft, off, pad))
            off += ft.size
            al = max(al, a)
        s.align = al
        s.tail_pad = (-off) % al
        s.size = off + s.tail_pad
        s.packed_size = sum(f[1].size for f in s.fields)

FT = enum('TFighterType'); EX = enum('TSectorExploredType')
PROD3B = arr(BOOL, 3, 'array[TProductType] of Boolean')
PROD3U8 = arr(BYTE, 3, 'array[TProductType] of Byte')
PROD3W = arr(WORD, 3, 'array[TProductType] of Word')

DataHeader = Rec('TDataHeader', [
 ('ProgramName', sstr(12)), ('Version', BYTE), ('Sectors', WORD), ('StarDock', WORD),
 ('AlphaCentauri', WORD), ('Rylos', WORD), ('Address', sstr(40)), ('Description', sstr(40)),
 ('ServerPort', WORD), ('ListenPort', WORD), ('LoginScript', sstr(255)), ('Password', sstr(40)),
 ('LoginName', sstr(40)), ('Game', CHAR), ('IconFile', sstr(255)), ('UseRLogin', BOOL),
 ('UseLogin', BOOL), ('RobFactor', BYTE), ('StealFactor', BYTE), ('LastPortCIM', DT)])
# v8 (TWX25) header: no IconFile, no UseRLogin
DataHeaderV8 = Rec('TDataHeader(v8)', [f for f in [(n, t) for n, t, _, _ in DataHeader.fields] if f[0] not in ('IconFile', 'UseRLogin')])
SpaceObject = Rec('TSpaceObject', [('Quantity', INT), ('Owner', sstr(40)), ('FigType', FT)])
Trader = Rec('TTrader', [('Name', sstr(40)), ('ShipType', sstr(40)), ('ShipName', sstr(40)), ('Figs', INT), ('NextTrader', INT)])
Ship = Rec('TShip', [('Name', sstr(40)), ('Owner', sstr(40)), ('ShipType', sstr(40)), ('Figs', INT), ('NextShip', INT)])
Port = Rec('TPort', [('Name', sstr(40)), ('Dead', BOOL), ('BuildTime', BYTE), ('ClassIndex', BYTE),
 ('BuyProduct', PROD3B), ('ProductPercent', PROD3U8), ('ProductAmount', PROD3W), ('UpDate', DT)])
Sector = Rec('TSector', [('Warp', arr(WORD, 6, 'array[1..6] of Word')), ('SPort', Port), ('NavHaz', BYTE),
 ('Figs', SpaceObject), ('Mines_Armid', SpaceObject), ('Mines_Limpet', SpaceObject),
 ('Constellation', sstr(40)), ('Beacon', sstr(40)), ('UpDate', DT), ('Anomaly', BOOL), ('Density', INT),
 ('Warps', BYTE), ('Explored', EX), ('Ships', INT), ('Traders', INT), ('Planets', INT), ('Vars', INT)])
Planet = Rec('TPlanet', [('Name', sstr(40)), ('NextPlanet', INT)])
SectorVar = Rec('TSectorVar', [('VarName', sstr(10)), ('Value', sstr(40)), ('NextVar', INT)])
WarpIn = Rec('TWarpIn', [('Origin', WORD), ('NextWarpIn', PTR)])   # in-memory only (32-bit)
ScriptHdr = Rec('TScriptFileHeader', [('ProgramName', sstr(10)), ('Version', WORD), ('DescSize', INT), ('CodeSize', INT)])
ExportHeader = Rec('TExportHeader', [('id', arr(CHAR, 4, 'array[0..3] of Char')), ('time_created', INT), ('ver', INT),
 ('sectors', INT), ('stardock', INT), ('cls0port_sol', INT), ('cls0port_alpha', INT), ('cls0port_rylos', INT),
 ('crc32', INT), ('reserved', arr(BYTE, 220, 'array[0..219] of Byte'))])
ExportSector = Rec('TExportSector', [('info', SHORT), ('navhaz', SHORT), ('reserved2', SMALL), ('sector_update', INT),
 ('ftrs', INT), ('ftr_owner', SMALL), ('ftr_type', SHORT), ('anom', SHORT), ('armids', SMALL), ('armid_owner', SMALL),
 ('limpets', SMALL), ('limpet_owner', SMALL), ('port_amt', arr(INT, 3, 'array[0..2] of Integer')),
 ('port_per', arr(SHORT, 3, 'array[0..2] of ShortInt')), ('warps', SHORT), ('warp_sect', arr(INT, 6, 'array[0..5] of Integer')),
 ('port_update', INT), ('density', INT), ('reserved', arr(SHORT, 24, 'array[0..23] of ShortInt'))])
LogEntryPacked = Rec('TLogEntry(packed)', [('Timestamp', INT), ('EntrySize', WORD), ('Entry', BYTE)], pack=1)

ALL = [DataHeader, DataHeaderV8, SpaceObject, Trader, Ship, Port, Sector, Planet, SectorVar, WarpIn,
       ScriptHdr, ExportHeader, ExportSector, LogEntryPacked]

def md(rec):
    out = ['**%s**: SizeOf = %d, align %d, packed-sum %d, tail pad %d\n' % (rec.name, rec.size, rec.align, rec.packed_size, rec.tail_pad),
           '| field | type | offset | size | pad before |', '|---|---|---|---|---|']
    for n, t, off, pad in rec.fields:
        out.append('| %s | %s | %d | %d | %d |' % (n, t.name, off, t.size, pad))
    return '\n'.join(out) + '\n'

EXPECT = {'TDataHeader': 720, 'TSpaceObject': 48, 'TTrader': 132, 'TShip': 132, 'TPort': 64, 'TSector': 352,
          'TPlanet': 48, 'TSectorVar': 56, 'TWarpIn': 8, 'TScriptFileHeader': 24, 'TExportHeader': 256,
          'TExportSector': 96, 'TLogEntry(packed)': 7}
if __name__ == '__main__':
    for r in ALL:
        print(md(r))
    for r in ALL:
        if r.name in EXPECT:
            assert r.size == EXPECT[r.name], (r.name, r.size)
    # spot offsets used elsewhere in the spec
    off = {f[0]: f[2] for f in Sector.fields}
    assert off['SPort'] == 16 and off['Ships'] == 332 and off['Vars'] == 344
    assert {f[0]: f[2] for f in SectorVar.fields}['NextVar'] == 52
    assert {f[0]: f[2] for f in DataHeader.fields}['LastPortCIM'] == 712
    print('sector index formula: off(I) = I*%d + %d ; empty N-sector DB = %d + (N+1)*%d bytes' % (Sector.size, DataHeader.size, DataHeader.size, Sector.size))
    print('C# TWX26 reader (packed, sequential) implies header=%d sector=%d (vs real %d/%d)' % (DataHeader.packed_size, Sector.packed_size, DataHeader.size, Sector.size))
    print('all assertions passed')
