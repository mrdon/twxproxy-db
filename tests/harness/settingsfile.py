"""Read-only parser of the TWX 2.7 settings file TWX2401.dat (docs/file-formats.md section 4; stdlib only).

  parse(bytes) -> {'size_ok', 'checksum_ok', 'modules': [(class name, [(property, value), ...]), ...], 'error'}

Wrapper: u32 total size | i32 XOR checksum of the payload (little-endian words, a trailing partial word zero-padded) |
payload = per module { i32 len | class name | TPF0 stream }. TPF0: 'TPF0' | ShortString class | ShortString name |
{ ShortString property, value }* 00 | 00 (no children). Value types (decimal): 1 list (until 0), 2 Int8, 3 Int16,
4 Int32, 6 String, 8 False, 9 True, 12 long string, 18 wide string, 19 Int64, 20 UTF-8 string (docs/file-formats.md
4.3/4.6; the original's garbage StartupScripts.Strings list holds type-20 strings)."""
from __future__ import annotations

import struct


def checksum(payload: bytes) -> int:
    r = 0
    for i in range(0, len(payload), 4):
        r ^= struct.unpack('<i', payload[i:i + 4].ljust(4, b'\0'))[0]
    return r


class _R:
    def __init__(self, b: bytes, pos: int = 0):
        self.b, self.p = b, pos

    def take(self, n):
        if self.p + n > len(self.b):
            raise ValueError('truncated at %d (+%d)' % (self.p, n))
        x = self.b[self.p:self.p + n]
        self.p += n
        return x

    def u8(self):
        return self.take(1)[0]

    def sstr(self):
        return self.take(self.u8())

    def value(self):
        t = self.u8()
        if t == 1:
            items = []
            while self.b[self.p] != 0:
                items.append(self.value())
            self.p += 1
            return ('list', tuple(items))
        if t == 2:
            return ('int', struct.unpack('<b', self.take(1))[0])
        if t == 3:
            return ('int', struct.unpack('<h', self.take(2))[0])
        if t == 4:
            return ('int', struct.unpack('<i', self.take(4))[0])
        if t == 6:
            return ('str', self.sstr())
        if t == 8:
            return ('bool', False)
        if t == 9:
            return ('bool', True)
        if t == 12:
            n = struct.unpack('<i', self.take(4))[0]
            return ('str', self.take(n))
        if t == 18:
            n = struct.unpack('<i', self.take(4))[0]
            return ('wstr', self.take(2 * n))
        if t == 19:
            return ('int', struct.unpack('<q', self.take(8))[0])
        if t == 20:
            n = struct.unpack('<i', self.take(4))[0]
            return ('str', self.take(n))
        raise ValueError('value type %d at %d not handled' % (t, self.p - 1))


def parse(b: bytes) -> dict:
    out = {'size_ok': False, 'checksum_ok': False, 'modules': [], 'error': None}
    if len(b) < 8:
        out['error'] = 'file shorter than its 8-byte header'
        return out
    size, chk = struct.unpack_from('<Ii', b, 0)
    out['size_ok'] = size == len(b)
    out['checksum_ok'] = checksum(b[8:]) == chk
    r = _R(b, 8)
    try:
        while r.p < len(b):
            n = struct.unpack('<i', r.take(4))[0]
            cls = r.take(n).decode('latin-1')
            if r.take(4) != b'TPF0':
                raise ValueError('no TPF0 signature for %s' % cls)
            r.sstr()          # component class
            r.sstr()          # component name (empty)
            props = []
            while r.b[r.p] != 0:
                name = r.sstr().decode('latin-1')
                props.append((name, r.value()))
            r.p += 1          # end of properties
            if r.u8() != 0:   # end of children
                raise ValueError('child components in %s' % cls)
            out['modules'].append((cls, props))
    except (ValueError, IndexError, struct.error) as e:
        out['error'] = str(e)
    return out
