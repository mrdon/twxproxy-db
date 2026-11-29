#!/usr/bin/env python3
"""compare.py: the port's output of run.sh port against the ORIGINAL's committed output (oracle/).

Tolerated (KNOWN, see README.md "File names"): the lines about the raw cp1252 name on disk (`raw\\xE9.txt`,
directory `draw\\xE9`, script `r\\xE9.ts`), a name that is not valid UTF-8: the port finds it by its own
bytes (exact match first) and lists it with them; the original (Wine) shows it as '?' and cannot open it.
Everything else must be byte-identical; the listing is compared for the lines with high-bit, '?' or '~'
characters (the two programs' scripts directories hold different other files)."""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
PORT = os.path.join(HERE, "..", "..", "..", "out", "traps", "filenames", "port")
KNOWN = {"E6 ", "R6 ", "D1 ["}


def lines(p):
    return open(p, "rb").read().split(b"\r\n")


def special(term):
    return [l for l in term.split(b"\r\n") if any(c > 127 or c in b"?~" for c in l)]


bad = 0
o, p = lines(os.path.join(HERE, "oracle", "fn-out.txt")), lines(os.path.join(PORT, "fn-out.txt"))
for i in range(max(len(o), len(p))):
    a = o[i] if i < len(o) else b"(none)"
    b = p[i] if i < len(p) else b"(none)"
    if a != b:
        known = any(a.startswith(k.encode()) for k in KNOWN)
        bad += not known
        print("%s fn-out line %d: oracle %r port %r" % ("KNOWN" if known else "DIFF", i + 1, a, b))
for f in ("new-files.txt",):
    if open(os.path.join(HERE, "oracle", f), "rb").read() != open(os.path.join(PORT, f), "rb").read():
        bad += 1
        print("DIFF %s" % f)
so = special(open(os.path.join(HERE, "oracle", "listing.term"), "rb").read())
sp = special(open(os.path.join(PORT, "listing.term"), "rb").read())
for a, b in zip(so, sp):
    if a != b:
        known = b"r?.ts" in a
        bad += not known
        print("%s listing: oracle %r port %r" % ("KNOWN" if known else "DIFF", a, b))
if len(so) != len(sp):
    bad += 1
    print("DIFF listing: %d vs %d special lines" % (len(so), len(sp)))
print("file names: %d unexpected difference(s)" % bad)
sys.exit(1 if bad else 0)
