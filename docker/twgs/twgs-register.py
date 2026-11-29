#!/usr/bin/env python3
"""Apply the owner's TWGS registration from a runtime secret file to the Wine registry (offline).

Usage: twgs-register.py [--secret FILE] [--map REG=VAR,...]

Exit: 0 applied, 10 no usable secret file (stay unregistered), other = failure.

FILE (default /run/secrets/twgs.env, or $TWGS_SECRET_FILE) is a dotenv file; the values are never printed
and never written anywhere but the Wine registry. TWGS must be stopped. Writes a temporary REGEDIT4 file
under /dev/shm (removed in a finally block) and imports it with the 32-bit regedit, so the keys land under
HKLM\\Software\\Wow6432Node like the base import does.
"""
import os
import subprocess
import sys

KEY = r'HKEY_LOCAL_MACHINE\Software\Wow6432Node\Epic Interactive Strategy\Trade Wars 2002 Game Server\Configuration'
# TWGS_Key is the registration "key" (the site name, registry RegHost; the Register tab calls it "TWGS Registration
# Key") and Lite_Code the registration code (RegCode). Together they unlock the 4-node "TWGS Lite" tier.
# TWv3_Code (Trade Wars 2002 v3 code) is NOT applied: TW2002 registration was removed in v3.14 ("Only TWGS need
# be registered now") and the Register tab has no field for it; writing TWReg changes nothing observable.
DEFAULT_MAP = 'RegCode=Lite_Code,RegHost=TWGS_Key'


def read_env(path):
    out = {}
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            line = line.rstrip('\r\n')
            if not line.strip() or line.lstrip().startswith('#') or '=' not in line:
                continue
            k, _, v = line.partition('=')
            k = k.strip()
            if k.startswith('export '):
                k = k[7:].strip()
            v = v.strip()
            if len(v) >= 2 and v[0] == v[-1] and v[0] in '"\'':
                v = v[1:-1]
            out[k] = v
    return out


def esc(v):
    return v.replace('\\', '\\\\').replace('"', '\\"')


def main(argv):
    secret = os.environ.get('TWGS_SECRET_FILE', '/run/secrets/twgs.env')
    mapping = DEFAULT_MAP
    i = 0
    while i < len(argv):
        if argv[i] == '--secret':
            secret = argv[i + 1]; i += 2
        elif argv[i] == '--map':
            mapping = argv[i + 1]; i += 2
        else:
            print('usage: twgs-register.py [--secret FILE] [--map REG=VAR,...]', file=sys.stderr); return 2
    try:
        env = read_env(secret)
    except OSError:
        env = {}
    if not all(env.get(v) for v in (p.partition('=')[2] for p in mapping.split(','))):
        return 10
    lines = ['REGEDIT4', '', '[%s]' % KEY]
    names = []
    for pair in mapping.split(','):
        reg, _, var = pair.partition('=')
        lines.append('"%s"="%s"' % (reg, esc(env[var])))
        names.append(reg)
    tmp = '/dev/shm/twgs-reg.%d.reg' % os.getpid()
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, 'w', encoding='latin-1', newline='') as f:
            f.write('\r\n'.join(lines) + '\r\n')
        r = subprocess.run(['xvfb-run-wine', 'wine', r'C:\windows\syswow64\regedit.exe', '/S',
                            'Z:' + tmp.replace('/', '\\')], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(['wineserver', '-w'])
    finally:
        os.unlink(tmp)
    if r.returncode != 0:
        print('twgs-register: regedit failed (%d)' % r.returncode, file=sys.stderr)
        return 4
    print('twgs-register: wrote registry values: %s' % ', '.join(names))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
