#!/usr/bin/env python3
"""T1 runner: compare the PORT's script compiler against the committed oracle goldens.

    python3 tests/t1/compare.py --twxc out/bin/linux-x86_64/twxc [--runner wine] [--out out/t1]
                                [--pack NAME] [--keep] [--timeout 120] [--jobs N]

Run it inside a container that has the repo at /work (it never calls docker itself).

What is reproduced (from tests/golden/make_t1_goldens.py, t1_inner.sh, fixtures/golden/t1/LAYOUT.txt):
  * per pack a stage tree  <stage>/scripts/<copy of the pack source>  plus the pack's overlays
    (twxs27: SupG/SupGInclude -> scripts/SupGInclude; pro211-dist: Extras/XBotCmd.ts -> scripts/XBotCmd.ts);
    PACKS/list_scripts are imported from tests/golden/make_t1_goldens.py, not re-described;
  * cwd = stage root, argument  scripts\\<rel>.ts  (backslashes on every OS), scripts compiled in the
    generator's order, one stage per pack, so earlier outputs stay in the stage exactly as they did for
    the oracle (include lookup can see them);
  * before each compile the script's output files are deleted from the stage: the file the original
    names by truncating at the FIRST '.' of the argument (ls_X.010.ts -> ls_X.cts) and the file named
    after the full stem (ls_X.010.cts).  The port may write either; the one that appears is compared.

Comparison:
  result=ok   port .cts must equal the golden byte for byte except offsets 11, 14, 15 (header padding,
              uninitialised in the Delphi writer).  Reported as "identical" / "identical after padding
              mask" / "different" (first differing offset, sizes, decoded header hint).
  result=fail port must produce NO .cts, and its error text must equal the golden .err.txt after the
              normalisation below.  Error text = compiler stdout (stderr too unless --runner is used,
              because Wine writes noise to stderr).
              Normalisation (nothing else): CRLF/CR -> LF; lines starting "Compiling script" (the
              banner) are dropped; trailing blank lines are dropped; the staging path prefix
              (<stage>/ or <stage>\\) is rewritten to the oracle's "Z:\\s\\".  The golden side is
              normalised the same way (CRLF, banner).
Corpus drift: source sha256 is checked against the manifest (STALE), corpus .ts files absent from the
manifest (NOT_IN_MANIFEST) and manifest rows whose source is gone (NOT_IN_CORPUS) fail the run.  The
golden .cts is also checked against the manifest cts_sha256 (GOLDEN_BAD).
Never writes outside --out (stage dirs live in --out/stage and are removed unless --keep).
Exit status 0 only if every row matches.
"""
import argparse, concurrent.futures as cf, hashlib, importlib.util, json, os, re, shlex, shutil
import signal, subprocess, sys, time

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
GOLD = os.path.join(REPO, "fixtures", "golden", "t1")
MASK = (11, 14, 15)


def _load_gen():
    spec = importlib.util.spec_from_file_location("make_t1_goldens", os.path.join(REPO, "tests", "golden", "make_t1_goldens.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def read_manifest():
    rows = []
    with open(os.path.join(GOLD, "MANIFEST.tsv"), encoding="utf-8") as f:
        hdr = f.readline().rstrip("\n").split("\t")
        for ln in f:
            ln = ln.rstrip("\n")
            if ln:
                rows.append(dict(zip(hdr, ln.split("\t"))))
    return rows


def norm_err(text, stage=None):
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    if stage:
        for p in (stage.rstrip("/") + "/", stage.rstrip("/").replace("/", "\\") + "\\"):
            text = text.replace(p, "Z:\\s\\")
    lines = [l for l in text.split("\n") if not l.startswith("Compiling script")]
    while lines and not lines[-1].strip():
        lines.pop()
    return "\n".join(lines)


def hint(g, p):
    def hdr(b):
        if len(b) < 24:
            return None
        return dict(ver=int.from_bytes(b[12:14], "little"), desc=int.from_bytes(b[16:20], "little"),
                    code=int.from_bytes(b[20:24], "little"))
    gh, ph = hdr(g), hdr(p)
    n = min(len(g), len(p))
    off = next((i for i in range(n) if g[i] != p[i] and i not in MASK), n)
    s = "first diff at offset %d (golden %s, port %s); size golden %d port %d" % (
        off, g[off:off + 1].hex() or "EOF", p[off:off + 1].hex() or "EOF", len(g), len(p))
    if gh and ph:
        diffs = [k for k in gh if gh[k] != ph[k]]
        if diffs:
            s += "; header " + ", ".join("%s golden=%d port=%d" % (k, gh[k], ph[k]) for k in diffs)
        else:
            if off < 24:
                reg = "header"
            elif off < 24 + gh["desc"]:
                reg = "description"
            elif off < 24 + gh["desc"] + gh["code"]:
                reg = "byte code"
            else:
                reg = "param/include/label tables"
            s += "; header equal (version %d desc %d code %d); diff is in %s" % (gh["ver"], gh["desc"], gh["code"], reg)
    elif ph is None:
        s += "; port file shorter than a 24-byte header"
    return s


def copy_overlay(stage_scripts, spec):
    for ov in filter(None, spec.split(";")):
        src, dst = ov.split("=", 1)
        s, d = os.path.join(stage_scripts, src), os.path.join(stage_scripts, dst)
        if os.path.isdir(s):
            shutil.copytree(s, d)
        elif os.path.isfile(s):
            os.makedirs(os.path.dirname(d), exist_ok=True)
            shutil.copy2(s, d)


def run_one(cmd, cwd, timeout, env, merge_stderr):
    posix = os.name == "posix"  # process groups only exist on POSIX; on Windows kill the process itself
    p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT if merge_stderr else subprocess.PIPE, start_new_session=posix)
    try:
        out, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            if posix:
                os.killpg(p.pid, signal.SIGKILL)
            else:
                p.kill()
        except OSError:
            pass
        p.communicate()
        return None, b"", b""
    return p.returncode, out, err or b""


def do_pack(pack, gen, mrows, a, runner):
    srcdir, overlays = gen.PACKS[pack]
    srcabs = os.path.join(REPO, srcdir)
    prefix = srcdir + "/"
    results = []
    by_rel = {}
    for r in mrows:
        by_rel[r["source"][len(prefix):] if r["source"].startswith(prefix) else r["source"]] = r
    corpus = gen.list_scripts(srcabs) if os.path.isdir(srcabs) else []
    stage = os.path.join(a.out_abs, "stage", pack)
    shutil.rmtree(stage, ignore_errors=True)
    os.makedirs(stage)
    sc = os.path.join(stage, "scripts")
    shutil.copytree(srcabs, sc)
    for d, ds, fs in os.walk(stage):
        for n in ds + fs:
            try:
                os.chmod(os.path.join(d, n), 0o755 if n in ds else 0o644)
            except OSError:
                pass
    copy_overlay(sc, overlays)
    env = dict(os.environ, WINEDEBUG="-all")
    portdir = os.path.join(a.out_abs, "port", pack)

    def res(rel, status, ok, detail="", **kw):
        d = dict(pack=pack, rel=rel, expected=by_rel[rel]["result"] if rel in by_rel else None,
                 status=status, ok=ok, detail=detail)
        d.update(kw)
        results.append(d)

    for rel in sorted(set(by_rel) - set(corpus), key=lambda s: s.encode()):
        res(rel, "NOT_IN_CORPUS", False, "manifest row has no source file in the corpus")
    for rel in corpus:
        m = by_rel.get(rel)
        if m is None:
            res(rel, "NOT_IN_MANIFEST", False, "corpus source has no manifest row (golden missing)")
            continue
        if sha(os.path.join(srcabs, rel)) != m["source_sha256"]:
            res(rel, "STALE", False, "source sha256 differs from manifest (corpus drifted; golden is stale)")
            continue
        base = rel[:-3]
        gold_cts = os.path.join(GOLD, pack, base + ".cts")
        gold_err = os.path.join(GOLD, pack, base + ".err.txt")
        argp = "scripts\\" + rel.replace("/", "\\")
        sp = "scripts/" + rel
        c1 = os.path.join(stage, sp.split(".")[0] + ".cts")
        c2 = os.path.join(stage, sp[:-3] + ".cts")
        for c in (c1, c2):
            if os.path.exists(c):
                os.remove(c)
        t = time.time()
        rc, out, err = run_one(runner + [a.twxc_abs, argp], stage, a.timeout, env, merge_stderr=not runner)
        el = round(time.time() - t, 2)
        produced = next((c for c in (c1, c2) if os.path.isfile(c)), None)
        txt_out = out.decode("latin-1")
        if produced:
            pdst = os.path.join(portdir, base + ".cts")
            os.makedirs(os.path.dirname(pdst), exist_ok=True)
            shutil.copyfile(produced, pdst)
        os.makedirs(os.path.dirname(os.path.join(portdir, rel)), exist_ok=True)
        with open(os.path.join(portdir, base + ".out.txt"), "wb") as f:
            f.write(out + (b"" if not err else b"\n--- stderr ---\n" + err))
        kw = dict(seconds=el, exit=rc)
        if rc is None:
            res(rel, "TIMEOUT", False, "compiler did not exit within %ss (killed)" % a.timeout, **kw)
            continue
        if m["result"] == "ok":
            if not produced:
                res(rel, "NO_OUTPUT", False, "no .cts produced (exit %s); output: %s" % (rc, norm_err(txt_out)[:300]), **kw)
                continue
            g, p = open(gold_cts, "rb").read(), open(produced, "rb").read()
            if hashlib.sha256(g).hexdigest() != m["cts_sha256"]:
                res(rel, "GOLDEN_BAD", False, "golden .cts does not match manifest cts_sha256", **kw)
                continue
            if g == p:
                res(rel, "IDENTICAL", True, **kw)
                continue
            if len(g) == len(p):
                gm, pm = bytearray(g), bytearray(p)
                for o in MASK:
                    if o < len(gm):
                        gm[o] = pm[o] = 0
                if gm == pm:
                    res(rel, "MASKED", True, "padding bytes differ only at offsets %s" %
                        [o for o in MASK if g[o] != p[o]], **kw)
                    continue
            res(rel, "DIFFERENT", False, hint(g, p), **kw)
        else:
            if produced:
                res(rel, "UNEXPECTED_CTS", False, "oracle rejected this script but the port produced a .cts (exit %s)" % rc, **kw)
                continue
            want = norm_err(open(gold_err, "rb").read().decode("latin-1"))
            got = norm_err(txt_out, stage)
            if want == got:
                res(rel, "ERR_MATCH", True, **kw)
            else:
                res(rel, "ERR_TEXT", False, "error text differs: golden %r / port %r" % (want[:200], got[:200]), **kw)
    if not a.keep:
        shutil.rmtree(stage, ignore_errors=True)
    return results


GOOD = ("IDENTICAL", "MASKED", "ERR_MATCH")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--twxc", required=True, help="port compiler (or, with --runner, the .exe)")
    ap.add_argument("--runner", default="", help='command prefix, e.g. "wine"')
    ap.add_argument("--out", default=os.path.join(REPO, "out", "t1"))
    ap.add_argument("--pack", action="append", help="limit to a pack (repeatable)")
    ap.add_argument("--keep", action="store_true", help="keep the stage dirs under OUT/stage")
    ap.add_argument("--timeout", type=float, default=120.0, help="per-compile timeout, seconds")
    ap.add_argument("--jobs", type=int, default=5, help="packs compiled in parallel")
    a = ap.parse_args()
    a.out_abs = os.path.abspath(a.out)
    a.twxc_abs = os.path.abspath(a.twxc)
    for bad in (os.path.join(REPO, "corpus"), os.path.join(REPO, "fixtures")):
        if a.out_abs == bad or a.out_abs.startswith(bad + os.sep):
            sys.exit("refusing to write under " + bad)
    if not os.path.isfile(a.twxc_abs):
        sys.exit("compiler not found: %s" % a.twxc_abs)
    runner = shlex.split(a.runner)
    gen = _load_gen()
    man = read_manifest()
    packs = a.pack or list(gen.PACKS)
    for p in packs:
        if p not in gen.PACKS:
            sys.exit("unknown pack %s (known: %s)" % (p, ", ".join(gen.PACKS)))
    shutil.rmtree(os.path.join(a.out_abs, "port"), ignore_errors=True)
    os.makedirs(a.out_abs, exist_ok=True)
    extra = sorted({r["pack"] for r in man} - set(gen.PACKS))
    t0 = time.time()
    with cf.ThreadPoolExecutor(max(1, a.jobs)) as ex:
        futs = {p: ex.submit(do_pack, p, gen, [r for r in man if r["pack"] == p], a, runner) for p in packs}
        allres = {p: f.result() for p, f in futs.items()}
    if os.path.isdir(os.path.join(a.out_abs, "stage")) and not a.keep:
        shutil.rmtree(os.path.join(a.out_abs, "stage"), ignore_errors=True)

    statuses = ["IDENTICAL", "MASKED", "ERR_MATCH", "DIFFERENT", "NO_OUTPUT", "UNEXPECTED_CTS", "ERR_TEXT",
                "TIMEOUT", "STALE", "NOT_IN_MANIFEST", "NOT_IN_CORPUS", "GOLDEN_BAD"]
    short = {"IDENTICAL": "ident", "MASKED": "mask", "ERR_MATCH": "errOK", "DIFFERENT": "diff", "NO_OUTPUT": "noout",
             "UNEXPECTED_CTS": "xcts", "ERR_TEXT": "errTx", "TIMEOUT": "t/o", "STALE": "stale",
             "NOT_IN_MANIFEST": "nomf", "NOT_IN_CORPUS": "nocor", "GOLDEN_BAD": "gbad"}
    print("%-16s %5s %5s | " % ("pack", "rows", "pass") + " ".join("%5s" % short[s] for s in statuses))
    summary, total, passed = {}, 0, 0
    for p in packs:
        rs = allres[p]
        c = {s: sum(1 for r in rs if r["status"] == s) for s in statuses}
        ok = sum(1 for r in rs if r["ok"])
        total += len(rs)
        passed += ok
        summary[p] = dict(rows=len(rs), passed=ok, counts=c)
        print("%-16s %5d %5d | " % (p, len(rs), ok) + " ".join("%5d" % c[s] for s in statuses))
    print("%-16s %5d %5d" % ("TOTAL", total, passed))
    bad = [r for p in packs for r in allres[p] if not r["ok"]]
    for r in bad[:60]:
        print("  FAIL %-15s %s/%s: %s" % (r["status"], r["pack"], r["rel"], r["detail"]))
    if len(bad) > 60:
        print("  ... %d more failures (see report.json)" % (len(bad) - 60))
    if extra:
        print("note: manifest has packs unknown to the generator: %s" % extra)
    print("T1: %d/%d rows match (%.1fs)%s" % (passed, total, time.time() - t0, "" if not bad else "  -> FAIL"))
    with open(os.path.join(a.out_abs, "report.json"), "w") as f:
        json.dump(dict(twxc=a.twxc_abs, runner=a.runner, total=total, passed=passed, ok=not bad and not extra,
                       summary=summary, rows=[r for p in packs for r in allres[p]]), f, indent=1)
    sys.exit(0 if (not bad and not extra and total > 0) else 1)


if __name__ == "__main__":
    main()
