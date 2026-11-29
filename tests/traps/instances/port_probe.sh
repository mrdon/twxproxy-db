#!/bin/bash
# port_probe.sh: the cases of oracle_probe.sh against twxpd (inside twx/toolchain, worktree at /work,
# after make -f build.mk all). OUT holds test.xdb and other.xdb (twxdump create ... 1000), as for the oracle.
#   docker run --rm --network none --user $(id -u):$(id -g) -v $PWD:/work -v OUT:/out -w /work \
#     twx/toolchain bash tests/traps/instances/port_probe.sh
set -u
B=/work/out/bin/linux-x86_64/twxpd
O=/out
D=/tmp/twxinst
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
banner() {
  python3 - "$1" <<'PY'
import socket, sys, time, re
try:
    s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 3); s.settimeout(0.3)
except OSError as e:
    print("    connect %s: %s" % (sys.argv[1], e)); sys.exit(0)
buf = b""; end = time.time() + 2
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
    if "Database" in ln: print("    | " + ln[:100])
PY
}
case_run() {
  local name="$1"; shift
  echo "=== case $name: second instance args: $*"
  rm -rf $D; mkdir -p $D/data
  cp $O/test.xdb $D/data/test.xdb
  if [ "${ONLY_TEST:-0}" != 1 ]; then cp $O/other.xdb $D/data/other.xdb; touch -d '2020-01-01' $D/data/other.xdb; fi
  $B --dir $D >$O/port-$name-first.log 2>&1 & p1=$!
  sleep 2
  $B --dir $D "$@" >$O/port-$name-second.log 2>&1 & p2=$!
  sleep 3
  echo "  listening ports: $(ports)"
  for p in 2300 2301; do echo "  client on $p:"; banner $p; done
  echo "  second instance stderr:"; grep -v "^\*\*\* NOT PORTED: GUI tray" $O/port-$name-second.log | sed 's/^/    /'
  kill -TERM $p2 $p1 2>/dev/null; wait $p2 $p1 2>/dev/null
}
case_run A
case_run B test.xdb /p 2301
case_run C other.xdb /p 2301
case_run D other.xdb
case_run E /p 2301
ONLY_TEST=1 case_run F /p 2301
ONLY_TEST=1 case_run G
