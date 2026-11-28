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


def by(findings, rule, fn):
    return sorted((f["line"], f["what"]) for f in findings if f["rule"] == rule and f["file"] == "core/" + fn)


class FixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.f, cls.n = L.run(FIX)

    def test_file_count(self):
        self.assertEqual(self.n, 4)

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
        base = json.load(open(BASELINE))["findings"]
        new = L.new_vs_baseline(findings, base)
        print("\nlint_core: %d baselined findings remain (rules 5/7 port debt); %d new" % (len(findings) - len(new), len(new)))
        self.assertEqual(new, [], "\n".join("%s:%d %s" % (f["file"], f["line"], f["message"]) for f in new))


if __name__ == "__main__":
    unittest.main()
