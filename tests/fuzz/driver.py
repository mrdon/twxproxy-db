#!/usr/bin/env python3
"""driver.py: run one batch of fuzz scripts in ONE program (the original under Wine, or the port's twxpd),
inside its container. Called by fuzz.py; never run on the host.

    driver.py --side oracle|port --in DIR --out DIR [--idle S] [--wait N]

DIR/order.txt   one script id per line, the order they are loaded in
DIR/s/ID.ts     the script (loaded as source: the program compiles it, compile errors reach the terminal)
DIR/aux/ID/...  files put into the program directory before the start (includes in scripts/, the
                script's work directory wID/ with its input files)
DIR/probe.xdb   the 1000-sector database (twxdump create), as tests/traps session B uses

The program runs as tests/traps/run_probes.sh session B runs it: database probe.xdb, a terminal client
(tests/traps/term_client.py, mounted at /term_client.py) on the listening port, and a master script that
waits for the client, then for each script echoes ###B ID###, loads scripts\\ID.ts, waits (polling every
50 ms, at most --wait polls) until the script has gone, stops it if not (###TIMEOUT###), and echoes
###E ID###. When the program stops talking (crash, hang, error dialog) for --idle seconds, the script
in progress is recorded as stalled and the program is restarted (fresh session, same files) with the
scripts after it.

OUT/ID.term       the terminal bytes between the script's markers
OUT/ID.files/     the script's work directory after the batch
OUT/status.json   {ID: "ok" | "timeout" | "stall" | "missing"}, sessions, seconds
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import time

ORACLE_DIR = "/wine/drive_c/TWX27"


def master_text(ids, wait):
    L = [":w", 'fileExists $e "go.txt"', "if ($e)", "  goto :go", "end",
         "setDelayTrigger wd :w 100", "pause", ":go"]
    for i, s in enumerate(ids, 1):
        L += ['echo "###B %s###*"' % s,
              'load "scripts\\%s.ts"' % s,
              "setVar $n 0",
              ":w%d" % i,
              "listActiveScripts $act",
              "if (($act > 1) AND ($n < %d))" % wait,
              "  add $n 1",
              "  setDelayTrigger d%d :w%d 50" % (i, i),
              "  pause",
              "end",
              "if ($act > 1)",
              '  echo "###TIMEOUT###*"',
              '  stop "%s"' % s,
              "end",
              # the x87 state is per process: the original leaves a script's pending FPU exception
              # behind for the next one (a comparison in the next script gave 0 for 1 after a
              # "Division by zero"). round calls Set8087CW(Default8087CW), which clears it.
              "setVar $fpu 1",
              "round $fpu",
              'echo "###E %s###*"' % s]
    L += ['echo "###ALLDONE###*"', 'write "probes-done.txt" "done"', "halt"]
    return "".join(l + "\r\n" for l in L)


def sh(cmd, **kw):
    return subprocess.run(cmd, shell=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw)


def main(argv):
    args = dict(side=None, inp=None, out=None, idle=10, wait=30)
    i = 0
    while i < len(argv):
        k, v = argv[i], argv[i + 1]
        if k == "--side": args["side"] = v
        elif k == "--in": args["inp"] = v
        elif k == "--out": args["out"] = v
        elif k == "--idle": args["idle"] = int(v)
        elif k == "--wait": args["wait"] = int(v)
        elif k == "--chown": args["chown"] = v
        i += 2
    side, inp, out = args["side"], args["inp"], args["out"]
    os.makedirs(out, exist_ok=True)
    ids = [l.strip() for l in open(os.path.join(inp, "order.txt")) if l.strip()]
    t0 = time.time()
    if side == "oracle":
        prog = ORACLE_DIR
        env = dict(os.environ, DISPLAY=":99", WINEPREFIX="/wine", WINEDEBUG="-all")
        sh("rm -f /tmp/.X99-lock /tmp/.X11-unix/X99")
        subprocess.Popen("Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1", shell=True)
        for _ in range(50):
            if sh("xdpyinfo -display :99").returncode == 0:
                break
            time.sleep(0.1)
        sh("grep -q twxu.twfm.net /etc/hosts || echo '127.0.0.1 twxu.twfm.net' >> /etc/hosts")
        sh("cd %s && rm -rf data/* logs/* twxp.cfg *.dat" % prog)
        sd = [d for d in os.listdir(prog) if d.lower() == "scripts"][0]
        scripts = os.path.join(prog, sd)
    else:
        prog = "/tmp/prog"
        env = dict(os.environ)
        env.pop("TWXP_FAKE_NOW", None)
        env.pop("TWXP_TEST_MODE", None)
        shutil.rmtree(prog, ignore_errors=True)
        scripts = os.path.join(prog, "scripts")
        os.makedirs(scripts)
        os.makedirs(os.path.join(prog, "data"))
        os.makedirs(os.path.join(prog, "logs"))
    os.makedirs(os.path.join(prog, "data"), exist_ok=True)
    shutil.copy(os.path.join(inp, "probe.xdb"), os.path.join(prog, "data", "probe.xdb"))
    for s in ids:
        shutil.copy(os.path.join(inp, "s", s + ".ts"), os.path.join(scripts, s + ".ts"))
        a = os.path.join(inp, "aux", s)
        if os.path.isdir(a):
            # aux/ID/scripts/... goes to the program's scripts directory (the original's is "Scripts":
            # never create a second, differently cased one), everything else to the program directory
            for root, dirs, files in os.walk(a):
                for f in files:
                    rel = os.path.relpath(os.path.join(root, f), a).split(os.sep)
                    if rel[0].lower() == "scripts":
                        dst = os.path.join(scripts, *rel[1:])
                    else:
                        dst = os.path.join(prog, *rel)
                    os.makedirs(os.path.dirname(dst), exist_ok=True)
                    shutil.copy(os.path.join(root, f), dst)
        os.makedirs(os.path.join(prog, "w" + s), exist_ok=True)
    status = {}
    terms = {}
    remaining = list(ids)
    sessions = 0
    nob_retry = set()
    empty_sessions = 0
    comp = "/tmp/mcomp"
    while remaining:
        sessions += 1
        shutil.rmtree(comp, ignore_errors=True)
        os.makedirs(comp)
        with open(os.path.join(comp, "fzmaster.ts"), "w", newline="") as f:
            f.write(master_text(remaining, args["wait"]))
        if side == "oracle":
            r = sh("twxc --root %s --out %s fzmaster.ts" % (comp, comp), env=env)
        else:
            r = sh("/pbin/twxc fzmaster.ts", cwd=comp, env=env)
        if not os.path.exists(os.path.join(comp, "fzmaster.cts")):
            sys.stderr.write("master compile failed:\n" + r.stdout.decode("latin-1"))
            return 1
        shutil.copy(os.path.join(comp, "fzmaster.cts"), os.path.join(scripts, "fzmaster.cts"))
        for f in ("go.txt", "probes-done.txt"):
            try:
                os.remove(os.path.join(prog, f))
            except OSError:
                pass
        term = "/tmp/term-%d.bin" % sessions
        if side == "oracle":
            px = subprocess.Popen("cd %s && exec wine ./twxp.exe probe.xdb /script fzmaster.cts >/tmp/twxp-%d.log 2>&1"
                                  % (prog, sessions), shell=True, env=env, preexec_fn=os.setsid)
        else:
            log = open("/tmp/twxpd-%d.log" % sessions, "wb")
            px = subprocess.Popen(["/pbin/twxpd", "--dir", prog, "probe.xdb", "/script", "fzmaster.cts"], cwd=prog,
                                  stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, env=env,
                                  preexec_fn=os.setsid)
        subprocess.run([sys.executable, "/term_client.py", term, os.path.join(prog, "go.txt"), "3600", "2300",
                        str(args["idle"])], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            os.killpg(px.pid, signal.SIGKILL)
        except OSError:
            pass
        px.wait()
        if side == "oracle":
            sh("wineserver -k", env=env)
            time.sleep(0.5)
        data = open(term, "rb").read() if os.path.exists(term) else b""
        nxt = []
        stalled = False
        if b"###B " not in data:
            # the master never ran: a harness problem, not a script's
            empty_sessions += 1
            if empty_sessions >= 2:
                sys.stderr.write("the master did not start twice; last capture:\n%r\n" % data[-2000:])
                return 1
        for s in remaining:
            if stalled:
                nxt.append(s)
                continue
            b = data.find(b"###B " + s.encode() + b"###")
            if b < 0:
                # never started: the program died before it (or right at the start of a session)
                if s in nob_retry:
                    status[s] = "missing"
                    terms[s] = b""
                    stalled = True
                    continue
                nob_retry.add(s)
                nxt.append(s)
                stalled = True
                continue
            b = data.index(b"\n", b) + 1 if data.find(b"\n", b) >= 0 else len(data)
            e = data.find(b"###E " + s.encode() + b"###", b)
            if e < 0:
                terms[s] = data[b:]
                status[s] = "stall"
                stalled = True
                continue
            seg = data[b:e]
            if b"###TIMEOUT###" in seg:
                status[s] = "timeout"
            else:
                status[s] = "ok"
            terms[s] = seg
        remaining = nxt
        if sessions > len(ids) + 5:
            for s in remaining:
                status[s] = "missing"
                terms[s] = b""
            break
    for s in ids:
        open(os.path.join(out, s + ".term"), "wb").write(terms.get(s, b""))
        wd = [d for d in os.listdir(prog) if d.lower() == ("w" + s).lower()]
        dst = os.path.join(out, s + ".files")
        shutil.rmtree(dst, ignore_errors=True)
        if wd:
            shutil.copytree(os.path.join(prog, wd[0]), dst)
        else:
            os.makedirs(dst)
    if args.get("chown"):
        sh("chown -R %s %s" % (args["chown"], out))
    json.dump({"status": status, "sessions": sessions, "seconds": time.time() - t0},
              open(os.path.join(out, "status.json"), "w"), indent=1, sort_keys=True)
    if args.get("chown"):
        sh("chown %s %s" % (args["chown"], os.path.join(out, "status.json")))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
