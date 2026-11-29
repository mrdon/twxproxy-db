"""pytest wrapper for T1: runs compare.py against out/bin/linux-x86_64/twxc (the full-core product build).

Skips (not passes) when the binary does not exist.  Run inside the toolchain container (repo at /work)."""
import json, os, subprocess, sys, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
TWXC = os.path.join(REPO, "out", "bin", "linux-x86_64", "twxc")


class T1Linux(unittest.TestCase):
    @unittest.skipUnless(os.path.isfile(TWXC), "T1 SKIPPED: %s does not exist (build with `make -f build.mk all`)" % TWXC)
    def test_corpus_matches_goldens(self):
        out = os.path.join(REPO, "out", "t1")
        p = subprocess.run([sys.executable, os.path.join(HERE, "compare.py"), "--twxc", TWXC, "--out", out],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        rep = json.load(open(os.path.join(out, "report.json")))
        self.assertEqual(p.returncode, 0, p.stdout[-4000:])
        self.assertEqual(rep["passed"], rep["total"])


if __name__ == "__main__":
    unittest.main()
