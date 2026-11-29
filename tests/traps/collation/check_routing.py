#!/usr/bin/env python3
"""check_routing.py: every core unit that calls one of the locale-dependent RTL routines TWXCollate
replaces must have TWXCollate in its `uses` AFTER SysUtils, StrUtils and Classes, so that the name
resolves to TWXCollate (unit shadowing; see TWXCollate.pas). Units listed in EXEMPT are reported,
not failed, with the reason.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CORE = os.path.normpath(os.path.join(HERE, "..", "..", "..", "Source", "TWX27", "core"))
NAMES = ["AnsiCompareStr", "AnsiCompareText", "AnsiSameStr", "AnsiSameText", "AnsiUpperCase",
         "AnsiLowerCase", "AnsiPos", "StringReplace", "AnsiContainsText", "ContainsText"]
SHADOWED = {"sysutils", "strutils", "classes"}
EXEMPT = {
    # compile-time only: source lines can hold no NUL (the text ends at #0) and the patterns are
    # case-insensitive ASCII, so Delphi's and FPC's StringReplace agree; T1 checks the output
    "ScriptCmp.pas": "compiler: no observable difference (T1)",
    # owned by another worker at the time: ContainsText(InString, #27'[0n'), StringReplace with
    # rfIgnoreCase on server text and addresses; differs only after an embedded NUL
    "TCP.pas": "not routed yet: differs only for server text with an embedded NUL",
    # outside this change's files: StringReplace(Text, #10, '') of script window text
    "TWXGUIIntf.pas": "not routed yet: differs only for window text with an embedded NUL",
}


def strip_comments(t):
    """Pascal source with comments removed and string literals emptied"""
    out, i, n = [], 0, len(t)
    while i < n:
        c = t[i]
        if c == "{":
            j = t.find("}", i)
            i = n if j < 0 else j + 1
            out.append(" ")
        elif t.startswith("(*", i):
            j = t.find("*)", i)
            i = n if j < 0 else j + 2
            out.append(" ")
        elif t.startswith("//", i):
            j = t.find("\n", i)
            i = n if j < 0 else j
        elif c == "'":
            j = i + 1
            while j < n:
                if t[j] == "'":
                    if j + 1 < n and t[j + 1] == "'":
                        j += 2
                        continue
                    break
                j += 1
            out.append("''")
            i = j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


def main():
    bad = 0
    for f in sorted(os.listdir(CORE)):
        if not f.endswith(".pas") or f == "TWXCollate.pas":
            continue
        with open(os.path.join(CORE, f), encoding="latin-1") as fh:
            t = strip_comments(fh.read())
        used = sorted({n for n in NAMES if re.search(r"(?<![\w.])%s\s*\(" % n, t, re.I)})
        if not used:
            continue
        units = []
        for m in re.finditer(r"\buses\b(.*?);", t, re.S | re.I):
            units += [u.strip().lower() for u in m.group(1).split(",")]
        if "twxcollate" in units:
            last = max(i for i, u in enumerate(units) if u == "twxcollate")
            late = [u for u in units[last + 1:] if u in SHADOWED]
            if not late:
                print("routing: %s -> TWXCollate (%s)" % (f, ", ".join(used)))
                continue
            print("routing: %s: %s listed after TWXCollate" % (f, ", ".join(late)))
            bad += 1
        elif f in EXEMPT:
            print("routing: %s not routed (%s): %s" % (f, ", ".join(used), EXEMPT[f]))
        else:
            print("routing: %s calls %s without TWXCollate in uses" % (f, ", ".join(used)))
            bad += 1
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
