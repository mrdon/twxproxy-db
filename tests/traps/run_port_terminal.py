#!/usr/bin/env python3
"""run_port_terminal.py: run the h_*/t_* probes in the PORT's twxpd with a terminal client, as
run_probes.sh session B runs them in the original, and compare each probe's terminal capture (and the
t_* result files, which need a client) byte for byte with the original's in tests/traps/oracle-terminal/.

    python3 tests/traps/run_port_terminal.py [NAME...]           host: runs itself in a twx/toolchain container
    python3 tests/traps/run_port_terminal.py --direct [NAME...]  inside the toolchain container (make test)

Options: --bin DIR (default out/bin/linux-x86_64), --out DIR (default out/traps/port-terminal),
--jobs N (probes run side by side, default 16), --idle S (the client gives up after S s without a
byte, default 15; the original's runs used 45 or 120).
NAME defaults to every probe with an oracle capture (tests/traps/oracle-terminal/NAME.term).

Per probe, a fresh program directory OUT/run/NAME gets what run_probes.sh gives the original: every
probes/*.ts in scripts\\ (sub-scripts x_*.ts are loaded by the program as source), NAME.cts and the
session B master probemasterb.cts (session_b.py) compiled by the port's twxc, probes/data/* in the
program directory, data\\probe.xdb from `twxdump create ... 1000` (server port 2002, listen port 2300,
game ' ', as run_probes.sh). Then `twxpd probe.xdb /script probemasterb.cts` (the original's command
line) runs there on the real clock (no probe reads it) and term_client.py connects. Each probe has its
own session (OUT/run/NAME/prog), as each oracle capture came from its own run_probes.sh run; they run side by side, so
the i-th probe (i > 0) adds the original's `/p 2300+i` switch (run-time listen port only). The
capture is split by session_b.py (as the original's) into OUT/NAME.term, result files are copied to
OUT/NAME-*.txt, the whole capture and twxpd's stderr stay in OUT/run/NAME/. Exit status 1 when a
compared file differs beyond the tolerances below.

Tolerances (nothing else is):
  * IDLE TRAILER: an oracle capture that ends with "\\n###TERMINAL-IDLE-<n>s###\\n" has it removed before
    comparing. That text is term_client.py's, appended when the original sent nothing for <n> s after
    the probe's last byte: the original's master never echoed ###END (ORACLE_STALL). The port's
    capture must end exactly where the trimmed oracle's does (at its ###END marker); a port capture
    that ends with the trailer (the port hung) is a difference.
  * KNOWN_DIVERGENCES: probes where the original crashed mid-probe: compared byte for byte up to the
    original's last byte only; what the port prints after it (or that it hangs) is reported, not failed.
"""
import concurrent.futures
import difflib
import os
import re
import shutil
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, HERE)
import session_b  # noqa: E402

ORACLE = os.path.join(HERE, "oracle-terminal")
PROBES = os.path.join(HERE, "probes")
IDLE = re.compile(rb"\n###TERMINAL-IDLE-(\d+)s###\n\Z")

# KNOWN DIVERGENCES: the original crashed in the middle of these probes. NAME: (CRASH, reason), CRASH
# being the first bytes of what the original printed when it crashed. The captures are compared byte
# for byte up to there (the oracle's offset of CRASH); what either side prints from there on is
# reported, not failed.
KNOWN_DIVERGENCES = {
    "h_globarr": (b"\x1b[37;1mUnknown script run-time error 'H_GLOBARR.TS'",
                  "the original crashes on loadGlobal of a saved array (C2: \"Unknown script run-time error "
                  "'H_GLOBARR.TS': , line 16\", then an access violation when the scripts are freed and no "
                  "byte more; its h_globarr-out.txt has no \"done\"); owner decision: the port fixes array "
                  "globals (no error text; h_globarr-out.txt gets its C2 result and \"done\")"),
}

# Why the original's other captures end with the idle trailer although each probe finished (its result
# file ends with "done"): a probe that loads the same sub-script twice makes TModInterpreter.Load stop
# (free) the previous, already halted instance, whose posted NotifyTerminate later calls
# StopByHandle(freed script) = Stop(-1): EListError "List index (-1) out of bounds", raised from the
# message loop. The original (GUI, Xvfb) opens Application's error dialog, nobody closes it, and the
# master never runs again; the port drops the stale notice and goes on (the master echoes ###END).
ORACLE_STALL = ("original: error dialog (EListError from Stop(-1) in a posted NotifyTerminate) stops the "
                "master before ###END; the port drops the stale notice and goes on")


def esc(b):
    out = []
    for c in b:
        if c == 13:
            out.append("\\r")
        elif c == 10:
            out.append("\\n")
        elif c == 27:
            out.append("\\e")
        elif 32 <= c < 127 and c != 92:
            out.append(chr(c))
        else:
            out.append("\\x%02x" % c)
    return "".join(out)


def show(b, lo, hi, n=40):
    """b[lo:hi] with n bytes of context on each side, the differing part in [[ ]]."""
    a = max(0, lo - n)
    return (("..." if a else "") + esc(b[a:lo]) + "[[" + esc(b[lo:hi]) + "]]" + esc(b[hi:hi + n])
            + ("..." if hi + n < len(b) else ""))


def diffs(o, p):
    """Every differing region: (oracle offset, oracle end, port offset, port end)."""
    if o == p:
        return []
    sm = difflib.SequenceMatcher(None, o, p, autojunk=False)
    return [(i1, i2, j1, j2) for tag, i1, i2, j1, j2 in sm.get_opcodes() if tag != "equal"]


def run(cmd, **kw):
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw)
    if p.returncode != 0:
        raise RuntimeError("%s failed (%d):\n%s" % (" ".join(cmd), p.returncode, p.stdout.decode("latin-1")))
    return p.stdout.decode("latin-1")


def run_probe(name, bindir, outdir, port, idle):
    # the program dir is OUT/run/NAME/prog: a probe's `..\` (t_file2 C9 renames a file there) lands in
    # the fresh OUT/run/NAME, as the oracle's lands in its fresh container's C:\
    shutil.rmtree(os.path.join(outdir, "run", name), ignore_errors=True)
    d = os.path.join(outdir, "run", name, "prog")
    scripts = os.path.join(d, "scripts")
    comp = os.path.join(d, "compile")
    for x in (scripts, comp, os.path.join(d, "data")):
        os.makedirs(x)
    for f in sorted(os.listdir(PROBES)):
        if f.endswith(".ts"):
            shutil.copy(os.path.join(PROBES, f), scripts)
        if f.endswith(".ts") or f.endswith(".inc"):
            shutil.copy(os.path.join(PROBES, f), comp)
    datadir = os.path.join(PROBES, "data")
    if os.path.isdir(datadir):
        for f in sorted(os.listdir(datadir)):
            if os.path.isfile(os.path.join(datadir, f)):
                shutil.copy(os.path.join(datadir, f), d)
    with open(os.path.join(comp, "probemasterb.ts"), "w", newline="\n") as f:
        f.write(session_b.master_b([name]))
    twxc = os.path.abspath(os.path.join(bindir, "twxc"))
    for s in (name, "probemasterb"):
        log = run([twxc, s + ".ts"], cwd=comp)
        if "successful" not in log or not os.path.exists(os.path.join(comp, s + ".cts")):
            raise RuntimeError("twxc %s.ts:\n%s" % (s, log))
        shutil.copy(os.path.join(comp, s + ".cts"), scripts)
    # sub-scripts are compiled by the program at load time, where a compile error would only show on
    # the terminal: compile them here too and stop on one (as run_probes.sh does)
    for f in sorted(os.listdir(comp)):
        if f.startswith("x_") and f.endswith(".ts"):
            log = subprocess.run([twxc, f], cwd=comp, stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout.decode("latin-1")
            if "successful" not in log:
                raise RuntimeError("sub-script %s does not compile:\n%s" % (f, log))
    shutil.rmtree(comp)
    run([os.path.abspath(os.path.join(bindir, "twxdump")), "create", os.path.join(d, "data", "probe.xdb"), "1000"])
    term = os.path.join(d, "term.bin")
    env = dict(os.environ)
    env.pop("TWXP_FAKE_NOW", None)
    env.pop("TWXP_TEST_MODE", None)
    cmd = [os.path.abspath(os.path.join(bindir, "twxpd")), "--dir", d, "probe.xdb"]
    if port != 2300:
        cmd += ["/p", str(port)]
    cmd += ["/script", "probemasterb.cts"]
    with open(os.path.join(d, "twxpd.log"), "wb") as log:
        px = subprocess.Popen(cmd, cwd=d, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, env=env)
        try:
            pc = subprocess.run([sys.executable, os.path.join(HERE, "term_client.py"), term, os.path.join(d, "go.txt"),
                                 "900", str(port), str(idle)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        finally:
            alive = px.poll() is None
            if alive:
                px.send_signal(signal.SIGTERM)
                try:
                    px.wait(10)
                except subprocess.TimeoutExpired:
                    px.kill()
                    px.wait()
    if pc.returncode != 0 or not os.path.exists(term):
        raise RuntimeError("%s: terminal client failed: %s" % (name, pc.stdout.decode("latin-1")))
    part = session_b.split_one(open(term, "rb").read(), name)
    if part is None:
        part = b"(no terminal capture)"
    open(os.path.join(outdir, name + ".term"), "wb").write(part)
    files = {}
    for f in sorted(os.listdir(d)):
        if f.startswith(name + "-") and f.endswith(".txt") and not f.startswith(name + "-in-"):
            shutil.copy(os.path.join(d, f), outdir)
            files[f] = open(os.path.join(d, f), "rb").read()
    notes = []
    if not os.path.exists(os.path.join(d, "probes-done.txt")):
        notes.append("port's master did not finish")
    if not alive:
        notes.append("twxpd exited by itself")
    errs = [l for l in open(os.path.join(d, "twxpd.log"), "rb").read().decode("latin-1").splitlines() if l.startswith("*** Exception")]
    if errs:
        notes.append("twxpd stderr: %d x %s" % (len(errs), "; ".join(sorted(set(e[4:] for e in errs)))))
    return part, files, notes


def compare_term(name, oracle, port):
    """(result, regions, notes, oracle-as-compared)."""
    notes = []
    o = oracle
    m = IDLE.search(o)
    if m:
        o = o[:m.start()]
        notes.append("oracle IDLE-%ss trailer removed" % m.group(1).decode())
    if name in KNOWN_DIVERGENCES:
        crash = o.find(KNOWN_DIVERGENCES[name][0])
        if crash < 0:
            return "DIFFERENT", [(0, len(o), 0, len(port))], notes + ["the oracle's crash text is missing"], o
        regions = diffs(o[:crash], port[:crash])
        if regions:
            return "DIFFERENT", regions, notes + ["differs before the original's crash point (byte %d)" % crash], o
        if o[crash:] == port[crash:]:
            return "known divergence (identical)", [], notes + ["the port crashes as the original"], o
        notes.append("identical up to the original's crash point (byte %d)%s" % (
            crash, "; the port hangs after it (client IDLE trailer)" if IDLE.search(port) else ""))
        return "known divergence", [(crash, len(o), crash, len(port))], notes, o
    regions = diffs(o, port)
    return ("identical" if not regions else "DIFFERENT"), regions, notes, o


def main(argv):
    direct = False
    bindir = os.path.join(REPO, "out", "bin", "linux-x86_64")
    outdir = os.path.join(REPO, "out", "traps", "port-terminal")
    names = []
    jobs = 16
    idle = 15
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--direct":
            direct = True
        elif a in ("--bin", "--out", "--jobs", "--idle") and i + 1 < len(argv):
            i += 1
            if a == "--bin":
                bindir = os.path.abspath(argv[i])
            elif a == "--out":
                outdir = os.path.abspath(argv[i])
            elif a == "--jobs":
                jobs = int(argv[i])
            else:
                idle = int(argv[i])
        elif a.startswith("-"):
            sys.stderr.write(__doc__)
            return 2
        else:
            names.append(a)
        i += 1
    if not direct:
        cmd = ["docker", "run", "--rm", "--name", "twxc3-portterm-%d" % os.getpid(), "--network", "none",
               "--user", "%d:%d" % (os.getuid(), os.getgid()), "-e", "HOME=/tmp/home",
               "-v", "%s:/work" % REPO, "-w", "/work", "twx/toolchain",
               "python3", os.path.relpath(os.path.abspath(__file__), REPO), "--direct",
               "--bin", "/work/" + os.path.relpath(bindir, REPO), "--out", "/work/" + os.path.relpath(outdir, REPO),
               "--jobs", str(jobs), "--idle", str(idle)] + names
        return subprocess.call(cmd)
    if not names:
        names = sorted(f[:-5] for f in os.listdir(ORACLE) if f.endswith(".term"))
    for b in ("twxpd", "twxc", "twxdump"):
        if not os.access(os.path.join(bindir, b), os.X_OK):
            print("SKIPPED: port terminal probes: %s missing (make build)" % os.path.join(bindir, b))
            return 0
    os.makedirs(outdir, exist_ok=True)
    t0 = time.time()

    def one(arg):
        k, name = arg
        ts = time.time()
        return run_probe(name, bindir, outdir, 2300 + k, idle) + (time.time() - ts,)

    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, jobs)) as ex:
        results = list(ex.map(one, enumerate(names)))
    rows, details, bad = [], [], 0
    for name, (port, files, pnotes, secs) in zip(names, results):
        oracle = open(os.path.join(ORACLE, name + ".term"), "rb").read()
        res, regions, notes, o = compare_term(name, oracle, port)
        if IDLE.search(oracle) and not IDLE.search(port) and name not in KNOWN_DIVERGENCES:
            notes.append("ORACLE_STALL")
        bad += res == "DIFFERENT"
        rows.append((name + ".term", len(oracle), len(port), res, regions[0][0] if regions else -1, secs, notes + pnotes))
        for (i1, i2, j1, j2) in regions:
            details.append("%s (%s) oracle bytes %d..%d / port bytes %d..%d:\n    oracle: %s\n    port:   %s"
                           % (name + ".term", res, i1, i2, j1, j2, show(o, i1, i2), show(port, j1, j2)))
        # t_* result files are kept with the oracle captures (the probes need a client): compare them too
        for f in sorted(os.listdir(ORACLE)):
            if f.startswith(name + "-") and f.endswith(".txt"):
                ob = open(os.path.join(ORACLE, f), "rb").read()
                pb = files.get(f)
                if pb is None:
                    bad += 1
                    rows.append((f, len(ob), -1, "DIFFERENT", 0, 0.0, ["the port wrote no such file"]))
                    continue
                regions = diffs(ob, pb)
                bad += bool(regions)
                rows.append((f, len(ob), len(pb), "DIFFERENT" if regions else "identical", regions[0][0] if regions else -1, 0.0, []))
                for (i1, i2, j1, j2) in regions:
                    details.append("%s oracle bytes %d..%d / port bytes %d..%d:\n    oracle: %s\n    port:   %s"
                                   % (f, i1, i2, j1, j2, show(ob, i1, i2), show(pb, j1, j2)))
    print("port terminal probes (%s) vs tests/traps/oracle-terminal (%d side by side, idle %d s):" % (bindir, jobs, idle))
    print("  %-16s %6s %6s  %-18s %6s %5s  %s" % ("file", "oracle", "port", "result", "1st", "secs", "notes"))
    for r in rows:
        print("  %-16s %6d %6d  %-18s %6s %5.1f  %s" % (r[0], r[1], r[2], r[3], r[4] if r[4] >= 0 else "-", r[5], "; ".join(r[6])))
    for dtl in details:
        print(dtl)
    if any("ORACLE_STALL" in r[6] for r in rows):
        print("  ORACLE_STALL: " + ORACLE_STALL)
    for k, v in sorted(KNOWN_DIVERGENCES.items()):
        if k in names:
            print("  KNOWN DIVERGENCE %s: %s" % (k, v[1]))
    print("port terminal probes: %d of %d compared files differ (%.1f s); port captures in %s" % (bad, len(rows), time.time() - t0, outdir))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
