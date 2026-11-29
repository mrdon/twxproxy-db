#!/usr/bin/env python3
"""Machine check of the converted forms against the ORIGINAL ones (port-plan §7 T8, automated part).

    python3 tests/gui/check_forms.py [--rev e38486e] [--allow tests/gui/form_allowlist.json]
                                     [--out test-results/phase4/form-check.json]

For every form of TWXP.dpr it parses the original .dfm (from git, the pristine upstream tip) and
the port's Source/TWX27/gui/<Form>.lfm, and compares component by component (by name):
  presence, class (with the documented VCL->LCL mapping), parent and position among its siblings
  (this is the menu structure for menu items), every property: geometry, caption/text, hint,
  tab order/stop, visibility, alignment, anchors, fonts, menu shortcuts/checks/defaults, binary
  data (icons, image lists, pictures: compared by hash), and the event handler names.
Every difference must be in the allowlist (tests/gui/form_allowlist.json) with a reason;
anything else fails (exit 1). The per-form summary and every difference (allowed or not) are
written to --out.
"""
import argparse
import fnmatch
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dfmparse  # noqa: E402
from dump_dfm import FORMS, flatten  # noqa: E402

CLASS_MAP = {"TRichEdit": "TMemo"}


def load(rev, form):
    dfm = subprocess.run(["git", "show", "%s:Source/TWX27/%s.dfm" % (rev, form)], check=True,
                         capture_output=True).stdout
    with open("Source/TWX27/gui/%s.lfm" % form, "rb") as f:
        lfm = f.read()
    return flatten(dfmparse.parse_bytes(dfm, "dfm")), flatten(dfmparse.parse_bytes(lfm, "lfm"))


def diff_form(form, orig, port):
    diffs = []
    po = {c["name"]: c for c in port}
    oo = {c["name"]: c for c in orig}
    for c in orig:
        n = c["name"]
        if n not in po:
            diffs.append({"component": n, "kind": "missing", "detail": c["class"]})
            continue
        p = po[n]
        want = CLASS_MAP.get(c["class"], c["class"])
        if p["class"] != want:
            diffs.append({"component": n, "kind": "class", "detail": "%s -> %s" % (c["class"], p["class"])})
        elif p["class"] != c["class"]:
            diffs.append({"component": n, "kind": "class-mapped", "detail": "%s -> %s" % (c["class"], p["class"])})
        if p["parent"] != c["parent"]:
            diffs.append({"component": n, "kind": "parent", "detail": "%s -> %s" % (c["parent"], p["parent"])})
        if p["index"] != c["index"]:
            diffs.append({"component": n, "kind": "order", "detail": "%s -> %s" % (c["index"], p["index"])})
        keys = sorted(set(c["props"]) | set(p["props"]))
        for k in keys:
            a, b = c["props"].get(k, "<absent>"), p["props"].get(k, "<absent>")
            if a != b:
                kind = "event" if k.startswith("On") else "prop"
                diffs.append({"component": n, "kind": kind, "prop": k, "detail": "%r -> %r" % (a, b)})
    for c in port:
        if c["name"] not in oo:
            diffs.append({"component": c["name"], "kind": "extra", "detail": c["class"]})
    return diffs


def allowed(form, d, allow):
    for a in allow:
        if not fnmatch.fnmatch(form, a.get("form", "*")):
            continue
        if not fnmatch.fnmatch(d["component"], a.get("component", "*")):
            continue
        if a.get("kind", "*") != "*" and a["kind"] != d["kind"]:
            continue
        if not fnmatch.fnmatch(d.get("prop", ""), a.get("prop", "*")):
            continue
        return a["reason"]
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rev", default="e38486e")
    ap.add_argument("--allow", default="tests/gui/form_allowlist.json")
    ap.add_argument("--out", default="test-results/phase4/form-check.json")
    a = ap.parse_args()
    with open(a.allow) as f:
        allow = json.load(f)["allow"]
    report = {"rev": a.rev, "forms": {}}
    bad = 0
    for form, used in FORMS.items():
        if not used:
            continue
        orig, port = load(a.rev, form)
        diffs = diff_form(form, orig, port)
        matched = 0
        differing = set()
        for d in diffs:
            r = allowed(form, d, allow)
            d["allowed"] = r is not None
            if r:
                d["reason"] = r
            else:
                bad += 1
            differing.add(d["component"])
        names = {c["name"] for c in port}
        matched = sum(1 for c in orig if c["name"] in names and c["name"] not in differing)
        report["forms"][form] = {
            "components": len(orig),
            "identical": matched,
            "with_differences": len(differing),
            "unallowed": sum(1 for d in diffs if not d["allowed"]),
            "differences": diffs,
        }
        print("%-12s %3d components: %3d identical, %2d with differences (%d not allowlisted)" % (
            form, len(orig), matched, len(differing), report["forms"][form]["unallowed"]))
        for d in diffs:
            print("   %s %-16s %-12s %-14s %s%s" % ("ok " if d["allowed"] else "BAD", d["component"], d["kind"],
                                                d.get("prop", ""), d["detail"][:70],
                                                "  [%s]" % d["reason"][:60] if d["allowed"] else ""))
    os.makedirs(os.path.dirname(a.out), exist_ok=True)
    with open(a.out, "w") as f:
        json.dump(report, f, indent=1)
    print("form check: %s (%d unallowed differences) -> %s" % ("PASS" if bad == 0 else "FAIL", bad, a.out))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
