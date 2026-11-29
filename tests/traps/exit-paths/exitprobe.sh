#!/bin/bash
# exitprobe.sh PATH [fresh] : inside twx/twx-original. Start the original, toggle "Auto reconnect" through the
# terminal $ menu ($ T R), then leave through PATH (menu = $ X, tray = tray Exit, term = SIGTERM to twxp.exe,
# close = xdotool windowclose on the TWX windows). Records state files before/after into /work/out.
# Run: docker run --rm --name twxexit-X --network none [-e WD=+seh] -v $PWD/tests/traps/exit-paths:/probe:ro \
#        -v OUTDIR:/work/out twx/twx-original bash /probe/exitprobe.sh menu|tray|term [fresh]
# WD=+seh puts the original's OutputDebugString lines ("Saving Module #N") and access violations in
# /work/out/twxp-wine.log. "exited after" for PATH=menu includes the keystrokes (timer starts first).
set -u
PATHX="$1"; FRESH="${2:-}"
export DISPLAY=:99 WINEPREFIX=/wine WINEDEBUG=${WD:--all}
. /usr/local/bin/twx-lib.sh
dir=/wine/drive_c/TWX27
O=/work/out
[ "$FRESH" = fresh ] && export TWX_NO_SNAPSHOT=1
twx-oracle-entrypoint >$O/entry.log 2>&1 & ent=$!
for i in $(seq 1 600); do [ -f $O/.ready ] && break; kill -0 $ent 2>/dev/null || break; sleep 0.3; done
[ -f $O/.ready ] || { echo "not ready"; cat $O/entry.log; exit 1; }
sleep 2
snap() { # snap LABEL
  ( cd $dir; for f in TWX2401.dat twxp.cfg data/test.xdb data/test.cfg; do
      if [ -e "$f" ]; then echo "$f $(stat -c '%s %y' "$f") $(sha256sum "$f" | cut -c1-16)"; else echo "$f MISSING"; fi
    done ) > $O/state-$1.txt
  [ -e $dir/TWX2401.dat ] && cp $dir/TWX2401.dat $O/TWX2401-$1.dat
  [ -e $dir/twxp.cfg ] && cp $dir/twxp.cfg $O/twxp-$1.cfg
  [ -e $dir/data/test.xdb ] && cp $dir/data/test.xdb $O/test-$1.xdb
  cat $O/state-$1.txt
}
snap before
sleep 1.5
python3 - "$PATHX" <<'PY' &
import socket, sys, time
path = sys.argv[1]
s = socket.create_connection(("127.0.0.1", 2300), 10); s.settimeout(0.3)
log = open("/work/out/term.txt", "wb")
def rd(t):
    end = time.time() + t
    while time.time() < end:
        try:
            d = s.recv(65536)
            if not d: log.write(b"\n== EOF ==\n"); log.flush(); return False
            # answer DO/WILL with WONT/DONT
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
send(b"$"); send(b"t"); send(b"r", 1.5); send(b"q");
if path == "menu":
    send(b"x", 8)
else:
    send(b"q", 1.0)
    open("/work/out/.toggled", "w").close()
    rd(25)
log.close()
PY
cli=$!
if [ "$PATHX" != menu ]; then
  for i in $(seq 1 50); do [ -f $O/.toggled ] && break; sleep 0.2; done
  sleep 1
  snap toggled
  case "$PATHX" in
    tray) twx-tray exit ;;
    term) pkill -TERM -f 'twxp.exe' ;;
    close) for w in $(xdotool search --name 'TWX Proxy' 2>/dev/null); do echo "close $w $(xdotool getwindowname $w)"; xdotool windowclose $w; done ;;
  esac
fi
t0=$(date +%s.%N)
for i in $(seq 1 100); do pgrep -f 'twxp.exe' >/dev/null || break; sleep 0.2; done
if pgrep -f 'twxp.exe' >/dev/null; then
  echo "STILL RUNNING after exit; screenshot + error boxes"
  twx-screenshot $O/still-running.png >/dev/null 2>&1
  xdotool search --onlyvisible --name '.' 2>/dev/null | while read w; do echo "win $w '$(xdotool getwindowname $w)'"; done | head -20
  echo "errorboxes dismissed: $(twx_dismiss_errors)"
  for i in $(seq 1 50); do pgrep -f 'twxp.exe' >/dev/null || break; sleep 0.2; done
  pgrep -f 'twxp.exe' >/dev/null && echo "STILL RUNNING (2)"
fi
echo "exited after $(awk -v a=$t0 -v b=$(date +%s.%N) "BEGIN{print b-a}") s"
wait $cli 2>/dev/null
sleep 1
snap after
echo "--- find TWX2401.dat"; find / -xdev -iname 'twx2401.dat' 2>/dev/null
echo "--- wine log tail"; tail -20 $O/twxp-wine.log
kill $ent 2>/dev/null; wineserver -k 2>/dev/null
