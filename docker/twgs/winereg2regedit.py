#!/usr/bin/env python3
"""Convert a fragment of a Wine system.reg (HKLM) into a REGEDIT4 file.

vendor/twgs/twgs-registry.system.reg is a raw excerpt of a Wine prefix's
system.reg: keys look like `[Software\\\\Vendor\\\\Key] 1754868437` followed
by `#time=...` lines. `wine regedit` wants REGEDIT4 syntax instead.

Usage: winereg2regedit.py IN.reg OUT.reg
"""
import re
import sys

KEY = re.compile(r'^\[(.+)\](?:\s+\d+)?\s*$')


def convert(src: str) -> str:
    out = ['REGEDIT4', '']
    for line in src.splitlines():
        if line.startswith('#') or line.startswith('WINE REGISTRY') or line.startswith(';;'):
            continue
        m = KEY.match(line)
        if m:
            key = m.group(1).replace('\\\\', '\\')
            out.append('[HKEY_LOCAL_MACHINE\\%s]' % key)
        else:
            out.append(line)
    return '\r\n'.join(out) + '\r\n'


if __name__ == '__main__':
    with open(sys.argv[1], encoding='latin-1') as f:
        data = convert(f.read())
    with open(sys.argv[2], 'w', encoding='latin-1', newline='') as f:
        f.write(data)
