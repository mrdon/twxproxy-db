"""Tests for check_not_ported.py on a small temporary tree (and the repo itself)."""
import os, shutil, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import check_not_ported as C

REPO = os.path.dirname(os.path.dirname(HERE))


class NotPortedCheck(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.root, "Source", "TWX27", "core"))
        os.makedirs(os.path.join(self.root, "docs"))
        self.write("Source/TWX27/core/A.pas",
                   "procedure NotPorted(const Name: string);\n"
                   "begin\n  // NotPorted('in a comment')\n  { NotPorted('in braces') }\n"
                   "  NotPorted('rdtsc');\n  NotPorted('kill: process ' + IntToStr(P) + ' left');\n"
                   "  NotPorted('script window draw: none');\nend;\n")

    def tearDown(self):
        shutil.rmtree(self.root)

    def write(self, rel, text):
        with open(os.path.join(self.root, rel), "w") as f:
            f.write(text)

    def doc(self, lines):
        self.write("docs/not-ported.md", "# Not ported\n\n" + "".join(l + "\n" for l in lines) +
                   "\n## By design\n\n- `not a call`: ignored here\n")

    def test_calls_found_with_lines(self):
        got = [(l, t) for _, l, t in C.calls(self.root)]
        self.assertEqual(got, [(5, "rdtsc"), (6, "kill: process " + C.PH + " left"), (7, "script window draw: none")])

    def test_all_matched(self):
        self.doc(["- `rdtsc`: x", "- `kill: process <pid> left`, `script window ...`: y", "- Prose bullet: `ignored`"])
        sys.argv = ["x", "--root", self.root]
        self.assertEqual(C.main(), 0)

    def test_missing_line_and_stale_line(self):
        self.doc(["- `rdtsc`: x", "- `script window ...`: y", "- `gone`: z"])
        sys.argv = ["x", "--root", self.root]
        self.assertEqual(C.main(), 1)

    def test_repo(self):
        sys.argv = ["x", "--root", REPO]
        self.assertEqual(C.main(), 0)


if __name__ == "__main__":
    unittest.main()
