#!/usr/bin/env python3
"""fuzz.py: differential fuzzer of the script engine, the original TWX Proxy 2.7.00a (Wine, the oracle)
against the port's twxpd, offline. See tests/fuzz/README.md.

    python3 tests/fuzz/fuzz.py [--seed S] [--count N] [--jobs J] [--batch B] [--run NAME] [--out DIR]
                               [--plant] [--no-minimize] [--keep-work]

Host script (docker, the existing twx/twx-original and twx/toolchain images, the port's binaries in
out/bin/linux-x86_64 from `make build`). Steps:
  1. generate N scripts (gen.py, seeded: the same --seed and --count give the same scripts);
  2. run them in batches of B scripts, each batch once in the oracle and once in the port, each run
     its own throwaway container twxfuzz-<run>-<side>-<n> (no network), J containers at once
     (driver.py: one program session per batch, a master script loads every script in turn);
  3. compare per script what it can observe: the terminal bytes between its markers (echo trace of
     every statement, run-time and compile error texts with line/cmd numbers), the files left in its
     work directory, and how it ended (ok / master timeout / program stall);
  4. bucket the differences by signature (difference kind + command), minimise the smallest script
     of each bucket (delta debugging over statements, every candidate run on both sides), and confirm
     the reproducer 3 of 3 on both sides (three separate sessions per side);
  5. write OUT/summary.md, OUT/summary.json and OUT/bucket-NN-<signature>/ (repro.ts, the original
     script, both sides' terminal capture and files).
--plant applies a deliberate change to the port's captures ("Division by zero" -> "Division by Zero"):
the self-check that a planted difference is found, bucketed and minimised.
"""
import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, HERE)
import gen  # noqa: E402
sys.path.insert(0, os.path.join(REPO, "tests", "lib"))
import slots  # noqa: E402  (host-wide limit on Wine containers)
from exclusions import EXCLUDED, PARTIAL  # noqa: E402

ORACLE_IMG = os.environ.get("TWX_ORIG_IMAGE", "twx/twx-original")
TC_IMG = "twx/toolchain"
CONTAINERS = set()
LOCK = threading.Lock()
PLANT = (b"Division by zero", b"Division by Zero")


def log(*a):
    sys.stdout.write(time.strftime("%H:%M:%S ") + " ".join(str(x) for x in a) + "\n")
    sys.stdout.flush()


def cleanup(*_):
    with LOCK:
        names = list(CONTAINERS)
    if names:
        subprocess.run(["docker", "rm", "-f"] + names, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


# --- scripts --------------------------------------------------------------------------------------
class Script:
    """One script: the generated structure (units, subs) and its aux files."""

    def __init__(self, sc, origin):
        self.sc = sc
        self.origin = origin

    def text(self):
        return gen.render(self.sc, "# fuzz %s" % self.origin)

    def lines_map(self):
        """{line number (1-based): unit} for the rendered script."""
        out = ["# header"]
        owner = {}

        def walk(u, top):
            def add(lines):
                for l in lines:
                    out.append(l)
                    owner[len(out)] = u
            add(u["lines"])
            for k in (u.get("kids") or []):
                walk(k, False)
            for head, kids in u.get("branches", []):
                add([head])
                for k in kids:
                    walk(k, False)
            add(u.get("tail", []))
            if u.get("trace") and u["cmd"] != "sub":
                add([u["trace"]])
        for u in self.sc["units"]:
            walk(u, True)
        out.append("footer")
        out.append("halt")
        for s in self.sc["subs"]:
            walk(s, True)
        return owner

    def units_by_id(self):
        d = {}

        def walk(u):
            d[u["id"]] = u
            for k in (u.get("kids") or []):
                walk(k)
            for _, kids in u.get("branches", []):
                for k in kids:
                    walk(k)
        for u in self.sc["units"] + self.sc["subs"]:
            walk(u)
        return d

    def size(self):
        return len(self.text().splitlines())


class RawScript(Script):
    """A hand-written script (tests/fuzz/findings/*.ts, regressions/*.ts): wREPRO and REPRO are the placeholders, and the
    work directory gets sub\\in3.txt as the generated scripts' does."""

    def __init__(self, path):
        raw = open(path, "rb").read().decode("latin-1").replace("\r\n", "\n")
        self.raw = raw.replace("wREPRO", "@W@").replace("REPRO", "@K@")
        self.origin = os.path.basename(path)
        self.sc = {"units": [], "subs": [], "files": {"@W@/sub/in3.txt": b"x\r\n"}}

    def text(self):
        return self.raw.replace("\n", "\r\n")


def instantiate(script, uid):
    """(script text bytes, {relpath: bytes}) with the placeholders replaced for copy UID."""
    def sub(s):
        return s.replace("@W@", "w" + uid).replace("@K@", uid).replace("@I@", uid)
    text = sub(script.text()).encode("latin-1")
    files = {}
    for k, v in script.sc["files"].items():
        if k.startswith("scripts/"):
            v = sub(v.decode("latin-1")).encode("latin-1")
        files[sub(k)] = v
    return text, files


# --- running --------------------------------------------------------------------------------------
class Runner:
    def __init__(self, run, work, jobs, batch, plant):
        self.run, self.work, self.jobs, self.batch, self.plant = run, work, jobs, batch, plant
        self.n = 0
        self.xdb = os.path.join(work, "probe.xdb")
        self.stats = {"oracle_secs": 0.0, "port_secs": 0.0, "oracle_scripts": 0, "port_scripts": 0,
                      "oracle_sessions": 0, "port_sessions": 0}
        if not os.path.exists(self.xdb):
            subprocess.run(["docker", "run", "--rm", "--name", "twxfuzz-%s-xdb" % run, "--network", "none",
                            "--user", "%d:%d" % (os.getuid(), os.getgid()), "-e", "HOME=/tmp/home",
                            "-v", "%s:/work:ro" % REPO, "-v", "%s:/o" % work, "-w", "/work", TC_IMG,
                            "out/bin/linux-x86_64/twxdump", "create", "/o/probe.xdb", "1000"],
                           check=True, stdout=subprocess.DEVNULL)

    def _prepare(self, items, d):
        shutil.rmtree(d, ignore_errors=True)
        os.makedirs(os.path.join(d, "s"))
        os.makedirs(os.path.join(d, "out"))
        os.link(self.xdb, os.path.join(d, "probe.xdb"))
        with open(os.path.join(d, "order.txt"), "w") as f:
            for uid, script in items:
                text, files = instantiate(script, uid)
                open(os.path.join(d, "s", uid + ".ts"), "wb").write(text)
                for rel, data in files.items():
                    p = os.path.join(d, "aux", uid, *rel.split("/"))
                    os.makedirs(os.path.dirname(p), exist_ok=True)
                    open(p, "wb").write(data)
                f.write(uid + "\n")

    def _run_one(self, side, items, d):
        self._prepare(items, d)
        with LOCK:
            self.n += 1
            name = "twxfuzz-%s-%s-%d" % (self.run, side, self.n)
            CONTAINERS.add(name)
        fz = ["-v", "%s:/fz:ro" % HERE, "-v", "%s:/term_client.py:ro" % os.path.join(REPO, "tests", "traps", "term_client.py"),
              "-v", "%s:/in:ro" % d, "-v", "%s:/out" % os.path.join(d, "out")]
        if side == "oracle":
            cmd = (["docker", "run", "--rm", "--name", name, "--network", "none", "--memory", "2g", "--memory-swap", "2g"] + fz +
                   ["--entrypoint", "python3", ORACLE_IMG, "/fz/driver.py", "--side", "oracle", "--in", "/in",
                    "--out", "/out", "--idle", "10", "--wait", "40", "--chown", "%d:%d" % (os.getuid(), os.getgid())])
        else:
            cmd = (["docker", "run", "--rm", "--name", name, "--network", "none", "--memory", "1g", "--memory-swap", "1g", "--user",
                    "%d:%d" % (os.getuid(), os.getgid()), "-e", "HOME=/tmp/home",
                    "-v", "%s:/pbin:ro" % os.path.join(REPO, "out", "bin", "linux-x86_64")] + fz +
                   [TC_IMG, "python3", "/fz/driver.py", "--side", "port", "--in", "/in", "--out", "/out",
                    "--idle", "6", "--wait", "40"])
        with slots.slots(1 if side == "oracle" else 0, "fuzz " + name):
            t0 = time.time()
            p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        with LOCK:
            CONTAINERS.discard(name)
        if p.returncode != 0:
            raise RuntimeError("%s batch failed:\n%s" % (side, p.stdout.decode("latin-1")[-3000:]))
        st = json.load(open(os.path.join(d, "out", "status.json")))
        with LOCK:
            self.stats[side + "_secs"] += time.time() - t0
            self.stats[side + "_scripts"] += len(items)
            self.stats[side + "_sessions"] += st["sessions"]
        res = {}
        for uid, _ in items:
            term = open(os.path.join(d, "out", uid + ".term"), "rb").read()
            files = {}
            fd = os.path.join(d, "out", uid + ".files")
            for root, _, fs in os.walk(fd):
                for f in fs:
                    rel = os.path.relpath(os.path.join(root, f), fd)
                    files[rel] = open(os.path.join(root, f), "rb").read()
            for root, dirs, _ in os.walk(fd):
                for dd in dirs:
                    files[os.path.relpath(os.path.join(root, dd), fd) + "/"] = b"<dir>"
            if side == "port" and self.plant:
                term = term.replace(*PLANT)
            res[uid] = normalize(uid, st["status"].get(uid, "missing"), term, files)
        return res

    def run_all(self, items, tag):
        """Run ITEMS [(uid, Script)] on both sides; {uid: (oracle obs, port obs)}."""
        chunks = [items[i:i + self.batch] for i in range(0, len(items), self.batch)]
        tasks = []
        for i, ch in enumerate(chunks):
            for side in ("oracle", "port"):
                tasks.append((side, ch, os.path.join(self.work, tag, "%s-%03d" % (side, i))))
        # oracle batches first: they are the slow ones
        tasks.sort(key=lambda t: t[0] != "oracle")
        out = {"oracle": {}, "port": {}}
        with concurrent.futures.ThreadPoolExecutor(max_workers=self.jobs) as ex:
            futs = {ex.submit(self._run_one, *t): t for t in tasks}
            for f in concurrent.futures.as_completed(futs):
                out[futs[f][0]].update(f.result())
        return {uid: (out["oracle"][uid], out["port"][uid]) for uid, _ in items}


def normalize(uid, status, term, files):
    def n(b):
        for v in (uid, uid.upper(), uid.lower()):
            b = b.replace(v.encode(), b"<S>")
        return b
    idle = re.search(rb"\n###TERMINAL-IDLE-\d+s###\n\Z", term)
    if idle:
        term = term[:idle.start()]
    return {"status": status, "term": n(term), "files": {n(k.encode()).decode("latin-1"): n(v) for k, v in files.items()}}


# --- comparing ------------------------------------------------------------------------------------
TRACE = re.compile(rb"^@(\d+|end)\b")
LINE = re.compile(rb"line (\d+)")


def split_lines(b):
    return re.split(rb"\r\n|\r|\n", b)


def compare(script, o, p):
    """None when the observations are the same, else {kind, cmd, unit, detail, cls}."""
    if o == p:
        return None
    ol, pl = split_lines(o["term"]), split_lines(p["term"])
    units = script.units_by_id()
    lmap = script.lines_map()
    i = 0
    while i < min(len(ol), len(pl)) and ol[i] == pl[i]:
        i += 1
    term_same = o["term"] == p["term"]

    def unit_of(line):
        m = TRACE.match(line)
        if m:
            return "end" if m.group(1) == b"end" else int(m.group(1))
        m = LINE.search(line)
        if m and (b"error" in line):
            u = lmap.get(int(m.group(1)))
            return u["id"] if u else None
        return None
    kind, uid = None, None
    if not term_same:
        a = ol[i] if i < len(ol) else None
        b = pl[i] if i < len(pl) else None
        for x in (a, b):
            if x is not None and uid is None:
                uid = unit_of(x)
        if uid is None:
            # the unit after the last trace both printed
            for j in range(i - 1, -1, -1):
                m = TRACE.match(ol[j])
                if m and m.group(1) != b"end":
                    uid = ("after", int(m.group(1)))
                    break
        def k(x):
            if x is None:
                return "none"
            if b"compilation error" in x:
                return "compile"
            if b"run-time error" in x:
                return "rterr"
            if TRACE.match(x):
                return "trace"
            return "text"
        ka, kb = k(a), k(b)
        kind = ka if ka == kb else "%s/%s" % (ka, kb)
    if o["status"] != p["status"]:
        if o["status"] in ("stall", "missing") and p["status"] == "ok" and p["term"].startswith(o["term"]):
            kind = "oracle-stall"
        else:
            kind = "status:%s/%s" % (o["status"], p["status"])
    if kind is None:
        names = sorted(set(o["files"]) ^ set(p["files"])) or sorted(f for f in o["files"] if o["files"][f] != p["files"].get(f))
        kind = "file"
        uid = None
        detail = names[0] if names else ""
    else:
        detail = (b"oracle: " + (ol[i] if i < len(ol) else b"<end>") + b"\nport:   " + (pl[i] if i < len(pl) else b"<end>")).decode("latin-1")
    cmd = "?"
    if uid == "end":
        cmd = "footer"
    elif isinstance(uid, tuple):
        u = units.get(uid[1])
        cmd = "after-" + (u["cmd"] if u else "?")
    elif uid is not None and uid in units:
        cmd = units[uid]["cmd"]
    if kind == "file":
        # the file commands the script used
        fc = sorted({u["cmd"] for u in units.values() if u["fam"] == "file"})
        cmd = "+".join(fc) or "?"
    cls = 2 if kind == "oracle-stall" else 1
    # the original raised an access violation (its text carries addresses): undefined behaviour of
    # the original, a note only (decisions.md, bug-compatibility rule: crashes are not replicated)
    if b"Access violation at address" in o["term"] and b"Access violation at address" not in p["term"]:
        kind = "oracle-av/" + kind
        cls = 2
    return {"kind": kind, "cmd": cmd, "detail": detail, "cls": cls}


def signature(d):
    return "%s:%s" % (d["kind"], d["cmd"])


# --- minimising -----------------------------------------------------------------------------------
def elements(sc):
    return [("u", i) for i in range(len(sc["units"]))] + [("s", j) for j in range(len(sc["subs"]))]


def keep(sc, keepset):
    new = dict(sc)
    new["units"] = [u for i, u in enumerate(sc["units"]) if ("u", i) in keepset]
    new["subs"] = [s for j, s in enumerate(sc["subs"]) if ("s", j) in keepset]
    return new


def flatten_candidates(sc):
    """Simplifications of one block: the unit replaced by its nested units, a sub's kid removed."""
    out = []
    for i, u in enumerate(sc["units"]):
        if u.get("kids") is not None or u.get("branches"):
            kids = list(u.get("kids") or [])
            for _, ks in u.get("branches", []):
                kids += ks
            new = dict(sc)
            new["units"] = sc["units"][:i] + kids + sc["units"][i + 1:]
            out.append(new)
            if u.get("branches"):
                nu = dict(u)
                nu["branches"] = []
                new = dict(sc)
                new["units"] = sc["units"][:i] + [nu] + sc["units"][i + 1:]
                out.append(new)
        elif len(u["lines"]) > 1:
            for j in range(len(u["lines"])):
                nu = dict(u)
                nu["lines"] = u["lines"][:j] + u["lines"][j + 1:]
                new = dict(sc)
                new["units"] = sc["units"][:i] + [nu] + sc["units"][i + 1:]
                out.append(new)
    for j, s in enumerate(sc["subs"]):
        for k in range(len(s.get("kids") or [])):
            ns = dict(s)
            ns["kids"] = s["kids"][:k] + s["kids"][k + 1:]
            new = dict(sc)
            new["subs"] = sc["subs"][:j] + [ns] + sc["subs"][j + 1:]
            out.append(new)
    files = sc["files"]
    for f in files:
        if not f.startswith("scripts/"):
            new = dict(sc)
            new["files"] = {k: v for k, v in files.items() if k != f}
            out.append(new)
    return out


class Minimizer:
    """Delta debugging (ddmin) of many scripts at once: each step proposes candidates for every
    script still being minimised, runs all of them in one round (both sides), keeps for each script
    the first candidate that still shows the same signature."""

    def __init__(self, runner, max_rounds=40):
        self.runner = runner
        self.max_rounds = max_rounds
        self.counter = 0

    def uid(self, tag):
        self.counter += 1
        return "m%s%04d" % (tag, self.counter)

    def test(self, cands, rnd):
        """cands: [(key, Script)] -> {key: diff or None}."""
        items, keys = [], {}
        for key, s in cands:
            u = self.uid(str(rnd % 10))
            items.append((u, s))
            keys[u] = (key, s)
        res = self.runner.run_all(items, "min-%02d" % rnd)
        out = {}
        for u, (o, p) in res.items():
            key, s = keys[u]
            out[key] = (compare(s, o, p), o, p)
        return out

    def run(self, targets):
        """targets: {name: (Script, signature)} -> {name: (Script, oracle obs, port obs) or None}."""
        state = {}
        for name, (s, sig) in targets.items():
            state[name] = {"s": s, "sig": sig, "n": 2, "phase": "dd", "done": False, "obs": None}
        rnd = 0
        # round 0: does the original reproduce at all
        r0 = self.test([((name, 0), st["s"]) for name, st in state.items()], rnd)
        for name, st in state.items():
            d, o, p = r0[(name, 0)]
            if d is None or signature(d) != st["sig"]:
                st["done"] = True
                st["lost"] = True
            else:
                st["obs"] = (o, p)
        while rnd < self.max_rounds and any(not st["done"] for st in state.values()):
            rnd += 1
            cands = []
            plan = {}
            for name, st in state.items():
                if st["done"]:
                    continue
                sc = st["s"].sc
                if st["phase"] == "dd":
                    els = elements(sc)
                    if len(els) <= 1:
                        st["phase"] = "flat"
                    else:
                        n = min(st["n"], len(els))
                        size = (len(els) + n - 1) // n
                        chunks = [els[i:i + size] for i in range(0, len(els), size)]
                        lst = []
                        for ci, ch in enumerate(chunks):
                            comp = set(els) - set(ch)
                            lst.append(("comp", Script(keep(sc, comp), st["s"].origin)))
                            if n == 2:
                                lst.append(("chunk", Script(keep(sc, set(ch)), st["s"].origin)))
                        plan[name] = ("dd", lst)
                if st["phase"] == "flat":
                    lst = [("flat", Script(c, st["s"].origin)) for c in flatten_candidates(sc)]
                    if not lst:
                        st["done"] = True
                        continue
                    plan[name] = ("flat", lst)
                for ci, (_, s) in enumerate(plan[name][1]):
                    cands.append(((name, ci), s))
            if not cands:
                break
            log("minimise round %d: %d candidates for %d scripts" % (rnd, len(cands), len(plan)))
            res = self.test(cands, rnd)
            for name, (phase, lst) in plan.items():
                st = state[name]
                hit = None
                for ci, (kind, s) in enumerate(lst):
                    d, o, p = res[(name, ci)]
                    if d is not None and signature(d) == st["sig"]:
                        hit = (kind, s, o, p)
                        break
                if phase == "dd":
                    nel = len(elements(st["s"].sc))
                    if hit:
                        st["s"], st["obs"] = hit[1], (hit[2], hit[3])
                        st["n"] = 2 if hit[0] == "chunk" else max(st["n"] - 1, 2)
                    elif st["n"] < nel:
                        st["n"] = min(nel, st["n"] * 2)
                    else:
                        st["phase"] = "flat"
                else:
                    if hit:
                        st["s"], st["obs"] = hit[1], (hit[2], hit[3])
                        st["phase"] = "dd"
                        st["n"] = 2
                    else:
                        st["done"] = True
        return {name: (None if st.get("lost") else (st["s"], st["obs"][0], st["obs"][1])) for name, st in state.items()}


# --- reporting ------------------------------------------------------------------------------------
def esc(b):
    out = []
    for c in b:
        if c == 13:
            out.append("\\r\n")
        elif c == 10:
            out.append("\\n")
        elif c == 27:
            out.append("\\e")
        elif 32 <= c < 127 and c != 92:
            out.append(chr(c))
        else:
            out.append("\\x%02x" % c)
    return "".join(out)


def write_obs(d, side, obs):
    open(os.path.join(d, side + ".term"), "wb").write(obs["term"])
    open(os.path.join(d, side + ".txt"), "w").write(
        "status: %s\n--- terminal (escaped) ---\n%s\n--- files ---\n%s\n" % (
            obs["status"], esc(obs["term"]),
            "\n".join("%s: %s" % (k, esc(v)) for k, v in sorted(obs["files"].items()))))


def slug(s):
    return re.sub(r"[^A-Za-z0-9]+", "_", s).strip("_")[:60]


def main(argv):
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", default="1")
    ap.add_argument("--count", type=int, default=300)
    ap.add_argument("--jobs", type=int, default=int(os.environ.get("JOBS") or 4))
    ap.add_argument("--batch", type=int, default=0, help="scripts per program session (default: count/jobs, 50..400)")
    ap.add_argument("--run", default=None)
    ap.add_argument("--out", default=None)
    ap.add_argument("--plant", action="store_true")
    ap.add_argument("--no-minimize", action="store_true")
    ap.add_argument("--max-buckets", type=int, default=40)
    ap.add_argument("--keep-work", action="store_true")
    ap.add_argument("--replay", nargs="+", metavar="TS", help="run these reproducers (findings/*.ts, regressions/*.ts) 3x on both sides")
    a = ap.parse_args(argv)
    jobs = max(1, min(a.jobs, 6))
    run = a.run or "s%s-n%d%s" % (a.seed, a.count, "-plant" if a.plant else "")
    out = a.out or os.path.join(REPO, "test-results", "fuzz", run)
    work = os.path.join(REPO, "out", "fuzz", run)
    batch = a.batch or max(50, min(400, (a.count + jobs - 1) // jobs))
    for b in ("twxpd", "twxc", "twxdump"):
        if not os.access(os.path.join(REPO, "out", "bin", "linux-x86_64", b), os.X_OK):
            sys.exit("out/bin/linux-x86_64/%s missing: make build" % b)
    shutil.rmtree(out, ignore_errors=True)
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(out)
    os.makedirs(work)
    signal.signal(signal.SIGINT, lambda *_: (cleanup(), sys.exit(130)))
    signal.signal(signal.SIGTERM, lambda *_: (cleanup(), sys.exit(143)))
    t_start = time.time()
    if a.replay:
        # run hand-written reproducers 3 times on both sides (separate sessions) and show both outputs
        runner = Runner(run, work, jobs, batch, a.plant)
        try:
            raws = [RawScript(p) for p in a.replay]
            seen = {}
            for k in range(3):
                r = runner.run_all([("r%d%03d" % (k, i), s) for i, s in enumerate(raws)], "replay-%d" % k)
                for i, s in enumerate(raws):
                    seen.setdefault(s.origin, []).append(r["r%d%03d" % (k, i)])
            bad = 0
            for name, obs in seen.items():
                same = all(x == obs[0] for x in obs)
                differ = obs[0][0] != obs[0][1]
                print("=== %s: %s, %s" % (name, "DIFFERS" if differ else "same on both sides",
                                         "stable 3/3" if same else "NOT STABLE"))
                for side, o in zip(("oracle", "port"), obs[0]):
                    print("--- %s (%s)\n%s" % (side, o["status"], esc(o["term"])))
                    for f, v in sorted(o["files"].items()):
                        print("    file %s: %s" % (esc(f.encode("latin-1")), esc(v)))
                bad += (not same)
            return 1 if bad else 0
        finally:
            cleanup()
            shutil.rmtree(work, ignore_errors=True)
    log("run %s: seed %s, %d scripts, jobs %d, batch %d%s" % (run, a.seed, a.count, jobs, batch, ", PLANTED" if a.plant else ""))
    scripts = {}
    cov_fam, cov_cmd = {}, {}
    excl_lower = {k.lower() for k in EXCLUDED if k not in PARTIAL}
    for i in range(a.count):
        sc = gen.generate(a.seed, i)
        uid = "f%05d" % i
        s = Script(sc, "seed=%s index=%d" % (a.seed, i))
        scripts[uid] = s
        for f in sc["fams"]:
            cov_fam[f] = cov_fam.get(f, 0) + 1
        for c in sc["cmds"]:
            cov_cmd[c] = cov_cmd.get(c, 0) + 1
        bad = [c for c in sc["cmds"] if c in excl_lower]
        if bad:
            sys.exit("generator used excluded commands %s (index %d)" % (bad, i))
    runner = Runner(run, work, jobs, batch, a.plant)
    try:
        t0 = time.time()
        res = runner.run_all(list(scripts.items()), "main")
        t_main = time.time() - t0
        log("main pass: %d scripts in %.0f s (%.2f scripts/s); oracle %d sessions, port %d sessions"
            % (a.count, t_main, a.count / t_main, runner.stats["oracle_sessions"], runner.stats["port_sessions"]))
        diffs = {}
        statuses = {"oracle": {}, "port": {}}
        for uid, (o, p) in res.items():
            statuses["oracle"][o["status"]] = statuses["oracle"].get(o["status"], 0) + 1
            statuses["port"][p["status"]] = statuses["port"].get(p["status"], 0) + 1
            d = compare(scripts[uid], o, p)
            if d:
                diffs[uid] = d
        buckets = {}
        for uid, d in diffs.items():
            buckets.setdefault(signature(d), []).append(uid)
        log("%d of %d scripts differ, %d buckets" % (len(diffs), a.count, len(buckets)))
        for sig, uids in sorted(buckets.items(), key=lambda x: -len(x[1])):
            log("  %4d  %s" % (len(uids), sig))
        # minimise the smallest script of each bucket
        targets = {}
        order = sorted(buckets.items(), key=lambda x: -len(x[1]))[:a.max_buckets]
        for sig, uids in order:
            best = min(uids, key=lambda u: scripts[u].size())
            targets[sig] = (scripts[best], sig)
        minimized = {}
        if not a.no_minimize and targets:
            minimized = Minimizer(runner).run(targets)
        else:
            for sig, (s, _) in targets.items():
                uid = min(buckets[sig], key=lambda u: scripts[u].size())
                minimized[sig] = (s, res[uid][0], res[uid][1])
        # confirm 3 of 3 on both sides: three rounds, each its own session per side
        # (a round counts when the signature is the same and both sides observed exactly what they
        # observed in the first confirmation round)
        confirm = {sig: 0 for sig, v in minimized.items() if v}
        first = {}
        for k in range(3):
            items = [("c%d%03d" % (k, i), minimized[sig][0]) for i, sig in enumerate(sorted(confirm))]
            if not items:
                break
            r = runner.run_all(items, "confirm-%d" % k)
            for (u, s), sig in zip(items, sorted(confirm)):
                o, p = r[u]
                d = compare(s, o, p)
                if k == 0:
                    first[sig] = (o, p)
                    minimized[sig] = (s, o, p)
                if d is not None and signature(d) == sig and first[sig] == (o, p):
                    confirm[sig] += 1
        rows = []
        for n, (sig, uids) in enumerate(order, 1):
            m = minimized.get(sig)
            d = os.path.join(out, "bucket-%02d-%s" % (n, slug(sig)))
            os.makedirs(d)
            orig_uid = min(uids, key=lambda u: scripts[u].size())
            open(os.path.join(d, "original.ts"), "wb").write(instantiate(scripts[orig_uid], "ORIG")[0])
            write_obs(d, "original-oracle", res[orig_uid][0])
            write_obs(d, "original-port", res[orig_uid][1])
            row = {"bucket": n, "signature": sig, "scripts": len(uids), "example": orig_uid,
                   "class": diffs[orig_uid]["cls"], "detail": diffs[orig_uid]["detail"]}
            if m:
                s, o, p = m
                text, files = instantiate(s, "REPRO")
                open(os.path.join(d, "repro.ts"), "wb").write(text)
                for rel, data in files.items():
                    fp = os.path.join(d, "repro-files", *rel.split("/"))
                    os.makedirs(os.path.dirname(fp), exist_ok=True)
                    open(fp, "wb").write(data)
                write_obs(d, "oracle", o)
                write_obs(d, "port", p)
                dd = compare(s, o, p)
                row.update({"repro_lines": len(text.splitlines()), "stable": "%d/3" % max(0, confirm.get(sig, 0)),
                            "repro_detail": dd["detail"] if dd else ""})
            else:
                row.update({"repro_lines": None, "stable": "not reproduced"})
            json.dump(row, open(os.path.join(d, "info.json"), "w"), indent=1)
            rows.append(row)
        total = time.time() - t_start
        summary = {"run": run, "seed": a.seed, "count": a.count, "jobs": jobs, "batch": batch, "planted": a.plant,
                   "main_seconds": t_main, "scripts_per_second": a.count / t_main, "total_seconds": total,
                   "stats": runner.stats, "statuses": statuses, "differing": len(diffs), "buckets": rows,
                   "coverage_families": cov_fam, "coverage_commands": cov_cmd}
        json.dump(summary, open(os.path.join(out, "summary.json"), "w"), indent=1, sort_keys=True)
        with open(os.path.join(out, "summary.md"), "w") as f:
            f.write("# fuzz run %s\n\nseed %s, %d scripts, jobs %d, batch %d%s\n\n" % (run, a.seed, a.count, jobs, batch,
                                                                                    ", PLANTED difference" if a.plant else ""))
            f.write("main pass %.0f s = %.2f scripts/s (both sides); total %.0f s\n\n" % (t_main, a.count / t_main, total))
            f.write("statuses: oracle %s, port %s\n\n" % (statuses["oracle"], statuses["port"]))
            f.write("%d scripts differ, %d buckets\n\n| # | signature | scripts | class | repro lines | stable | first difference |\n|---|---|---|---|---|---|---|\n"
                    % (len(diffs), len(rows)))
            for r in rows:
                f.write("| %d | `%s` | %d | %s | %s | %s | `%s` |\n" % (r["bucket"], r["signature"], r["scripts"], r["class"],
                                                                     r.get("repro_lines"), r["stable"],
                                                                     (r.get("repro_detail") or r["detail"]).replace("\n", " / ").replace("|", "\\|")[:200]))
            f.write("\n## coverage (scripts per family)\n\n")
            for k, v in sorted(cov_fam.items()):
                f.write("- %s: %d\n" % (k, v))
            f.write("\n## coverage (scripts per command)\n\n")
            for k, v in sorted(cov_cmd.items()):
                f.write("- %s: %d\n" % (k, v))
        log("done in %.0f s: %s" % (total, out))
        for r in rows:
            log("  bucket %d %s (%d scripts) class %s repro %s lines, stable %s" % (
                r["bucket"], r["signature"], r["scripts"], r["class"], r.get("repro_lines"), r["stable"]))
    finally:
        cleanup()
        if not a.keep_work:
            shutil.rmtree(work, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
