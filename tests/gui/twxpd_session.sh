#!/bin/bash
# twxpd_session.sh: the headless twxpd through the same terminal steps as gui_session.sh phase 1,
# for the GUI-vs-headless comparison (banner/menu bytes, relay, latency, settings file). Runs
# INSIDE a twx/toolchain (or twxg/gui-test) container, repo at /work. Env: OUT (dir under /work).
set -u
: "${OUT:?}"
export TWXP_FAKE_NOW='2026-03-14 12:00:00' TWXP_TEST_MODE=1
OUTD=/work/$OUT; mkdir -p "$OUTD/term"
trap 'chown -R "${HOST_UID:-1000}:${HOST_GID:-1000}" "$OUTD"' EXIT
P=/tmp/prog; rm -rf "$P"; mkdir -p "$P/scripts"
cp /work/out/bin/linux-x86_64/twxpd "$P/twxpd"
cp -r /work/tests/gui/scripts/. "$P/scripts/"
python3 /work/tests/gui/fake_server.py --port 2002 --log "$OUTD/server-received.bin" &
cd "$P" && ./twxpd --create --db test --sectors 1000 --server-host 127.0.0.1 --server-port 2002 \
  --listen-port 2300 >"$OUTD/twxpd.log" 2>&1 &
PID=$!
listening() { python3 -c '
import sys
for f in ("/proc/net/tcp", "/proc/net/tcp6"):
    for ln in open(f).read().splitlines()[1:]:
        p = ln.split()
        if p[3] == "0A" and int(p[1].split(":")[1], 16) == 2300: sys.exit(0)
sys.exit(1)'; }
for i in $(seq 50); do listening && break; sleep 0.2; done
sleep 0.5
python3 /work/tests/gui/term.py --port 2300 --out "$OUTD/term/session" recv:2 send:'$' recv:1.5 \
  send:'c' recv:3 send:'hello proxy\r' recv:1.5 latency:200 >"$OUTD/term-session.txt" 2>&1
python3 /work/tests/gui/term.py --port 2300 --out "$OUTD/term/exit" send:'$' recv:1 send:'x' recv:3
for i in $(seq 40); do kill -0 $PID 2>/dev/null || break; sleep 0.25; done
kill -0 $PID 2>/dev/null && { echo still-running >"$OUTD/exit-status-phase1"; kill $PID; } \
  || { wait $PID; echo $? >"$OUTD/exit-status-phase1"; }
cp "$P/TWX2401.dat" "$P/twxp.cfg" "$OUTD/" 2>/dev/null
ls -la "$P" "$P/data" >"$OUTD/progdir-final.txt"
