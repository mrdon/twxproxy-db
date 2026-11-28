#!/usr/bin/env python3
"""Static lint for Source/TWX27/core/**/*.pas (CLAUDE.md rules 5 and 7).  Stdlib only.

    python3 tests/lint/lint_core.py [--src-root Source/TWX27] [--json] [--baseline FILE | --write-baseline FILE]

Rules
  A  forbidden units: a core unit's `uses` (interface or implementation) must not name any unit in
     FORBIDDEN_UNITS (a `Vcl.`/`Winapi.`/`System.` style scope prefix is ignored).  Every IFDEF branch is
     scanned (a guarded `Windows` in core is still a finding; move it to plat/).
  B  case-exact names: a unit named in `uses` that resolves (case-insensitively) to a .pas file under
     core/, gui/, apps/ or plat/ must be spelled exactly like the file's base name; so must an
     `X in 'path\\file.pas'` path; and the `unit X;` header must equal the file's base name.
  C  raw file APIs (RAW_FILE_APIS) outside FILE_UNITS must go through the path-resolving wrapper.  A
     call is accepted when
       * a WRAPPERS name followed by `(` appears in the same statement (text between the previous and next
         `;`), or
       * the statement's first or last line carries `lint:file-ok <reason>` in a comment, or
       * (Reset/Rewrite/Append only) its file variable was already given to an Assign/AssignFile earlier
         in the same file: the AssignFile call carries the finding, not the open.
     Edit WRAPPERS / FILE_UNITS / RAW_FILE_APIS below to change the idiom.

Parser: comments `{}` `(* *)` `//`, string literals and compiler directives are blanked first (offsets and
line numbers preserved); then a token scan reads `uses` clauses incl. multi-line and `X in 'f'` forms.
Heuristics / limitations (Rule C): declarations (`procedure TFoo.LoadFromFile(`) are skipped; method calls
`obj.Reset`, `obj.Assign(x)`, `obj.Append(x)` are skipped (only bare Reset/Rewrite/Append with
parentheses, and bare Assign with two or more arguments, count as the old file API); a bare Append(x)
inside a class that defines its own Append would be a false positive (add the marker).  Statement extent
is the `;`-to-`;` span, so `if X then AssignFile(...) else ...` shares one statement.  {$INCLUDE} files
are not followed; {$IFDEF} conditions are not evaluated.  Other-unit helpers named like the APIs
(`TWXFiles.FileExists`) are skipped because they are dotted calls except for SysUtils/System/Classes.

Baseline: findings are keyed rule|file|what|source-line-text (line numbers are not part of the key, so
unrelated edits do not churn it); the baseline stores counts per key.  With --baseline, only findings
exceeding their baseline count fail the run.  Exit 0 = clean, 1 = findings (new ones with --baseline).
"""
import argparse, bisect, collections, json, os, re, sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))

FORBIDDEN_UNITS = ["Forms", "Controls", "Dialogs", "Graphics", "Windows", "Messages", "ScktComp", "ExtCtrls",
                   "StdCtrls", "ComCtrls", "Menus", "ShellAPI", "MMSystem", "Registry", "WinSock", "Buttons"]
RAW_FILE_APIS = ["AssignFile", "Assign", "Reset", "Rewrite", "Append", "FileExists", "DirectoryExists", "FileOpen",
                 "FileCreate", "TFileStream.Create", "TIniFile.Create", "TMemIniFile.Create", "LoadFromFile",
                 "SaveToFile", "FindFirst", "DeleteFile", "RenameFile", "CreateDir", "ForceDirectories",
                 "RemoveDir", "GetCurrentDir", "SetCurrentDir", "ChDir", "MkDir"]
WRAPPERS = ["ResolvePath", "ResolveCreatePath"]
FILE_UNITS = ["core/TWXFiles.pas"]     # relative to --src-root, the only units allowed raw file access
PROJECT_DIRS = ["core", "gui", "apps", "plat"]
METHOD_ONLY = {"LoadFromFile", "SaveToFile"}      # always `obj.X(`
BARE_OK_QUALIFIERS = {"sysutils", "system", "classes"}
MARKER = re.compile(r"lint:file-ok\s+\S")
DECL_WORDS = {"function", "procedure", "constructor", "destructor", "operator"}


# ---------------------------------------------------------------- lexing
def mask(src):
    """Return (masked, directives, strings): comments/strings/directives blanked, newlines kept.
    directives = [(offset, text)], strings = {offset_of_open_quote: text_without_quotes}."""
    n = len(src)
    out = list(src)
    directives, strings = [], {}

    def blank(a, b):
        for k in range(a, min(b, n)):
            if out[k] not in "\r\n":
                out[k] = " "
    i = 0
    while i < n:
        c = src[i]
        if c == "{":
            j = src.find("}", i)
            j = n - 1 if j < 0 else j
            if src.startswith("{$", i):
                directives.append((i, src[i + 2:j].strip()))
            blank(i, j + 1)
            i = j + 1
        elif c == "(" and src.startswith("(*", i):
            j = src.find("*)", i + 2)
            j = n - 2 if j < 0 else j
            if src.startswith("(*$", i):
                directives.append((i, src[i + 3:j].strip()))
            blank(i, j + 2)
            i = j + 2
        elif c == "/" and src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j < 0 else j
            blank(i, j)
            i = j
        elif c == "'":
            j = i + 1
            while j < n and src[j] not in "\r\n":
                if src[j] == "'":
                    if j + 1 < n and src[j + 1] == "'":
                        j += 2
                        continue
                    break
                j += 1
            strings[i] = src[i + 1:j].replace("''", "'")
            blank(i + 1, j)
            i = j + 1
        else:
            i += 1
    return "".join(out), directives, strings


TOKEN = re.compile(r"[A-Za-z_&][A-Za-z_0-9]*(?:\.[A-Za-z_][A-Za-z_0-9]*)*|'[ ]*'|[;,().:=]|\S")


class Src:
    def __init__(self, text):
        self.text = text
        self.masked, self.directives, self.strings = mask(text)
        self.starts = [0] + [m.end() for m in re.finditer(r"\n", text)]
        self.lines = text.split("\n")
        self.tokens = [(m.group(0), m.start()) for m in TOKEN.finditer(self.masked)]

    def line(self, off):
        return bisect.bisect_right(self.starts, off)      # 1-based

    def rawline(self, ln):
        return self.lines[ln - 1].rstrip("\r") if 0 < ln <= len(self.lines) else ""

    def cond(self, off):
        """innermost active IFDEF-style conditions at offset (informational)."""
        st = []
        for o, d in self.directives:
            if o >= off:
                break
            w = d.split(None, 1)
            k = w[0].lower() if w else ""
            if k in ("ifdef", "ifndef", "if", "ifopt"):
                st.append(d)
            elif k == "else" and st:
                st[-1] = "ELSE of " + st[-1]
            elif k in ("endif", "ifend") and st:
                st.pop()
        return " & ".join(st)


def parse_uses(s):
    """-> list of (name, in_path or None, offset, section)"""
    toks = s.tokens
    impl = next((o for t, o in toks if t.lower() == "implementation"), 1 << 60)
    res, i = [], 0
    while i < len(toks):
        if toks[i][0].lower() == "uses":
            sec = "implementation" if toks[i][1] > impl else "interface"
            i += 1
            while i < len(toks):
                t, o = toks[i]
                if t == ";":
                    break
                if re.match(r"[A-Za-z_]", t):
                    name, path = t, None
                    if i + 2 < len(toks) and toks[i + 1][0].lower() == "in" and toks[i + 2][0].startswith("'"):
                        path = s.strings.get(toks[i + 2][1], "")
                        i += 2
                    res.append((name, path, o, sec))
                i += 1
        i += 1
    return res


def unit_header(s):
    t = s.tokens
    if len(t) >= 2 and t[0][0].lower() == "unit":
        return t[1][0], t[1][1]
    return None


# ---------------------------------------------------------------- rules
def project_units(src_root):
    m = {}
    for d in PROJECT_DIRS:
        for dp, _, fs in os.walk(os.path.join(src_root, d)):
            for f in fs:
                if f.lower().endswith((".pas", ".pp")):
                    m.setdefault(os.path.splitext(f)[0].lower(), set()).add(os.path.splitext(f)[0])
    return m


def strip_scope(name):
    parts = name.split(".")
    return parts[-1] if parts[0].lower() in ("vcl", "winapi", "system", "fmx") and len(parts) > 1 else name


def stmt_extent(s, off):
    a = s.masked.rfind(";", 0, off) + 1
    b = s.masked.find(";", off)
    return a, (len(s.masked) if b < 0 else b)


def call_args(m, pos):
    """top-level argument count of the call whose '(' is at pos."""
    depth, args, i, nonempty = 0, 1, pos, False
    while i < len(m):
        c = m[i]
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return args if nonempty else 0, i
        elif c == "," and depth == 1:
            args += 1
        elif depth >= 1 and not c.isspace() and i > pos:
            nonempty = True
        i += 1
    return args, len(m)


def lint_file(path, rel, src_root, units, findings):
    text = open(path, "rb").read().decode("latin-1")
    s = Src(text)
    base = os.path.splitext(os.path.basename(path))[0]

    def add(rule, off, what, msg):
        ln = s.line(off)
        findings.append(dict(rule=rule, file=rel, line=ln, what=what, message=msg,
                             text=s.rawline(ln).strip(), cond=s.cond(off)))

    h = unit_header(s)
    if h and h[0] != base:
        add("B", h[1], h[0], "unit header `%s` does not match file name `%s` case-exactly" % (h[0], base))
    for name, ipath, off, sec in parse_uses(s):
        bare = strip_scope(name)
        if bare.lower() in (u.lower() for u in FORBIDDEN_UNITS):
            add("A", off, bare, "forbidden unit `%s` in %s uses (core must not depend on the LCL/Windows)" % (name, sec))
        actual = units.get(name.lower())
        if actual and name not in actual:
            add("B", off, name, "uses `%s` but the file is `%s.pas` (case-exact names)" % (name, sorted(actual)[0]))
        if ipath:
            fb = os.path.splitext(re.split(r"[\\/]", ipath)[-1])[0]
            act = units.get(fb.lower())
            if act and fb not in act:
                add("B", off, ipath, "`in '%s'` but the file is `%s.pas`" % (ipath, sorted(act)[0]))
    if rel in FILE_UNITS:
        return
    m = s.masked
    assigned = set()
    names = sorted(RAW_FILE_APIS, key=len, reverse=True)
    pat = re.compile(r"(?<![A-Za-z0-9_])(" + "|".join(re.escape(n).replace(r"\.", r"\s*\.\s*") for n in names) + r")\s*\(", re.I)
    wrap = re.compile(r"(?<![A-Za-z0-9_])(?:" + "|".join(WRAPPERS) + r")\s*\(", re.I)
    for mt in pat.finditer(m):
        api = re.sub(r"\s+", "", mt.group(1))
        canon = next(n for n in RAW_FILE_APIS if n.lower() == api.lower())
        a0 = mt.start(1)
        # what precedes: `X.` qualifier or declaration keyword
        pre = m[:a0].rstrip()
        qual = None
        if pre.endswith("."):
            q = re.search(r"([A-Za-z_][A-Za-z_0-9]*)\s*\.$", pre)
            qual = q.group(1).lower() if q else "?"
        elif canon in METHOD_ONLY:
            pass
        # declaration: keyword (+ optional TFoo.) just before the name
        dm = re.search(r"([A-Za-z_]+)\s+(?:[A-Za-z_][A-Za-z_0-9]*\s*\.\s*)?$", m[max(0, a0 - 80):a0])
        if dm and dm.group(1).lower() in DECL_WORDS:
            continue
        if "." in canon:                       # TFileStream.Create etc.
            pass
        elif canon in METHOD_ONLY:
            if qual is None:
                continue
        else:
            if qual is not None and qual not in BARE_OK_QUALIFIERS:
                continue
        paren = mt.end() - 1
        nargs, _ = call_args(m, paren)
        if canon == "Assign" and (qual is not None or nargs < 2):
            continue
        if canon in ("Reset", "Rewrite", "Append") and qual is not None:
            continue
        sa, sb = stmt_extent(s, a0)
        first = m[paren + 1:paren + 80]
        fv = re.match(r"\s*([A-Za-z_][A-Za-z_0-9.]*)", first)
        var = fv.group(1).lower() if fv else None
        ln1, ln2 = s.line(sa + (len(m[sa:sb]) - len(m[sa:sb].lstrip()))), s.line(sb)
        marked = any(MARKER.search(s.rawline(l)) for l in {ln1, ln2, s.line(a0)})
        if canon in ("AssignFile", "Assign") and var:
            assigned.add(var)
        if canon in ("Reset", "Rewrite", "Append"):
            if var in assigned or marked:
                continue
            add("C", a0, canon, "`%s(%s...)` on a file variable never assigned in this file (route the open through ResolvePath)" % (canon, var or ""))
            continue
        if marked or wrap.search(m[sa:sb]):
            continue
        add("C", a0, canon, "raw file API `%s` without %s in the statement (or `// lint:file-ok <reason>`)" % (canon, "/".join(WRAPPERS)))


def run(src_root):
    src_root = os.path.abspath(src_root)
    units = project_units(src_root)
    findings = []
    core = os.path.join(src_root, "core")
    files = []
    for dp, ds, fs in os.walk(core):
        ds.sort()
        for f in sorted(fs):
            if f.lower().endswith((".pas", ".pp")):
                files.append(os.path.join(dp, f))
    for p in files:
        lint_file(p, os.path.relpath(p, src_root).replace(os.sep, "/"), src_root, units, findings)
    findings.sort(key=lambda f: (f["rule"], f["file"], f["line"]))
    return findings, len(files)


def key(f):
    return "|".join((f["rule"], f["file"], f["what"], f["text"]))


def new_vs_baseline(findings, base):
    left = collections.Counter(base)
    new = []
    for f in findings:
        k = key(f)
        if left[k] > 0:
            left[k] -= 1
        else:
            new.append(f)
    return new


def counts(findings):
    by_rule = collections.Counter(f["rule"] for f in findings)
    by_unit = collections.defaultdict(collections.Counter)
    for f in findings:
        by_unit[f["file"]][f["rule"]] += 1
    return dict(by_rule), {u: dict(c) for u, c in sorted(by_unit.items())}


def main():
    ap = argparse.ArgumentParser(description="lint Source/TWX27/core against CLAUDE.md rules 5 and 7")
    ap.add_argument("--src-root", default=os.path.join(REPO, "Source", "TWX27"))
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--baseline", help="fail only on findings not in this baseline")
    ap.add_argument("--write-baseline", metavar="FILE")
    a = ap.parse_args()
    findings, nfiles = run(a.src_root)
    if a.write_baseline:
        bl = collections.Counter(key(f) for f in findings)
        br, bu = counts(findings)
        with open(a.write_baseline, "w") as f:
            json.dump(dict(version=1, total=len(findings), by_rule=br, by_unit=bu, findings=dict(sorted(bl.items()))), f, indent=1)
            f.write("\n")
        print("wrote %s: %d findings in %d files, by rule %s" % (a.write_baseline, len(findings), nfiles, br))
        return 0
    shown, known = findings, 0
    if a.baseline:
        base = json.load(open(a.baseline))["findings"]
        shown = new_vs_baseline(findings, base)
        known = len(findings) - len(shown)
    if a.json:
        br, bu = counts(findings)
        print(json.dumps(dict(files=nfiles, total=len(findings), new=len(shown), baselined=known, by_rule=br,
                              by_unit=bu, findings=shown), indent=1))
    else:
        titles = {"A": "forbidden units (rule 5)", "B": "case-exact names (rule 7)", "C": "raw file APIs (rule 7)"}
        for r in "ABC":
            fr = [f for f in shown if f["rule"] == r]
            if not fr:
                continue
            print("== Rule %s: %s: %d" % (r, titles[r], len(fr)))
            cur = None
            for f in fr:
                if f["file"] != cur:
                    cur = f["file"]
                    print(" " + cur)
                print("   %s:%d: %s\n       %s%s" % (f["file"], f["line"], f["message"], f["text"],
                                                     ("   [in {$%s}]" % f["cond"]) if f["cond"] else ""))
        print("%d files, %d findings%s" % (nfiles, len(findings),
              (", %d new (not in baseline), %d baselined" % (len(shown), known)) if a.baseline else ""))
    return 1 if shown else 0


if __name__ == "__main__":
    sys.exit(main())
