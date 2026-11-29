#!/bin/bash
# oracle_probe.sh: what the ORIGINAL does when a second TWXP.exe starts on the same program directory.
# Runs inside twx/twx-original (never rebuilt), no network. Host side (after make build):
#   out/bin/linux-x86_64/twxdump create OUT/test.xdb 1000 ; ... create OUT/other.xdb 1000
#   docker run --rm --name twxp3fix-inst --network none --entrypoint bash \
#     -v $PWD/tests/traps/instances:/probe:ro -v OUT:/work/out twx/twx-original /probe/oracle_probe.sh
# Cases (each from a fresh directory with no twxp.cfg/TWX2401.dat, data\test.xdb and data\other.xdb):
#   first  = `twxp.exe` (opens the newest database it can open exclusively: test.xdb, port 2300)
#   A: second `twxp.exe`                     B: second `twxp.exe test.xdb /p 2301`
#   C: second `twxp.exe other.xdb /p 2301`   D: second `twxp.exe other.xdb` (header port 2300, taken)
#   E: second `twxp.exe /p 2301`  (which database does it pick?)
#   F, G: as E and A with data\test.xdb only
# For each: listening ports, visible window titles, a screenshot, twxp.cfg after both started, and
# what a client connecting to 2300/2301 receives.
set -u
. /usr/local/bin/twx-lib.sh
export DISPLAY=:99 WINEPREFIX=/wine WINEDEBUG=-all
O=/work/out
rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
for i in $(seq 50); do xdpyinfo -display :99 >/dev/null 2>&1 && break; sleep 0.1; done
grep -q twxu.twfm.net /etc/hosts || echo "127.0.0.1 twxu.twfm.net" >> /etc/hosts
dir="$(twx_build_dir 2.7.00a)"; cd "$dir"
ports() { python3 - <<'PY'
ports = set()
for f in ("/proc/net/tcp", "/proc/net/tcp6"):
    try: lines = open(f).read().splitlines()[1:]
    except OSError: continue
    for ln in lines:
        p = ln.split()
        if p[3] == "0A": ports.add(int(p[1].split(":")[1], 16))
print(" ".join(str(x) for x in sorted(ports)) or "(none)")
PY
}
wins() { xdotool search --onlyvisible --name '.' 2>/dev/null | while read w; do echo "    window '$(xdotool getwindowname $w)'"; done | sort | uniq -c; }
banner() { # banner PORT: what a client connecting to PORT receives in 3 s
  python3 - "$1" <<'PY'
import socket, sys, time, re
try:
    s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 3); s.settimeout(0.3)
except OSError as e:
    print("    connect %s: %s" % (sys.argv[1], e)); sys.exit(0)
buf = b""; end = time.time() + 3
while time.time() < end:
    try:
        d = s.recv(4096)
        if not d: break
        buf += d
    except socket.timeout: pass
s.close()
txt = re.sub(rb"\xff[\xfb-\xfe].", b"", buf).replace(b"\r", b"").decode("latin-1")
txt = re.sub(r"\x1b\[[0-9;]*m", "", txt)
for ln in txt.splitlines():
    if ln.strip(): print("    | " + ln[:100])
PY
}
case_run() { # case_run NAME ARGS...
  local name="$1"; shift
  [ -z "${CASES:-}" ] || [[ " $CASES " == *" $name "* ]] || return 0   # CASES="E F": run only those
  echo "=== case $name: second instance args: $*"
  wineserver -k 2>/dev/null; sleep 1
  rm -rf data/* logs/* twxp.cfg *.dat
  cp $O/test.xdb data/test.xdb
  if [ "${ONLY_TEST:-0}" != 1 ]; then
    cp $O/other.xdb data/other.xdb
    touch -d '2020-01-01' data/other.xdb   # test.xdb is the newest: the first instance opens it
  fi
  wine ./twxp.exe >$O/$name-first.log 2>&1 &
  if twx_wait_port 2300 60; then echo "  first: listening on 2300"; else echo "  first: NOT listening"; fi
  sleep 3
  echo "  twxp.cfg after first:"; tr -d '\r' < twxp.cfg | grep -A3 -i '^\[instances' | sed 's/^/    /'
  wine ./twxp.exe "$@" >$O/$name-second.log 2>&1 &
  sleep 12
  echo "  listening ports: $(ports)"
  echo "  visible windows:"; wins
  twx-screenshot $O/$name-screen.png >/dev/null 2>&1 || true
  echo "  twxp.cfg after second:"; tr -d '\r' < twxp.cfg | grep -A3 -i '^\[instances' | sed 's/^/    /'
  cp twxp.cfg $O/$name-twxp.cfg
  for p in 2300 2301; do echo "  client on $p:"; banner $p; done
  echo "  processes: $(pgrep -fc 'twxp.exe') twxp.exe"
  wineserver -k 2>/dev/null; sleep 2
}
case_run A
case_run B test.xdb /p 2301
case_run C other.xdb /p 2301
case_run D other.xdb
case_run E /p 2301
ONLY_TEST=1 case_run F /p 2301
ONLY_TEST=1 case_run G
