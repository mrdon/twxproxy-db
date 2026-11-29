#!/usr/bin/env python3
"""Generate the T1 (compiler) oracle outputs: every corpus .ts compiled by the ORIGINAL
TWXC.exe (Wine, image twx/twx-original).  Host-side; stdlib only; needs the docker CLI.

    python3 tests/golden/make_t1_goldens.py OUTDIR [--build 2.7.00a|2.6.21a] [--packs a,b] [--jobs N]

Writes  OUTDIR/t1/<pack>/<rel>.cts          oracle output for every script that compiled
        OUTDIR/t1/<pack>/<rel>.err.txt      raw oracle stdout for every script it rejected
        OUTDIR/t1/MANIFEST.tsv              one row per source (see tests/golden/README.md)
        OUTDIR/t1/LAYOUT.txt                the install layout each pack was compiled in

Writing to fixtures/golden/ needs the owner's explicit approval: use `make golden OWNER_APPROVED=yes`.
"""
import argparse, hashlib, os, re, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(REPO, 'tests', 'lib'))
import slots  # noqa: E402  (host-wide limit on Wine containers)
IMAGE = "twx/twx-original"

# pack -> (source dir relative to repo, overlays "src=dst" applied inside the stage Scripts dir)
PACKS = {
    # Extras/XBot.ts says  include "XBotCmd"  (program dir or Scripts\): copy it up like an install would.
    "pro211-dist":     ("corpus/scripts/pro211-dist", "Extras/XBotCmd.ts=XBotCmd.ts"),
    "twxp27-2.7.00a":  ("corpus/scripts/twxp27-2.7.00a", ""),
    "twxp27-2.6.21a":  ("corpus/scripts/twxp27-2.6.21a", ""),
    # SupG scripts say  include "supginclude\x"  but ship the includes in SupG/SupGInclude:
    # a real install copies them up to Scripts\SupGInclude (FetchScript only looks in the
    # program dir and Scripts\).
    "twxs27":          ("corpus/scripts/twxs27", "SupG/SupGInclude=SupGInclude"),
    "source-twx27":    ("Source/TWX27/Scripts", ""),
}
# Packs that are NOT part of the default run (and so not in fixtures/golden/t1 until the owner
# approves them): name them with --packs.  The default set above is unchanged.
OPT_PACKS = {
    # Mombot 5.0.1 source (corpus/scripts/mombot50/UPSTREAM). Pack root = upstream mombot5.0/, whose scripts
    # say  include "source\\include\\x"  (upstream compile-all.sh runs with cwd = that root): staged as
    # scripts\source\include\x, found through <cwd>\scripts\.  No overlays needed.
    "mombot50":        ("corpus/scripts/mombot50", ""),
}
ALL_PACKS = dict(PACKS, **OPT_PACKS)
INC_DIR = re.compile(r"include$", re.I)
INC_RE = re.compile(rb'^\s*include\s+"([^"]*)"', re.I | re.M)


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def list_scripts(src):
    out = []
    for d, dirs, files in os.walk(src):
        dirs.sort()
        for f in files:
            if f.lower().endswith(".ts"):
                out.append(os.path.relpath(os.path.join(d, f), src).replace(os.sep, "/"))
    return sorted(out, key=lambda s: s.encode())


def classify(src, rels):
    """role per script: include-only if it lives in a directory called *Include, or if another
    script of the pack names it in an `include "..."` directive (case-insensitive basename)."""
    refs = {}
    for r in rels:
        with open(os.path.join(src, r), "rb") as f:
            data = f.read()
        for m in INC_RE.finditer(data):
            n = m.group(1).decode("latin-1").replace("\\", "/").split("/")[-1].lower()
            if n.endswith(".ts"):
                n = n[:-3]
            refs.setdefault(n, set()).add(r)
    role = {}
    for r in rels:
        stem = os.path.basename(r)[:-3].lower()
        indir = any(INC_DIR.search(p) for p in r.split("/")[:-1])
        refd = bool(refs.get(stem, set()) - {r})
        role[r] = ("include-only", "dir") if indir else (("include-only", "referenced") if refd else ("script", "-"))
    return role


def run_pack(pack, build, outdir, rawroot, rels):
    src, overlays = ALL_PACKS[pack]
    lst = os.path.join(rawroot, "lists")
    os.makedirs(lst, exist_ok=True)
    with open(os.path.join(lst, pack + ".txt"), "w", newline="\n") as f:
        f.write("\n".join(rels) + "\n")
    out = os.path.join(outdir, "t1", pack)
    raw = os.path.join(rawroot, "raw", pack)
    os.makedirs(out, exist_ok=True)
    os.makedirs(raw, exist_ok=True)
    name = "twxgold-%s-%d" % (pack.replace(".", "_"), os.getpid())
    cmd = ["docker", "run", "--rm", "--name", name,
           "-e", "PACK=" + pack, "-e", "BUILD=" + build, "-e", "OVERLAYS=" + overlays,
           "-e", "HOST_UID=%d" % os.getuid(), "-e", "HOST_GID=%d" % os.getgid(),
           "-v", os.path.join(REPO, src) + ":/pack:ro",
           "-v", lst + ":/list:ro",
           "-v", os.path.join(HERE, "t1_inner.sh") + ":/t1_inner.sh:ro",
           "-v", out + ":/out", "-v", raw + ":/raw",
           "--entrypoint", "/bin/bash", IMAGE, "/t1_inner.sh"]
    with slots.slots(1, 'make_t1_goldens ' + name):
        t = time.time()
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if p.returncode != 0:
        sys.stderr.write("pack %s: docker run failed (%d)\n%s\n" % (pack, p.returncode, p.stdout.decode(errors="replace")))
        raise SystemExit(1)
    return time.time() - t


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("outdir")
    ap.add_argument("--build", default="2.7.00a", choices=["2.7.00a", "2.6.21a"])
    ap.add_argument("--packs", default=",".join(PACKS), help="comma list; default = the committed packs; optional: %s" % ",".join(OPT_PACKS))
    ap.add_argument("--jobs", type=int, default=5)
    a = ap.parse_args()
    outdir = os.path.abspath(a.outdir)
    if os.path.realpath(outdir).startswith(os.path.join(REPO, "fixtures", "golden")) and os.environ.get("OWNER_APPROVED") != "yes":
        sys.exit("refusing to write under fixtures/golden without OWNER_APPROVED=yes (owner approval required)")
    if os.path.exists(os.path.join(outdir, "t1")):
        sys.exit("%s/t1 already exists; remove it first (runs must not mix)" % outdir)
    packs = a.packs.split(",")
    os.makedirs(outdir, exist_ok=True)
    rawroot = tempfile.mkdtemp(prefix=".t1work-", dir=outdir)
    t0 = time.time()
    try:
        _run(a, outdir, rawroot, packs, t0)
    finally:
        shutil.rmtree(rawroot, ignore_errors=True)


def _run(a, outdir, rawroot, packs, t0):
    lists = {}
    for p in packs:
        lists[p] = list_scripts(os.path.join(REPO, ALL_PACKS[p][0]))
    with ThreadPoolExecutor(max(1, min(a.jobs, 8))) as ex:
        times = dict(zip(packs, ex.map(lambda p: run_pack(p, a.build, outdir, rawroot, lists[p]), packs)))

    rows, counts = [], {}
    for pack in packs:
        src = os.path.join(REPO, ALL_PACKS[pack][0])
        role = classify(src, lists[pack])
        for rel in lists[pack]:
            base = rel[:-3]
            cts = os.path.join(outdir, "t1", pack, base + ".cts")
            rawout = open(os.path.join(rawroot, "raw", pack, rel + ".out"), "rb").read().replace(b"\r\n", b"\n")
            rc = open(os.path.join(rawroot, "raw", pack, rel + ".rc")).read().strip()
            lines = [l for l in rawout.decode("latin-1").split("\n") if l.strip()]
            if os.path.isfile(cts):
                res, csha, csize = "ok", sha(cts), str(os.path.getsize(cts))
                kv = {l.split(":")[0]: l.split(":")[1].strip() for l in lines if re.match(r"^(Code Size|Lines|Definitions|Commands):", l)}
                summ = "Code Size=%s Lines=%s Definitions=%s Commands=%s" % tuple(kv.get(k, "?") for k in ("Code Size", "Lines", "Definitions", "Commands"))
            else:
                res, csha, csize = "fail", "-", "0"
                body = [l for l in lines if not l.startswith("Compiling script")]
                summ = (" | ".join(body) if body else "(no output)") + ("" if rc == "0" else " [exit %s]" % rc)
                os.makedirs(os.path.dirname(os.path.join(outdir, "t1", pack, base)), exist_ok=True)
                with open(os.path.join(outdir, "t1", pack, base + ".err.txt"), "wb") as f:
                    f.write(open(os.path.join(rawroot, "raw", pack, rel + ".out"), "rb").read())
            r, why = role[rel]
            relsrc = ALL_PACKS[pack][0] + "/" + rel
            rows.append((pack, relsrc, sha(os.path.join(src, rel)), r, why, res, csha, csize, summ.replace("\t", " ")))
            counts.setdefault(pack, {}).setdefault((r, res), 0)
            counts[pack][(r, res)] += 1
    with open(os.path.join(outdir, "t1", "MANIFEST.tsv"), "w", newline="\n") as f:
        f.write("pack\tsource\tsource_sha256\trole\trole_reason\tresult\tcts_sha256\tcts_size\tsummary\n")
        for row in rows:
            f.write("\t".join(row) + "\n")
    with open(os.path.join(outdir, "t1", "LAYOUT.txt"), "w", newline="\n") as f:
        f.write("oracle build: %s (image %s)\n" % (a.build, IMAGE))
        f.write("cwd of every compile: /s (program dir). Command: twxc.exe scripts\\<rel>.ts\n")
        for p in packs:
            f.write("%s: /s/scripts = copy of %s; overlays: %s\n" % (p, ALL_PACKS[p][0], ALL_PACKS[p][1] or "none"))
    wall = time.time() - t0
    print("build %s  wall %.1fs" % (a.build, wall))
    for p in packs:
        c = counts[p]
        print("%-16s %4d scripts  container %.1fs  | " % (p, len(lists[p]), times[p]) +
              " ".join("%s/%s=%d" % (k[0], k[1], v) for k, v in sorted(c.items())))


if __name__ == "__main__":
    main()
