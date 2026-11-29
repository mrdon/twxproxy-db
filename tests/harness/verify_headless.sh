#!/bin/bash
# T7 orchestration (called by `make verify-headless`, env COMPOSE=...): the same scripted session through the
# ORACLE and then through the PORT, each from a freshly reset TWGS, then the structural comparison.
# TWGS accepts one connection at a time: the runs are strictly sequential, each ends with the game quit and the
# proxy disconnected, and both proxies reach TWGS only through the recording tap (twgs-tap).
set -u
cd "$(dirname "$0")/../.."
: "${COMPOSE:?run through make verify-headless}"
dc() { eval "$COMPOSE \"\$@\""; }
LIVE=test-results/phase3/live
mkdir -p out/live "$LIVE/oracle" "$LIVE/port"
tests/harness/stage_scripts.sh
{ echo "commit $(git rev-parse --short HEAD)$(git diff --quiet HEAD -- Source || echo '+dirty-Source')"; md5sum out/bin/linux-x86_64/twxpd; } > "$LIVE/port-build.txt"
export TWX_UPSTREAM=twgs-tap TWX_PORT_EXTRA_SCRIPTS=/live/stage-scripts
ORA=$(dc ps -aq twx-original 2>/dev/null | head -1)

wait_oracle() { for i in $(seq 1 150); do dc exec -T twx-original test -f /work/out/.ready 2>/dev/null && return 0; sleep 1; done; return 1; }
wait_port()   { for i in $(seq 1 60);  do dc exec -T twx-port test -f /port/out/.ready 2>/dev/null && return 0; sleep 1; done; return 1; }
reset_twgs()  { dc exec -T twgs /opt/twgs/reset-twgs.sh | tail -1; sleep 3; }

# the proxies (re)start empty; oracle provisioning occasionally flakes, so retry once
start_oracle() {
  dc up -d --force-recreate twx-original >/dev/null 2>&1
  wait_oracle || { dc restart twx-original >/dev/null 2>&1; wait_oracle; } || return 1
  ORA=$(dc ps -q twx-original | head -1)
  docker cp out/live/stage-scripts/. "$ORA":/wine/drive_c/TWX27/Scripts/
}
dc up -d --wait twgs twgs-tap runner >/dev/null || exit 1
dc stop twx-port >/dev/null 2>&1

echo "== oracle run"; start_oracle || { echo "oracle did not become ready"; exit 1; }
reset_twgs
dc exec -T runner python3 /work/tests/harness/live_session.py --side oracle; echo "oracle session rc=$?"
sleep 2
mkdir -p "$LIVE/oracle/data"
docker exec "$ORA" sh -c 'cd /wine/drive_c/TWX27 && tar cf - data logs twxp.cfg *.txt *.cfg *.dat 2>/dev/null' | tar xf - -C "$LIVE/oracle/data" 2>/dev/null
dc stop twx-original >/dev/null 2>&1

echo "== port run"; dc up -d --force-recreate twx-port >/dev/null 2>&1; wait_port || { echo "port did not become ready"; exit 1; }
PRT=$(dc ps -q twx-port | head -1)
reset_twgs
dc exec -T runner python3 /work/tests/harness/live_session.py --side port; echo "port session rc=$?"
sleep 2
mkdir -p "$LIVE/port/data"
docker exec "$PRT" sh -c 'cd /port/prog && tar cf - data logs twxp.cfg *.txt *.cfg *.dat 2>/dev/null' | tar xf - -C "$LIVE/port/data" 2>/dev/null
docker cp "$PRT":/port/out/twxpd.stdout "$LIVE/port/twxpd.stdout" 2>/dev/null
docker cp "$PRT":/port/out/twxpd.stderr "$LIVE/port/twxpd.stderr" 2>/dev/null
dc stop twx-port >/dev/null 2>&1

echo "== compare"
dc exec -T runner pytest -q -p no:cacheprovider /work/tests/harness/test_live_compare.py; rc=$?
# leave the stack as `make up` would
unset TWX_UPSTREAM TWX_PORT_EXTRA_SCRIPTS
dc up -d --force-recreate twx-original twx-port twgs-tap >/dev/null 2>&1
exit $rc
