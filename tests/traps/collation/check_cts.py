#!/usr/bin/env python3
"""check_cts.py: compile the collation probes whose .cts the ORIGINAL twxc.exe wrote on native
Windows (windows/probes/cts/, names and labels with punctuation and high-bit bytes) with the port's
twxc and compare byte for byte, header padding bytes 11, 14 and 15 masked as in T1.

  check_cts.py --twxc out/bin/linux-x86_64/twxc [--runner wine]
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PROBES = os.path.normpath(os.path.join(HERE, "..", "probes"))
CTS = os.path.join(HERE, "windows", "probes", "cts")


def mask(b):
    b = bytearray(b)
    for i in (11, 14, 15):
        if len(b) > i:
            b[i] = 0
    return bytes(b)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--twxc", required=True)
    ap.add_argument("--runner", default=None)
    a = ap.parse_args()
    twxc = os.path.abspath(a.twxc)
    bad = 0
    names = sorted(f[:-4] for f in os.listdir(CTS) if f.endswith(".cts"))
    for name in names:
        stage = tempfile.mkdtemp(prefix="twxcts-")
        try:
            os.makedirs(os.path.join(stage, "scripts"))
            shutil.copy(os.path.join(PROBES, name + ".ts"), os.path.join(stage, "scripts", name + ".ts"))
            cmd = ([a.runner] if a.runner else []) + [twxc, "scripts\\%s.ts" % name]
            p = subprocess.run(cmd, cwd=stage, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            out = os.path.join(stage, "scripts", name + ".cts")
            if not os.path.exists(out):
                print("cts: %s: the port wrote no .cts: %s" % (name, p.stdout.decode("latin-1").strip()))
                bad += 1
                continue
            with open(out, "rb") as fh:
                port = fh.read()
            with open(os.path.join(CTS, name + ".cts"), "rb") as fh:
                orig = fh.read()
            if mask(port) != mask(orig):
                print("cts: %s: differs from the original's (%d vs %d bytes)" % (name, len(port), len(orig)))
                bad += 1
        finally:
            shutil.rmtree(stage, ignore_errors=True)
    print("cts: %d of %d collation probe .cts files identical to native Windows twxc.exe (masked 11/14/15)"
          % (len(names) - bad, len(names)))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
