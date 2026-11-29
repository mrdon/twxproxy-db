#!/bin/bash
# run_oracle.sh: run tests/traps/arith.ts in the ORIGINAL TWX Proxy 2.7.00a and keep its output.
#
# Host script (docker + the twx/twx-original image, never rebuilt). In a throwaway container
# (no network): compile arith.ts with the original TWXC.exe, put arith.cts in the program's
# scripts\ dir, start TWXP.exe under Wine/Xvfb with "arith.cts" as its argument (TWXP.dpr loads
# StartupScripts right after start-up; the Setup form that opens because there is no database
# does not block it), wait for arith-out.txt to contain "done=1", copy it to
# out/traps/oracle/arith-out.txt (+ arith.cts). Writes under out/ only.
set -eu
. "$(dirname "$0")/../lib/slots.sh"
slots_hold 1 "traps oracle" "$@"      # host-wide limit on heavy containers (tests/lib/slots.py)
cd "$(dirname "$0")/../.."
name="twxb-traps-$$"
dest="out/traps/oracle"
mkdir -p "$dest"
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT
docker run -d --name "$name" --network none --entrypoint sleep \
  -v "$PWD/tests/traps":/traps:ro twx/twx-original infinity >/dev/null
docker exec "$name" bash -c '
  set -e
  export DISPLAY=:99 WINEPREFIX=/wine WINEDEBUG=-all
  rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
  Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
  for i in $(seq 50); do xdpyinfo -display :99 >/dev/null 2>&1 && break; sleep 0.1; done
  grep -q twxu.twfm.net /etc/hosts || echo "127.0.0.1 twxu.twfm.net" >> /etc/hosts
  mkdir -p /tmp/c && cp /traps/arith.ts /tmp/c/
  twxc --root /tmp/c --out /tmp/c arith.ts >/tmp/c/twxc.log 2>&1 || { cat /tmp/c/twxc.log; exit 1; }
  cd /wine/drive_c/TWX27
  mkdir -p data logs
  rm -rf data/* logs/* twxp.cfg *.dat arith-out.txt
  dir=$(ls -d [Ss]cripts | head -1)
  cp /tmp/c/arith.cts "$dir/arith.cts"
  nohup wine ./twxp.exe arith.cts >/tmp/twxp.log 2>&1 &
  for i in $(seq 1 120); do grep -q "done=1" arith-out.txt 2>/dev/null && break; sleep 1; done; sleep 5
  grep -q "done=1" arith-out.txt || { echo "no complete output"; cat arith-out.txt 2>/dev/null; exit 1; }
'
docker cp "$name:/wine/drive_c/TWX27/arith-out.txt" "$dest/arith-out.txt"
docker cp "$name:/tmp/c/arith.cts" "$dest/arith.cts"
echo "wrote $dest/arith-out.txt ($(wc -l < "$dest/arith-out.txt") lines)"
