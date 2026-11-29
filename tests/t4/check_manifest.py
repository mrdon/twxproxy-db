#!/usr/bin/env python3
"""T4 manifest check: fixtures/golden/t4/MANIFEST.tsv against the files on disk (stdlib only).

    python3 tests/t4/check_manifest.py [--root fixtures/golden/t4]

Every listed file must exist with the listed size and sha256, and every .dat under wine/ and windows/ must be
listed. Prints `T4 manifest: N files, size and sha256 verified, none unlisted`; exit 1 on any deviation.
(The FPCUnit test TestEverySettingsFileInTheManifest checks existence, size and unlisted files too and then
exercises each file; this adds the sha256 that Pascal's RTL cannot compute.)"""
import argparse, hashlib, os, sys

sys.dont_write_bytecode = True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.path.join("fixtures", "golden", "t4"))
    a = ap.parse_args()
    bad, listed = [], set()
    with open(os.path.join(a.root, "MANIFEST.tsv"), encoding="utf-8") as f:
        rows = [ln.rstrip("\n").split("\t") for ln in f if ln.strip()][1:]
    for rel, size, sha in rows:
        listed.add(rel)
        p = os.path.join(a.root, *rel.split("/"))
        try:
            data = open(p, "rb").read()
        except OSError:
            bad.append("missing: " + rel)
            continue
        if len(data) != int(size):
            bad.append("size %d != %s: %s" % (len(data), size, rel))
        if hashlib.sha256(data).hexdigest() != sha:
            bad.append("sha256 differs: " + rel)
    for sub in ("wine", "windows"):
        for d, _, fs in os.walk(os.path.join(a.root, sub)):
            for n in fs:
                rel = os.path.relpath(os.path.join(d, n), a.root).replace(os.sep, "/")
                if n.lower().endswith(".dat") and rel not in listed:
                    bad.append("unlisted: " + rel)
    if bad:
        print("T4 manifest: FAIL\n  " + "\n  ".join(bad))
        return 1
    print("T4 manifest: %d files, size and sha256 verified, none unlisted" % len(rows))
    return 0


if __name__ == "__main__":
    sys.exit(main())
