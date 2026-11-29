#!/usr/bin/env python3
"""Digest the log and output files of one CI job into a JSON record and a step-summary table.

    python ci/report.py --name "macOS arm64" --target darwin-aarch64 [--exe .exe] --log out/ci-test.log
                        --json out/ci-result-<id>.json

Reads (nothing is invented; a missing input is reported as MISSING, never as a pass):
  out/bin/<target>/{twxc,twxc-lite,twxpd,twxdump,twxtests}[.exe]   built?
  out/t1/report.json, out/t1-lite/report.json                        T1 score, twxc (full core) and twxc-lite
  the log                                                           lint, FPCUnit counts, T4 lines, selftest, T2, skips
Exit status 0 when every gate item passed, 1 otherwise (so a job can run this last, with `if: always()`).
"""
import argparse
import json
import os
import re
import sys

sys.dont_write_bytecode = True


def manifest_rows(path):
    """data rows of a committed MANIFEST.tsv (header excluded); -1 when it cannot be read, so nothing matches"""
    try:
        with open(path, encoding="utf-8") as f:
            return sum(1 for ln in f.read().split("\n")[1:] if ln.strip())
    except OSError:
        return -1


def t1(path):
    try:
        with open(path) as f:
            r = json.load(f)
    except (OSError, ValueError):
        return {"ok": False, "text": "MISSING"}
    want = manifest_rows(os.path.join("fixtures", "golden", "t1", "MANIFEST.tsv"))
    ok = bool(r.get("ok")) and r.get("total", 0) == want and r.get("passed", 0) == want
    return {"ok": ok, "text": "%d/%d" % (r.get("passed", 0), r.get("total", 0)) + ("" if r.get("total", 0) == want else " (manifest has %d rows)" % want)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--target", required=True)
    ap.add_argument("--exe", default="")
    ap.add_argument("--log", required=True)
    ap.add_argument("--json", required=True)
    ap.add_argument("--note", default="")
    a = ap.parse_args()
    os.makedirs(os.path.dirname(a.json) or ".", exist_ok=True)
    try:
        with open(a.log, encoding="latin-1") as f:
            log = f.read()
    except OSError:
        log = ""
    log = log.replace("\r\n", "\n")
    b = os.path.join("out", "bin", a.target)

    def built(n):
        return os.path.isfile(os.path.join(b, n + a.exe))

    items = {}
    items["twxc built"] = (built("twxc"), "yes" if built("twxc") else "NO")
    items["twxc-lite built"] = (built("twxc-lite"), "yes" if built("twxc-lite") else "NO")
    r = t1(os.path.join("out", "t1", "report.json"))
    items["T1 twxc"] = (r["ok"], r["text"])
    r = t1(os.path.join("out", "t1-lite", "report.json"))
    items["T1 twxc-lite"] = (r["ok"], r["text"])
    m = re.search(r"^(\d+) files, (\d+) findings, (\d+) new", log, re.M)
    items["lint"] = (bool(m) and m.group(3) == "0", "%s findings, %s new" % (m.group(2), m.group(3)) if m else "MISSING")
    run = re.search(r"Number of run tests:\s+(\d+)", log)
    err = re.search(r"Number of errors:\s+(\d+)", log)
    fail = re.search(r"Number of failures:\s+(\d+)", log)
    if run and err and fail:
        ign = sum(int(x) for x in re.findall(r"^  T\w+ Time:[\d.]+ N:\d+ E:\d+ F:\d+ I:(\d+)", log, re.M))
        items["FPCUnit"] = (int(err.group(1)) == 0 and int(fail.group(1)) == 0 and int(run.group(1)) > 0,
                            "%s run, %s err, %s fail, %d ignored" % (run.group(1), err.group(1), fail.group(1), ign))
    else:
        items["FPCUnit"] = (False, "MISSING (suite did not complete)")
    # T4 must exercise EVERY file of the committed manifest: the expected count is derived from it
    want4 = manifest_rows(os.path.join("fixtures", "golden", "t4", "MANIFEST.tsv"))
    t4 = re.search(r"T4: (\d+) files exercised: (\d+) round-tripped, (\d+) loaded", log)
    if t4:
        n, rt, ld = (int(x) for x in t4.groups())
        ok4 = n == want4 and rt + ld == n and items["FPCUnit"][0]
        items["T4"] = (ok4, "%d/%d files exercised: %d round-tripped, %d loaded" % (n, want4, rt, ld))
    else:
        items["T4"] = (False, "MISSING (manifest has %d files)" % want4)
    items["selftest"] = ("selftest: OK" in log, "OK" if "selftest: OK" in log else "MISSING/FAILED")
    t2 = re.search(r"^T2: (PASS|\d+ FAILURE\(S\))", log, re.M)
    n2 = len(re.findall(r"^T2 dump .* identical", log, re.M))
    items["T2"] = (bool(t2) and t2.group(1) == "PASS", ("%s, %d dump(s) identical" % (t2.group(1), n2)) if t2 else "MISSING")

    skips = sorted({ln.strip() for ln in log.split("\n") if ln.startswith("T2: no oracle")})
    if "run_oracle.sh; skipped)" in log:  # the line can be glued to FPCUnit's own output, so match the tail
        skips.append("traps: arith.ts oracle comparison SKIPPED (out/traps/oracle/arith-out.txt absent; "
                     "tests/traps/run_oracle.sh needs the oracle image)")
    ok = all(v[0] for v in items.values())
    rec = {"name": a.name, "target": a.target, "ok": ok, "note": a.note,
           "items": {k: {"ok": v[0], "text": v[1]} for k, v in items.items()}, "skipped": skips}
    with open(a.json, "w") as f:
        json.dump(rec, f, indent=1)
    out = ["### %s (%s) : %s" % (a.name, a.target, "PASS" if ok else "FAIL"), "", "| item | result | detail |", "|---|---|---|"]
    out += ["| %s | %s | %s |" % (k, "pass" if v[0] else "FAIL", v[1]) for k, v in items.items()]
    if skips:
        out += ["", "Skipped / not run (inputs that exist only locally):"] + ["- `%s`" % s for s in skips]
    if a.note:
        out += ["", a.note]
    text = "\n".join(out) + "\n"
    print(text)
    sp = os.environ.get("GITHUB_STEP_SUMMARY")
    if sp:
        with open(sp, "a") as f:
            f.write(text + "\n")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
