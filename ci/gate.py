#!/usr/bin/env python3
"""Phase 1 gate table: reads every result-*.json under a directory (ci/report.py output) and prints one
row per OS/arch. Exit 1 if any row failed or if an expected row is missing.

    python ci/gate.py DIR EXPECTED_NAME [EXPECTED_NAME ...]
"""
import glob
import json
import os
import sys

sys.dont_write_bytecode = True
COLS = ["twxc built", "twxc-lite built", "T1 twxc", "T1 twxc-lite", "lint", "FPCUnit", "T2", "T4", "selftest"]


def main():
    d, expected = sys.argv[1], sys.argv[2:]
    recs = {}
    for p in sorted(glob.glob(os.path.join(d, "**", "ci-result-*.json"), recursive=True)):
        r = json.load(open(p))
        recs[r["name"]] = r
    rows = ["| OS / arch | gate | " + " | ".join(COLS) + " |", "|---|---|" + "---|" * len(COLS)]
    ok = True
    for n in sorted(set(expected) | set(recs)):
        r = recs.get(n)
        if r is None:
            rows.append("| %s | MISSING (job failed before reporting) | " % n + " | ".join("-" for _ in COLS) + " |")
            ok = False
            continue
        ok &= r["ok"]
        cells = []
        for c in COLS:
            i = r["items"].get(c)
            cells.append("-" if i is None else ("%s%s" % ("" if i["ok"] else "FAIL ", i["text"])))
        rows.append("| %s (%s) | %s | %s |" % (n, r["target"], "PASS" if r["ok"] else "FAIL", " | ".join(cells)))
    text = "## Phase 1 gate\n\n" + "\n".join(rows) + "\n"
    text += "\nSkipped inputs and tests (a green row does not cover these; see the job logs):\n"
    any_skip = False
    for n in sorted(recs):
        for sk in recs[n]["skipped"]:
            any_skip = True
            text += "- %s: `%s`\n" % (n, sk)
    if not any_skip:
        text += "- none\n"
    text += "\n**Gate: %s**\n" % ("PASS" if ok else "FAIL")
    print(text)
    sp = os.environ.get("GITHUB_STEP_SUMMARY")
    if sp:
        with open(sp, "a") as f:
            f.write(text)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
