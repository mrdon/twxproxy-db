#!/usr/bin/env python3
"""Read-only parser for TWX settings files (TWX2401.dat / TWX27.dat / TWX26.dat / TWXSetup.dat).

Usage: python3 -I dat_parse.py FILE.dat      # print wrapper + every module's TPF0 properties
       python3 -I dat_parse.py selftest      # build a synthetic file with the writer below and re-parse it

Format (Persistence.pas:SaveStateValues/LoadStateValues, Core.pas:TTWXModule.GetStateValues):
  u32 total_file_size | i32 checksum | payload
  payload = repeat{ i32 len | ClassName[len] | TPF0 stream (TStream.WriteComponent of the module) }
  checksum = XOR of the payload read as little-endian u32 words (a final partial word is zero-padded)
TPF0 stream = 'TPF0' | [prefix byte >=0xF0] | ShortString ClassName | ShortString Name |
              { ShortString PropName , value }* , 0x00 | { child components }* , 0x00
The Delphi RTL writer is not in this repo, so the value encodings below are standard Delphi
TValueType semantics, to be confirmed against a real file (see docs/file-formats.md section 4).
"""
import struct, sys

VA = {0: 'Null', 1: 'List', 2: 'Int8', 3: 'Int16', 4: 'Int32', 5: 'Extended', 6: 'String', 7: 'Ident', 8: 'False',
      9: 'True', 10: 'Binary', 11: 'Set', 12: 'LString', 13: 'Nil', 14: 'Collection', 15: 'Single', 16: 'Currency',
      17: 'Date', 18: 'WString', 19: 'Int64', 20: 'UTF8String'}


def checksum(payload: bytes) -> int:
    r = 0
    for i in range(0, len(payload), 4):
        r ^= struct.unpack('<i', payload[i:i + 4].ljust(4, b'\0'))[0]
    return r


class R:
    def __init__(s, b, p=0): s.b, s.p = b, p
    def u8(s): v = s.b[s.p]; s.p += 1; return v
    def raw(s, n): v = s.b[s.p:s.p + n]; s.p += n; return v
    def sstr(s): return s.raw(s.u8())
    def i(s, fmt): n = struct.calcsize(fmt); v = struct.unpack_from(fmt, s.b, s.p)[0]; s.p += n; return v


def value(r):
    t = r.u8()
    if t == 0: return ('Null',)
    if t == 1:
        items = []
        while r.b[r.p] != 0: items.append(value(r))
        r.p += 1; return ('List', items)
    if t == 2: return ('Int8', r.i('<b'))
    if t == 3: return ('Int16', r.i('<h'))
    if t == 4: return ('Int32', r.i('<i'))
    if t == 5: return ('Extended', r.raw(10).hex())
    if t == 6: return ('String', r.sstr())
    if t == 7: return ('Ident', r.sstr())
    if t == 8: return ('False',)
    if t == 9: return ('True',)
    if t == 10: return ('Binary', r.raw(r.i('<I')))
    if t == 11:
        names = []
        while True:
            n = r.sstr()
            if not n: break
            names.append(n)
        return ('Set', names)
    if t == 12: return ('LString', r.raw(r.i('<i')))
    if t == 13: return ('Nil',)
    if t == 15: return ('Single', r.raw(4).hex())
    if t == 16: return ('Currency', r.raw(8).hex())
    if t == 17: return ('Date', r.raw(8).hex())
    if t == 19: return ('Int64', r.i('<q'))
    raise ValueError('unsupported value type %d at %d' % (t, r.p - 1))


def component(r):
    prefix = None
    if r.b[r.p] >= 0xF0: prefix = r.u8()
    cls = r.sstr(); name = r.sstr(); props = []
    while r.b[r.p] != 0:
        props.append((r.sstr(), value(r)))
    r.p += 1
    kids = []
    while r.b[r.p] != 0: kids.append(component(r))
    r.p += 1
    return dict(prefix=prefix, cls=cls, name=name, props=props, children=kids)


def parse(b):
    size, chk = struct.unpack_from('<Ii', b, 0)
    out = dict(size_ok=(size == len(b)), size=size, chk_ok=None, modules=[])
    payload = b[8:]
    out['chk_ok'] = (checksum(payload) == chk)
    r = R(payload)
    if not out['chk_ok']: return out      # original skips ProcessStateValues on checksum mismatch
    while r.p < len(payload):
        tag = r.raw(r.i('<i')).decode('latin-1')
        if r.raw(4) != b'TPF0': raise ValueError('missing TPF0 after %s' % tag)
        out['modules'].append((tag, component(r)))
    return out


# --- writer used only by selftest (mirrors TWriter conventions: smallest int, vaString<=255 else vaLString) ---
def w_sstr(s): return bytes([len(s)]) + s
def w_int(v):
    if -128 <= v <= 127: return b'\x02' + struct.pack('<b', v)
    if -32768 <= v <= 32767: return b'\x03' + struct.pack('<h', v)
    return b'\x04' + struct.pack('<i', v)
def w_str(s): return (b'\x06' + w_sstr(s)) if len(s) <= 255 else (b'\x0c' + struct.pack('<i', len(s)) + s)
def w_bool(v): return b'\x09' if v else b'\x08'
def w_comp(cls, props):
    return b'TPF0' + w_sstr(cls) + w_sstr(b'') + b''.join(w_sstr(n) + v for n, v in props) + b'\0\0'
def w_file(mods):
    pay = b''.join(struct.pack('<i', len(c)) + c + body for c, body in mods)
    return struct.pack('<Ii', len(pay) + 8, checksum(pay)) + pay


def selftest():
    mods = [(b'TModDatabase', w_comp(b'TModDatabase', [(b'DatabaseName', w_str(b'data\\game.xdb')), (b'UseCache', w_bool(True)),
             (b'Recording', w_bool(True)), (b'ServerPort', w_int(2002)), (b'ListenPort', w_int(2300))])),
            (b'TModGUI', w_comp(b'TModGUI', [(b'DatabaseName', w_str(b'game')), (b'ListenPort', w_int(0)),
             (b'StartupScripts.Strings', b'\x01' + w_str(b'a.cts') + b'\0'), (b'CmdLine', w_str(b'')), (b'FirstLoad', w_bool(False))]))]
    data = w_file(mods)
    p = parse(data)
    assert p['size_ok'] and p['chk_ok'] and [m[0] for m in p['modules']] == ['TModDatabase', 'TModGUI']
    assert p['modules'][0][1]['props'][3] == (b'ServerPort', ('Int16', 2002))
    data2 = data[:-1] + bytes([data[-1] ^ 1])      # corrupt -> checksum must fail
    assert not parse(data2)['chk_ok']
    print('selftest ok')


if __name__ == '__main__':
    if len(sys.argv) < 2: sys.exit(__doc__)
    if sys.argv[1] == 'selftest': selftest(); sys.exit(0)
    d = parse(open(sys.argv[1], 'rb').read())
    print('size field %d (match=%s) checksum_ok=%s' % (d['size'], d['size_ok'], d['chk_ok']))
    for tag, c in d['modules']:
        print('module', tag, '| component', c['cls'], repr(c['name']), 'prefix', c['prefix'], 'children', len(c['children']))
        for n, v in c['props']: print('   ', n.decode('latin-1'), v)
