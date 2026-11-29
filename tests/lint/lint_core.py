#!/usr/bin/env python3
"""Static lint for Source/TWX27/core/**/*.pas, plat/**/*.pas and the headless programs apps/{twxpd,twxc,twxdump}
(CLAUDE.md rules 5 and 7; apps are linted like core: APP_DIRS).  Stdlib only.

    python3 tests/lint/lint_core.py [--src-root Source/TWX27] [--json] [--baseline FILE | --write-baseline FILE]

Rules
  A  forbidden units: a unit's `uses` (interface or implementation) must not name any unit in
     FORBIDDEN_UNITS = LCL_UNITS (everything in the LCL package namespace: Forms, Controls, LCLIntf, LCLType,
     LCLProc, Interfaces, LResources, LMessages, ExtCtrls, ComCtrls, StdCtrls, Menus, Buttons, Clipbrd,
     Printers ...) + OS_UNITS (Windows, Messages, ShellAPI, MMSystem, Registry, WinSock, WinSock2, ScktComp,
     ...); a `Vcl.`/`Winapi.`/`System.` style scope prefix is ignored.  Every IFDEF branch is scanned (a
     guarded `Windows` in core is still a finding; move it to plat/).  plat/ is scanned for this rule only
     and has ONE documented exception: an OS unit (OS_UNITS, never an LCL unit) named inside a
     Windows-conditional ({$IFDEF MSWINDOWS}, {$IF DEFINED(WINDOWS)}, the {$ELSE} of {$IFNDEF MSWINDOWS}, ...)
     is allowed, because plat/ is where the platform split lives.
  B  case-exact names: a unit named in `uses` that resolves (case-insensitively) to a .pas file under
     core/, gui/, apps/ or plat/ must be spelled exactly like the file's base name; so must an
     `X in 'path\\file.pas'` path; and the `unit X;` header must equal the file's base name.
  C  raw file APIs (RAW_FILE_APIS, PATH_ARGS) outside FILE_UNITS must go through the path-resolving wrapper.
     A call is accepted when
       * EVERY path argument of the call (PATH_ARGS: argument 0 unless listed otherwise, e.g. AssignFile's
         argument 1, both arguments of RenameFile/fpRename) IS a WRAPPERS call, `ResolvePath(...)`, possibly
         inside a PChar/String cast: a wrapper elsewhere in the statement does not count, and neither does
         a variable that was assigned from one; or
       * the statement's first or last line carries `lint:file-ok <reason>` in a comment (every use is
         listed in the summary output), or
       * (Reset/Rewrite/Append/Erase only) its file variable was already given to an Assign/AssignFile
         earlier in the same file: the AssignFile call carries the finding, not the open.
     APIs without a path argument that depend on the process's working directory (GetCurrentDir, GetDir,
     SetCurrentDir, ChDir, DiskFree ...) have no argument a wrapper could cover: they need the marker.
     Edit WRAPPERS / FILE_UNITS / RAW_FILE_APIS / PATH_ARGS below to change the idiom.
  Includes: `{$I file}` / `{$INCLUDE file}` that resolve to a file inside the source root (next to the
     including file, else core/ or plat/) are followed (once per file, recursively) and linted with
     rules A and C; findings are attributed to the include file and its own line numbers.

Parser: comments `{}` `(* *)` `//`, string literals and compiler directives are blanked first (offsets and
line numbers preserved); then a token scan reads `uses` clauses incl. multi-line and `X in 'f'` forms.
Heuristics / limitations (Rule C): declarations (`procedure TFoo.LoadFromFile(`) are skipped; method calls
`obj.Reset`, `obj.Assign(x)`, `obj.Append(x)` are skipped (only bare Reset/Rewrite/Append with
parentheses, and bare Assign with two or more arguments, count as the old file API); a bare Append(x)
inside a class that defines its own Append would be a false positive (add the marker).  Statement extent
is the `;`-to-`;` span, so `if X then AssignFile(...) else ...` shares one statement.  {$IFDEF}
conditions are not evaluated (except for the plat/ OS-unit exception of rule A).  Other-unit helpers named like the APIs
(`TWXFiles.FileExists`) are skipped because they are dotted calls except for SysUtils/System/Classes.

Baseline: findings are keyed rule|file|what|source-line-text (line numbers are not part of the key, so
unrelated edits do not churn it); the baseline stores counts per key.  With --baseline, only findings
exceeding their baseline count fail the run.  Exit 0 = clean, 1 = findings (new ones with --baseline).
"""
import argparse, bisect, collections, json, os, re, sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))

# everything in the Lazarus LCL (and LCL-only helper) namespace that no core unit may touch
LCL_UNITS = ["Forms", "Controls", "Dialogs", "Graphics", "GraphType", "GraphMath", "IntfGraphics", "Interfaces",
             "InterfaceBase", "LCLIntf", "LCLType", "LCLProc", "LCLStrConsts", "LCLVersion", "LCLClasses",
             "LCLTaskDialog", "LCLTranslator", "LMessages", "LResources", "ExtCtrls", "ExtDlgs", "StdCtrls",
             "ComCtrls", "Menus", "Buttons", "Clipbrd", "Printers", "PrintersDlgs", "ActnList", "ImgList",
             "Grids", "CheckLst", "Spin", "Calendar", "MaskEdit", "EditBtn", "ButtonPanel", "FileCtrl",
             "Themes", "Arrow", "ColorBox", "DBCtrls", "DefaultTranslator", "ClipBrd", "StdActns", "Dockbar",
             "LazFileUtils_ui", "AllLCLIntfs", "WSLCLClasses"]
# the Windows / Delphi-VCL API surface
OS_UNITS = ["Windows", "Messages", "ShellAPI", "ShlObj", "MMSystem", "Registry", "WinSock", "WinSock2", "ScktComp",
            "ActiveX", "ComObj", "CommCtrl", "CommDlg", "WinInet", "JwaWindows", "JwaWinSock2"]
FORBIDDEN_UNITS = LCL_UNITS + OS_UNITS
WIN_SYMBOLS = ("MSWINDOWS", "WINDOWS", "WIN32", "WIN64")
RAW_FILE_APIS = ["AssignFile", "Assign", "Reset", "Rewrite", "Append", "Erase", "Rename", "FileExists",
                 "DirectoryExists", "FileOpen", "FileCreate", "FileAge", "FileGetAttr", "FileSetAttr",
                 "FileSetDate", "FileIsReadOnly", "FileSearch", "TFileStream.Create", "TIniFile.Create",
                 "TMemIniFile.Create", "LoadFromFile", "SaveToFile", "FindFirst",
                 "DeleteFile", "RenameFile", "CreateDir", "ForceDirectories", "RemoveDir", "GetTempFileName",
                 "GetCurrentDir", "SetCurrentDir", "GetDir", "ChDir", "MkDir", "RmDir", "DiskFree", "DiskSize",
                 "fpOpen", "fpStat", "fpLStat", "fpAccess", "fpUnlink", "fpRename", "fpMkdir", "fpRmdir",
                 "fpChmod", "fpChown", "fpUtime", "fpReadLink", "fpSymlink", "fpLink", "fpOpenDir", "fpChdir",
                 "fpGetCwd", "FSearch", "CopyFile", "MoveFile"]
# index of the argument(s) that carry a path (default [0]); [] = depends on the working directory only
PATH_ARGS = {"AssignFile": [1], "Assign": [1], "Rename": [1], "RenameFile": [0, 1], "fpRename": [0, 1],
             "CopyFile": [0, 1], "MoveFile": [0, 1],
             "fpSymlink": [0, 1], "fpLink": [0, 1], "GetCurrentDir": [], "GetDir": [], "DiskFree": [],
             "DiskSize": [], "fpGetCwd": [], "GetTempFileName": [], "Erase": []}
WRAPPERS = ["ResolvePath", "ResolveCreatePath"]
CASTS = ["PChar", "PAnsiChar", "String", "AnsiString", "UnicodeString", "UTF8String"]
FILE_UNITS = ["core/TWXFiles.pas"]     # relative to --src-root, the only units allowed raw file access
PROJECT_DIRS = ["core", "gui", "apps", "plat"]
LINT_DIRS = ["core", "plat"]                      # core: rules A B C; plat: rule A only (see docstring)
# the headless programs (rules A B C like core, kind 'app'; their .lpr files too). Not apps/twxproxy (the
# LCL GUI program) and not gui/. Exceptions are `lint:file-ok <reason>` markers in the source (listed in
# the summary output), e.g. twxpd's program directory = the working directory.
APP_DIRS = ["apps/twxpd", "apps/twxc", "apps/twxdump"]
FILE_FAMILY = {"Reset", "Rewrite", "Append", "Erase"}   # operate on a file variable assigned elsewhere
METHOD_ONLY = {"LoadFromFile", "SaveToFile"}      # always `obj.X(`
BARE_OK_QUALIFIERS = {"sysutils", "system", "classes", "dos", "windows", "baseunix", "unix"}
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


INCLUDE_DIRECTIVE = re.compile(r"^(?:I|INCLUDE)\s+(?:'([^']+)'|(\S+))\s*$", re.I)


def find_include(name, here, src_root):
    """Resolve an include like FPC does for us: next to the including file, else core/ or plat/ (the -Fi path).
    Returns an absolute path inside src_root, or None (outside the repo or not found: not followed)."""
    name = name.replace("\\", "/")
    if name.startswith("%") or os.path.isabs(name):
        return None
    for d in (os.path.dirname(here), os.path.join(src_root, "core"), os.path.join(src_root, "plat")):
        cand = os.path.realpath(os.path.join(d, name))
        if os.path.isfile(cand) and (cand + os.sep).startswith(os.path.realpath(src_root) + os.sep):
            return cand
    return None


def win_guarded(s, off):
    """True when `off` sits in a Windows-only branch: IFDEF/IF naming a Windows symbol (positive), or the
    ELSE of an IFNDEF of one.  Informational for the plat/ exception of rule A."""
    st = []
    for o, d in s.directives:
        if o >= off:
            break
        w = d.split(None, 1)
        k = w[0].lower() if w else ""
        txt = w[1] if len(w) > 1 else ""
        win = bool(re.search(r"\b(?:%s)\b" % "|".join(WIN_SYMBOLS), txt, re.I))
        neg = bool(re.search(r"\bnot\b", txt, re.I))
        if k == "ifdef" or k == "if":
            st.append(win and not neg)
        elif k == "ifndef":
            st.append("ifndef-win" if win else False)      # its ELSE branch is the Windows one
        elif k == "else" and st:
            st[-1] = (True if st[-1] == "ifndef-win" else False)
        elif k in ("endif", "ifend") and st:
            st.pop()
    return any(x is True for x in st)


def arg_spans(m, paren):
    """[(start, end)] of the top-level arguments of the call whose '(' is at `paren`; end offset of ')'."""
    depth, spans, a = 0, [], paren + 1
    for i in range(paren, len(m)):
        c = m[i]
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                if m[a:i].strip():
                    spans.append((a, i))
                return spans, i
        elif c == "," and depth == 1:
            spans.append((a, i))
            a = i + 1
    return spans, len(m)


WRAP_CALL = re.compile(r"^(?:TWXFiles\s*\.\s*)?(?:" + "|".join(WRAPPERS) + r")\s*\(", re.I)
CAST_CALL = re.compile(r"^(?:" + "|".join(CASTS) + r")\s*\(", re.I)


def is_wrapped(arg):
    """the whole argument expression is a wrapper call (casts such as PChar(...) around it are fine)"""
    a = arg.strip()
    while True:
        mt = WRAP_CALL.match(a)
        if mt:
            _, close = arg_spans(a, mt.end() - 1)
            return a[close + 1:].strip() == ""
        mt = CAST_CALL.match(a)
        if not mt:
            return False
        _, close = arg_spans(a, mt.end() - 1)
        if a[close + 1:].strip():
            return False
        a = a[mt.end():close].strip()


def lint_text(path, rel, src_root, units, findings, markers, kind, seen, is_include=False):
    """kind: 'core' (rules A, B, C), 'app' (the headless programs: as core) or 'plat' (rule A with the
    OS-unit exception)."""
    core_like = kind in ("core", "app")
    with open(path, "rb") as fh:
        text = fh.read().decode("latin-1")
    s = Src(text)
    base = os.path.splitext(os.path.basename(path))[0]

    def add(rule, off, what, msg):
        ln = s.line(off)
        findings.append(dict(rule=rule, file=rel, line=ln, what=what, message=msg,
                             text=s.rawline(ln).strip(), cond=s.cond(off)))

    for ln, raw in enumerate(s.lines, 1):
        mk = re.search(r"lint:file-ok\s+(\S.*?)\s*(?:\}|\*\)|$)", raw)
        if mk and ("//" in raw or "{" in raw or "(*" in raw):
            markers.append(dict(file=rel, line=ln, reason=mk.group(1)))
    if not is_include:
        h = unit_header(s)
        if h and core_like and h[0] != base:
            add("B", h[1], h[0], "unit header `%s` does not match file name `%s` case-exactly" % (h[0], base))
    for name, ipath, off, sec in parse_uses(s):
        bare = strip_scope(name)
        low = bare.lower()
        is_lcl = low in (u.lower() for u in LCL_UNITS)
        is_os = low in (u.lower() for u in OS_UNITS)
        if is_lcl or is_os:
            if kind == "plat" and is_os and win_guarded(s, off):
                continue        # documented plat/ exception: OS unit behind a Windows conditional
            add("A", off, bare, "forbidden unit `%s` in %s uses (%s)" % (name, sec,
                "the LCL must stay out of core" if is_lcl else
                "OS units belong in plat/ behind {$IFDEF MSWINDOWS}" if core_like else
                "OS unit outside a Windows conditional in plat/"))
        if not core_like:
            continue
        actual = units.get(name.lower())
        if actual and name not in actual:
            add("B", off, name, "uses `%s` but the file is `%s.pas` (case-exact names)" % (name, sorted(actual)[0]))
        if ipath:
            fb = os.path.splitext(re.split(r"[\\/]", ipath)[-1])[0]
            act = units.get(fb.lower())
            if act and fb not in act:
                add("B", off, ipath, "`in '%s'` but the file is `%s.pas`" % (ipath, sorted(act)[0]))
    # follow include files (rules A and C apply to their content, attributed to the include file)
    if core_like:
        for off, d in s.directives:
            mt = INCLUDE_DIRECTIVE.match(d)
            if not mt:
                continue
            inc = find_include(mt.group(1) or mt.group(2), path, src_root)
            if inc and inc not in seen:
                seen.add(inc)
                lint_text(inc, os.path.relpath(inc, src_root).replace(os.sep, "/"), src_root, units, findings,
                          markers, kind, seen, is_include=True)
    if not core_like or rel in FILE_UNITS:
        return
    m = s.masked
    assigned = set()
    names = sorted(RAW_FILE_APIS, key=len, reverse=True)
    pat = re.compile(r"(?<![A-Za-z0-9_])(" + "|".join(re.escape(n).replace(r"\.", r"\s*\.\s*") for n in names) + r")\s*\(", re.I)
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
        spans, _close = arg_spans(m, paren)
        nargs = len(spans)
        if canon in ("Assign", "Rename") and (qual is not None or nargs < 2):
            continue
        if canon in FILE_FAMILY and qual is not None:
            continue
        sa, sb = stmt_extent(s, a0)
        fv = re.match(r"\s*([A-Za-z_][A-Za-z_0-9.]*)", m[paren + 1:paren + 80])
        var = fv.group(1).lower() if fv else None
        ln1, ln2 = s.line(sa + (len(m[sa:sb]) - len(m[sa:sb].lstrip()))), s.line(sb)
        marked = any(MARKER.search(s.rawline(l)) for l in {ln1, ln2, s.line(a0)})
        if canon in ("AssignFile", "Assign") and var:
            assigned.add(var)
        if canon in FILE_FAMILY:
            if var in assigned or marked:
                continue
            add("C", a0, canon, "`%s(%s...)` on a file variable never assigned in this file (route the open through ResolvePath)" % (canon, var or ""))
            continue
        if marked:
            continue
        idxs = PATH_ARGS.get(canon, [0])
        if not idxs:
            add("C", a0, canon, "`%s` depends on the working directory and has no path argument a wrapper could cover (move it to TWXFiles or add `// lint:file-ok <reason>`)" % canon)
            continue
        bad = [i for i in idxs if i >= nargs or not is_wrapped(m[spans[i][0]:spans[i][1]])]
        if bad:
            add("C", a0, canon, "raw file API `%s`: path argument %s is not a %s(...) call (or `// lint:file-ok <reason>`)" % (
                canon, "/".join(str(i + 1) for i in bad), "/".join(WRAPPERS)))


def run(src_root, with_markers=False):
    src_root = os.path.abspath(src_root)
    units = project_units(src_root)
    findings, markers, seen = [], [], set()
    files = []
    for d in LINT_DIRS + APP_DIRS:
        kind = "app" if d in APP_DIRS else d
        for dp, ds, fs in os.walk(os.path.join(src_root, d)):
            ds.sort()
            for f in sorted(fs):
                if f.lower().endswith((".pas", ".pp") + ((".lpr",) if kind == "app" else ())):
                    files.append((os.path.join(dp, f), kind))
    for p, kind in files:
        lint_text(p, os.path.relpath(p, src_root).replace(os.sep, "/"), src_root, units, findings, markers, kind, seen)
    findings.sort(key=lambda f: (f["rule"], f["file"], f["line"]))
    markers.sort(key=lambda x: (x["file"], x["line"]))
    if with_markers:
        return findings, len(files) + len(seen), markers
    return findings, len(files) + len(seen)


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
    ap = argparse.ArgumentParser(description="lint Source/TWX27/core and plat against CLAUDE.md rules 5 and 7")
    ap.add_argument("--src-root", default=os.path.join(REPO, "Source", "TWX27"))
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--baseline", help="fail only on findings not in this baseline")
    ap.add_argument("--write-baseline", metavar="FILE")
    a = ap.parse_args()
    findings, nfiles, markers = run(a.src_root, True)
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
                              by_unit=bu, file_ok_markers=markers, findings=shown), indent=1))
    else:
        titles = {"A": "forbidden units: LCL / OS (rule 5)", "B": "case-exact names (rule 7)", "C": "raw file APIs (rule 7)"}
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
        print("lint:file-ok markers in linted files: %d%s" % (len(markers), ":" if markers else ""))
        for mk in markers:
            print("  %s:%d  %s" % (mk["file"], mk["line"], mk["reason"]))
    return 1 if shown else 0


if __name__ == "__main__":
    sys.exit(main())
