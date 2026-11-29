"""Tests for lint_core.py (fixtures in tests/lint/fixtures/tree) and the repo-wide lint against the baseline.

Run: python3 -m unittest discover -s tests/lint   (or pytest tests/lint)"""
import json, os, sys, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import lint_core as L

REPO = os.path.dirname(os.path.dirname(HERE))
FIX = os.path.join(HERE, "fixtures", "tree")
BASELINE = os.path.join(HERE, "baseline.json")


def _baseline():
    with open(BASELINE) as f:
        return json.load(f)["findings"]


def by(findings, rule, fn):
    return sorted((f["line"], f["what"]) for f in findings if f["rule"] == rule and f["file"] == "core/" + fn)


def by_dir(findings, rule, rel):
    return sorted((f["line"], f["what"]) for f in findings if f["rule"] == rule and f["file"] == rel)


class FixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.f, cls.n = L.run(FIX)

    def test_file_count(self):
        self.assertEqual(self.n, 13)      # 8 core + 1 plat unit + 1 app program, 3 followed includes

    def test_rule_a_parser(self):
        # comments/strings are ignored; IFDEF'd Messages, implementation-section ExtCtrls and Wrong's Windows count
        self.assertEqual([w for _, w in by(self.f, "A", "Tricky.pas")], ["Messages", "ExtCtrls"])
        self.assertEqual([w for _, w in by(self.f, "A", "Wrong.pas")], ["Windows"])
        self.assertEqual(by(self.f, "A", "Clean.pas"), [])
        m = [f for f in self.f if f["rule"] == "A" and f["what"] == "Messages"][0]
        self.assertIn("MSWINDOWS", m["cond"])
        self.assertEqual(m["line"], 13)

    def test_rule_b(self):
        self.assertEqual(by(self.f, "B", "Tricky.pas"), [(18, "twxfiles"), (26, "formmain")])
        w = by(self.f, "B", "Wrong.pas")
        self.assertEqual(sorted(x for _, x in w), ["TwxFiles", "wrong"])
        self.assertEqual(by(self.f, "B", "Clean.pas"), [])

    def test_rule_c(self):
        got = by(self.f, "C", "Tricky.pas")
        self.assertEqual([w for _, w in got], ["Rewrite", "AssignFile", "LoadFromFile", "TIniFile.Create", "DirectoryExists"])
        self.assertEqual(by(self.f, "C", "TWXFiles.pas"), [])      # designated unit exempt

    def test_rule_a_lcl_units(self):
        got = [w for _, w in by(self.f, "A", "Lcl.pas")]
        for u in ("LCLIntf", "LCLType", "Interfaces", "LCLProc", "LResources", "LMessages", "Clipbrd", "Printers",
                  "ComCtrls", "Buttons", "StdCtrls", "ExtCtrls", "Menus", "Forms"):
            self.assertIn(u, got)
        self.assertNotIn("Classes", got)
        self.assertNotIn("SysUtils", got)
        self.assertIn("Interfaces", got)            # inside {$IFDEF WINDOWS}: LCL units are never excused

    def test_rule_a_plat_exception(self):
        got = {w: ln for ln, w in by_dir(self.f, "A", "plat/Plat.pas")}
        # allowed: OS units in a Windows branch (IFDEF MSWINDOWS, ELSE of IFNDEF MSWINDOWS)
        for ok in ("Windows", "WinSock2", "Messages"):
            self.assertNotIn(ok, got)
        # flagged: an LCL unit even behind MSWINDOWS, an OS unit in a non-Windows branch, one outside any IFDEF
        self.assertEqual(sorted(got), ["Forms", "LCLIntf", "Registry", "ShellAPI"])
        # plat/ is not subject to rules B and C
        self.assertEqual([f for f in self.f if f["file"].startswith("plat/") and f["rule"] != "A"], [])

    def test_includes_followed(self):
        c = {(f["file"], f["line"], f["what"]) for f in self.f if f["rule"] == "C"}
        self.assertIn(("core/Part.inc", 4, "FileAge"), c)             # attributed to the include file and its line
        self.assertIn(("core/Part3.inc", 1, "DeleteFile"), c)         # nested include (Part2.inc -> Part3.inc)
        self.assertEqual(sum(1 for f in self.f if f["file"] == "core/Part.inc"), 1)   # included twice, linted once
        self.assertFalse([f for f in self.f if "outside" in f["file"] or "Missing" in f["file"]])
        self.assertFalse([f for f in self.f if f["file"] == "core/Part.inc" and f["line"] == 5])   # wrapped call is fine
        # `{$I-}`, `{$I+}`, `{$I %DATE%}`, an include inside a comment and one outside the root are not followed
        self.assertEqual([f["what"] for f in self.f if f["file"] == "core/Inc.pas" and f["rule"] == "C"], ["Reset"])

    def test_rule_c_new_apis(self):
        raw = {w for _, w in by(self.f, "C", "Raw.pas")}
        for api in ("FileAge", "FileGetAttr", "FileSetAttr", "FileSetDate", "FileIsReadOnly", "FileSearch", "fpOpen",
                    "fpStat", "fpAccess", "fpUnlink", "fpRename", "fpMkdir", "fpRmdir", "GetDir", "LoadFromFile",
                    "SaveToFile", "Erase", "Rename", "DiskFree", "AssignFile", "RenameFile", "FileExists"):
            self.assertIn(api, raw, api)
        lines = [ln for ln, _ in by(self.f, "C", "Raw.pas")]
        self.assertEqual(len(lines), 25 + 0, lines)

    def test_rule_c_wrapper_must_cover_the_path_argument(self):
        lines = {ln for ln, _ in by(self.f, "C", "Raw.pas")}
        # accepted: wrapper (optionally under a PChar cast) on every path argument; marker; file var assigned earlier
        for ln in range(29, 39):
            self.assertNotIn(ln, lines, ln)
        # flagged although a wrapper is in the statement: elsewhere, concatenated, nested in another call,
        # only on one of two path arguments, or hidden behind a variable
        for ln in (41, 42, 43, 44, 46):
            self.assertIn(ln, lines, ln)

    def test_rule_c_former_blind_spots(self):
        # Dos.FSearch (a unit-qualified call) and CopyFile/MoveFile (Windows API names) were missed once
        got = by(self.f, "C", "Blind.pas")
        self.assertEqual(got, [(11, "FSearch"), (12, "FSearch"), (13, "CopyFile"), (14, "MoveFile")])

    def test_headless_apps_linted_like_core(self):
        app = [(f["rule"], f["line"], f["what"]) for f in self.f if f["file"] == "apps/twxpd/twxpd.lpr"]
        self.assertEqual(sorted(app), [("A", 4, "Forms"), ("C", 6, "FileExists")])
        # the GUI program (apps/twxproxy) and gui/ are out of scope
        self.assertFalse([f for f in self.f if f["file"].startswith(("apps/twxproxy/", "gui/"))])

    def test_file_ok_markers_listed(self):
        _, _, mk = L.run(FIX, True)
        got = {(m["file"], m["line"]) for m in mk}
        self.assertEqual(got, {("core/Part2.inc", 3), ("core/Raw.pas", 38), ("core/Tricky.pas", 46),
                               ("apps/twxpd/twxpd.lpr", 10)})
        self.assertTrue(all(m["reason"] for m in mk))

    def test_baseline_roundtrip(self):
        base = {}
        for f in self.f:
            base[L.key(f)] = base.get(L.key(f), 0) + 1
        self.assertEqual(L.new_vs_baseline(self.f, base), [])
        k = next(iter(base))
        base[k] -= 1
        self.assertEqual(len(L.new_vs_baseline(self.f, base)), 1)

    def test_mask_keeps_offsets(self):
        s = L.Src("a := 'x{y'; { c } // d\n(* e *) b")
        self.assertEqual(len(s.masked), len(s.text))
        self.assertEqual(s.masked.count("\n"), 1)
        self.assertEqual([t for t, _ in s.tokens], ["a", ":", "=", "'   '", ";", "b"])


class RepoLint(unittest.TestCase):
    def test_no_new_findings(self):
        findings, _ = L.run(os.path.join(REPO, "Source", "TWX27"))
        base = _baseline()
        new = L.new_vs_baseline(findings, base)
        self.assertEqual(_baseline(), {}, "the lint baseline must stay empty")
        self.assertEqual(findings, [], "\n".join("%s:%d %s" % (f["file"], f["line"], f["message"]) for f in findings))
        self.assertEqual(new, [])


if __name__ == "__main__":
    unittest.main()
