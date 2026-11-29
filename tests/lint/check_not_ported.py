#!/usr/bin/env python3
"""check_not_ported.py: every NotPorted(...) call under Source/TWX27 has a line in docs/not-ported.md and
every such line names a call that exists (CLAUDE.md rule 3). Stdlib only; part of `make test`.

    python3 tests/lint/check_not_ported.py [--root REPO]

Calls: `NotPorted(<expr>)` in .pas/.lpr/.inc files under Source/TWX27/{core,plat,apps,gui} (comments and the
declaration skipped). The argument is rendered as its string literals with every non-literal part (e.g.
`IntToStr(ProcessID)`) replaced by a placeholder.

Lines: in docs/not-ported.md, the bullets BEFORE the first `## ` heading that start with a backticked name
("- `name`, `name2`: where, why, plan"); the backticked names before the first ": " are the call names.
Other bullets (prose such as the list of dead forms) and the later sections ("By design", "Known
deviations") are not NotPorted lines. In a name, `...` and `<anything>` match any text, and a name matches a
call when it matches the start of the call's text, so `script window ...` covers every script-window call.
"""
import argparse
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
DIRS = ["core", "plat", "apps", "gui"]
PH = "\x00"   # placeholder for a non-literal part of the argument


def strip_comments(src):
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c == "'":
            j = i + 1
            while j < n and not (src[j] == "'" and src[j + 1:j + 2] != "'"):
                j += 2 if src[j] == "'" else 1
            out.append(src[i:j + 1])
            i = j + 1
        elif src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif c == "{":
            j = src.find("}", i)
            j = n if j < 0 else j + 1
            out.append("\n" * src.count("\n", i, j))   # keep line numbers
            i = j
        elif src.startswith("(*", i):
            j = src.find("*)", i)
            j = n if j < 0 else j + 2
            out.append("\n" * src.count("\n", i, j))
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out)


def render(arg):
    """'a ' + IntToStr(X) + ' b' -> 'a \\0 b'"""
    text, i, n = "", 0, len(arg)
    expr = False
    while i < n:
        if arg[i] == "'":
            j = i + 1
            lit = ""
            while j < n:
                if arg[j] == "'":
                    if arg[j + 1:j + 2] == "'":
                        lit += "'"
                        j += 2
                        continue
                    break
                lit += arg[j]
                j += 1
            text += lit
            i = j + 1
        elif arg[i] in " +\t\r\n":
            i += 1
        else:
            depth = 0
            while i < n and not (depth == 0 and arg[i] in "+"):
                depth += arg[i] == "("
                depth -= arg[i] == ")"
                i += 1
            if not expr or not text.endswith(PH):
                text += PH
    return text


def calls(root):
    found = []
    for d in DIRS:
        for dp, ds, fs in os.walk(os.path.join(root, "Source", "TWX27", d)):
            ds.sort()
            for f in sorted(fs):
                if not f.lower().endswith((".pas", ".lpr", ".inc", ".pp")):
                    continue
                p = os.path.join(dp, f)
                src = strip_comments(open(p, "rb").read().decode("latin-1"))
                for m in re.finditer(r"(?<![A-Za-z0-9_.])NotPorted\s*\(", src):
                    pre = src[max(0, m.start() - 20):m.start()]
                    if re.search(r"procedure\s+$", pre, re.I):
                        continue
                    i, depth = m.end(), 1
                    while i < len(src) and depth:
                        depth += src[i] == "("
                        depth -= src[i] == ")"
                        i += 1
                    line = src.count("\n", 0, m.start()) + 1
                    found.append((os.path.relpath(p, root), line, render(src[m.end():i - 1])))
    return found


def doc_names(root):
    names = []
    for ln, raw in enumerate(open(os.path.join(root, "docs", "not-ported.md"), encoding="utf-8"), 1):
        if raw.startswith("## "):
            break
        if not raw.startswith("- `"):
            continue
        head = raw[2:]
        # the backticked names before the first ': ' outside backticks
        out, i, inb = [], 0, False
        cur = ""
        while i < len(head):
            c = head[i]
            if c == "`":
                if inb:
                    out.append(cur)
                    cur = ""
                inb = not inb
            elif inb:
                cur += c
            elif head.startswith(": ", i):
                break
            i += 1
        names += [(ln, n) for n in out]
    return names


def pattern(name):
    parts = re.split(r"(\s*\.\.\.\s*|<[^>]*>)", name)
    return re.compile("".join(".*?" if p.strip() == "..." or p.startswith("<") else re.escape(p) for p in parts), re.S)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=REPO)
    a = ap.parse_args()
    cs, ns = calls(a.root), doc_names(a.root)
    pats = [(ln, n, pattern(n)) for ln, n in ns]
    bad = []
    used = set()
    for f, line, text in cs:
        hit = [(ln, n) for ln, n, p in pats if p.match(text.replace(PH, "<expr>"))]
        if not hit:
            bad.append("%s:%d NotPorted(%r) has no line in docs/not-ported.md" % (f, line, text.replace(PH, "<expr>")))
        used.update(hit)
    for ln, n in ns:
        if (ln, n) not in used:
            bad.append("docs/not-ported.md:%d `%s` matches no NotPorted(...) call in Source/TWX27" % (ln, n))
    for b in bad:
        print(b)
    print("not-ported: %d NotPorted calls, %d documented names, %d problem(s)" % (len(cs), len(ns), len(bad)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
