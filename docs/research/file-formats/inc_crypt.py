#!/usr/bin/env python3
"""Pack2 encrypted include (.inc) codec, derived from Encryptor.pas + ScriptCmp.pas:IncludeFile + PreComp.dpr.

Usage: python3 -I inc_crypt.py decrypt IN.inc [OUT.txt]
       python3 -I inc_crypt.py encrypt IN.ts  OUT.inc     # applies PreComp comment/blank-line stripping
       python3 -I inc_crypt.py selftest

Encryption is not deterministic in the original (chunk placement uses Delphi Random). Any chunk order
decrypts identically, so tests must compare decrypt(encrypt(x)) == x, never ciphertext bytes.
No real .inc file was available when this was written, so the codec is verified only against the
Delphi source (and the TWX 3.0 C# port), not against oracle output.
"""
import random, struct, sys

KEY = bytes([195, 23, 85, 11, 77]); SHIFT = 14; SHIFTKEY = 78; CHUNK = 25; SEED = 210
KEYXOR = 0
for k in KEY:
    KEYXOR ^= k            # the 5-byte key collapses to one XOR byte (= 199)


def encrypt(plain: bytes, rng=random.random) -> bytes:
    enc = bytearray(); last = 0x18; chk = 0xF0
    for i, c in enumerate(plain, 1):
        chk ^= c
        b = c ^ KEYXOR
        if i % SHIFT == 0:
            b ^= SHIFTKEY
        b ^= last; last = c; enc.append(b)
    enc.append(chk)
    n = (len(enc) + CHUNK - 1) // CHUNK
    out = b''
    for i in range(1, n + 1):
        data = bytes(enc[(i - 1) * CHUNK: i * CHUNK]); ck = data[0]
        le = struct.pack('<i', i)
        # Delphi prepends byte J (J=1..4, LE byte J-1) each iteration, so the stored order is J=4,3,2,1
        hdr = bytes(le[j - 1] ^ SEED ^ ck ^ j for j in (4, 3, 2, 1))
        chunk = hdr + data
        out = out + chunk if (rng() < 0.5 or len(data) < CHUNK) else chunk + out
    return out


def decrypt(t: bytes) -> bytes:
    i = 0; x = 1; s = bytearray()
    while i < len(t) - 1:
        chunk = t[i:i + CHUNK + 4]
        if len(chunk) < 5:
            raise ValueError('Decryption failure')
        ck = chunk[4]
        # stored position J (1..4) is xored with (5-J); ChunkIdx is built reversed => LE integer
        dec = [chunk[j - 1] ^ (5 - j) ^ ck ^ SEED for j in (1, 2, 3, 4)]
        ci, = struct.unpack('<i', bytes(reversed(dec)))
        if ci == x:
            s += chunk[4:]; i = 0; x += 1
        else:
            i += len(chunk)
    if not s:
        raise ValueError('Decryption failure')
    out = bytearray(); last = 0x18; chk = 0xF0
    for i in range(1, len(s)):                            # all but the trailing checksum byte
        b = s[i - 1] ^ last
        if i % SHIFT == 0:
            b ^= SHIFTKEY
        b ^= KEYXOR
        out.append(b); chk ^= b; last = b
    if chk != s[-1]:
        raise ValueError('Decryption failure (checksum)')
    return bytes(out)


def precomp(text: str) -> bytes:
    """PreComp.dpr line filter: strip leading spaces (keeps >=1 char), drop empty and '#' lines, CRLF-terminate."""
    lines = []
    for ln in text.replace('\r\n', '\n').split('\n'):
        if ln:
            j = 0
            while j < len(ln) - 1 and ln[j] == ' ':
                j += 1
            if j < len(ln) - 1:
                ln = ln[j:]
        if ln and ln[0] != '#':
            lines.append(ln)
    return ''.join(l + '\r\n' for l in lines).encode('latin-1')


def selftest():
    for n in (0, 1, 24, 25, 26, 49, 50, 51, 1000):
        for seed in range(3):
            r = random.Random(seed).random
            p = bytes(random.Random(n).randrange(256) for _ in range(n))
            assert decrypt(encrypt(p, r)) == p, (n, seed)
    assert KEYXOR == 199
    print('selftest ok; KEYXOR =', KEYXOR)


if __name__ == '__main__':
    a = sys.argv[1:]
    if not a:
        sys.exit(__doc__)
    if a[0] == 'selftest':
        selftest()
    elif a[0] == 'decrypt':
        d = decrypt(open(a[1], 'rb').read())
        if len(a) > 2:
            open(a[2], 'wb').write(d)
        else:
            sys.stdout.buffer.write(d)
    elif a[0] == 'encrypt':
        open(a[2], 'wb').write(encrypt(precomp(open(a[1], encoding='latin-1', newline='').read())))
