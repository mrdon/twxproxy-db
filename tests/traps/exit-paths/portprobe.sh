#!/bin/bash
# portprobe.sh PATH : inside twx/toolchain with the worktree at /work. Same steps as exitprobe.sh, against twxpd.
# PATH = menu ($ X) | term (SIGTERM) | int (SIGINT) | kill (SIGKILL)
# Run (after make -f build.mk all): docker run --rm --network none --user $(id -u):$(id -g) -v $PWD:/work:ro \
#   -v $PWD/tests/traps/exit-paths:/probe:ro -v OUTDIR:/out twx/toolchain bash /probe/portprobe.sh menu
set -u
PATHX="$1"
O=/out; D=/tmp/twxd; rm -rf $D; mkdir -p $D
/work/out/bin/linux-x86_64/twxpd --dir $D --db test --create --server-host twgs --server-port 23 \
  --listen-port 2300 --sectors 1000 >$O/twxpd.log 2>&1 & pid=$!
for i in $(seq 1 100); do grep -q ':08FC 00000000:0000 0A' /proc/net/tcp 2>/dev/null && break; sleep 0.1; done
sleep 1
snap() {
  ( cd $D; for f in TWX2401.dat twxp.cfg data/test.xdb; do
      if [ -e "$f" ]; then echo "$f $(stat -c '%s %y' "$f") $(sha256sum "$f" | cut -c1-16)"; else echo "$f MISSING"; fi
    done ) > $O/state-$1.txt
  [ -e $D/TWX2401.dat ] && cp $D/TWX2401.dat $O/TWX2401-$1.dat
  cat $O/state-$1.txt
}
snap before
sleep 1.5
python3 - "$PATHX" <<'PY' &
import socket, sys, time
path = sys.argv[1]
s = socket.create_connection(("127.0.0.1", 2300), 10); s.settimeout(0.3)
log = open("/out/term.txt", "wb")
def rd(t):
    end = time.time() + t
    while time.time() < end:
        try:
            d = s.recv(65536)
            if not d: log.write(b"\n== EOF ==\n"); log.flush(); return False
            out = b""; i = 0
            while i < len(d):
                if d[i] == 255 and i + 2 < len(d) and d[i+1] in (251, 253):
                    out += bytes([255, 254 if d[i+1] == 251 else 252, d[i+2]]); i += 3; continue
                i += 1
            if out: s.sendall(out)
            log.write(d); log.flush()
        except socket.timeout:
            pass
    return True
def send(k, t=1.0):
    log.write(b"\n== sent %r ==\n" % k); log.flush(); s.sendall(k); return rd(t)
rd(2.5)
send(b"$"); send(b"t"); send(b"r", 1.5); send(b"q")
if path == "menu":
    send(b"x", 8)
else:
    send(b"q", 1.0)
    open("/out/.toggled", "w").close()
    rd(10)
log.close()
PY
cli=$!
if [ "$PATHX" != menu ]; then
  for i in $(seq 1 50); do [ -f $O/.toggled ] && break; sleep 0.2; done
  sleep 1; snap toggled
  case "$PATHX" in term) kill -TERM $pid ;; int) kill -INT $pid ;; kill) kill -KILL $pid ;; esac
fi
wait $pid; echo "twxpd rc=$?"
wait $cli 2>/dev/null
snap after
rm -f $O/.toggled
