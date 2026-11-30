#!/bin/bash
# T7 orchestration (called by `make verify-headless`): the same scripted session through the ORACLE and through
# the PORT, then the structural comparison.
#
# TWGS accepts one connection at a time, but that is per TWGS instance. Each side therefore gets its OWN private
# compose stack (project twxpar-<run>-oracle / -port: own TWGS restored to the same snapshot, recording tap, runner,
# network, volumes; no published ports) and the two sessions run CONCURRENTLY. Only the compare step needs both.
# The shared `twx` project is never touched. JOBS=1 runs the sides one after the other (same stacks, serial).
# Env: PAR_ID (run id; default random), JOBS, TWX_ORIG_IMAGE (oracle image), LIVE_RESULTS (default test-results/phase3/live).
#      PORT_KIND=gui (make verify-gui): the port side is the Lazarus GUI (Qt6, out/bin/linux-x86_64/twxp-qt6) under Xvfb in
#      the twxg/gui-test image, provisioned through its real Setup form (docker/compose.gui.yaml, tests/gui/live_gui_proxy.py);
#      everything else, the session and the comparison, is unchanged.
set -u
# the runner sees the repo as /work and the sessions write to "/work/${LIVE_RESULTS:-}": only a path relative to the repo works
case "${LIVE_RESULTS:-x}" in /*|..|../*|*/../*) echo "verify-headless: LIVE_RESULTS must be a path relative to the repo (got '${LIVE_RESULTS:-}'); absolute or '..' paths are not supported" >&2; exit 2;; esac
# host-wide slot limit (tests/lib/slots.py): oracle stack = TWGS + oracle (2), port stack = TWGS (1) + the GUI under Xvfb (1) with PORT_KIND=gui
. "$(dirname "$0")/../lib/slots.sh"
slots_hold $([ "${PORT_KIND:-headless}" = gui ] && echo 4 || echo 3) "verify-headless ${PORT_KIND:-headless}" "$@"
cd "$(dirname "$0")/../.."
. tests/harness/par.sh
par_init verify-headless
export HOST_UID=$(id -u) HOST_GID=$(id -g)
PORT_KIND="${PORT_KIND:-headless}"
LIVE="${LIVE_RESULTS:-test-results/phase3/live}"
CF=(-f docker/compose.yaml); [ "$PORT_KIND" = gui ] && CF+=(-f docker/compose.gui.yaml)
RUNDIR="$PWD/out/par/verify-headless/$PAR_RUN"
mkdir -p "$RUNDIR/oracle" "$RUNDIR/port" "$LIVE/oracle" "$LIVE/port"
# a private copy of the port binary: a concurrent `make build` replaces out/bin/... and a running twxpd then cannot execute
# its own resolver helper ("cannot execute /opt/twxpd (deleted)" in twxpd.stderr: the formerly flaky health-port-process-output)
if [ "$PORT_KIND" = gui ]; then
  PORT_SRC=out/bin/linux-x86_64/twxp-qt6; cp -p "$PORT_SRC" "$RUNDIR/twxp" && export TWX_PORT_GUI_BIN="$RUNDIR/twxp"
else
  PORT_SRC=out/bin/linux-x86_64/twxpd; cp -p "$PORT_SRC" "$RUNDIR/twxpd" && export TWX_PORT_BIN="$RUNDIR/twxpd"
fi
tests/harness/stage_scripts.sh "$RUNDIR/oracle/stage-scripts" >/dev/null
mkdir -p "$RUNDIR/port/stage-scripts" && cp -a "$RUNDIR/oracle/stage-scripts/." "$RUNDIR/port/stage-scripts/"      # each side mounts only its own dir
{ echo "port kind $PORT_KIND"; echo "commit $(git rev-parse --short HEAD)$(git diff --quiet HEAD -- Source || echo '+dirty-Source')"; md5sum "$PORT_SRC"; } > "$LIVE/port-build.txt"
par_project oracle P_ORA; par_project port P_PRT
dcs() { local proj="$1" side="$2"; shift 2; TWX_LIVE_DIR="$RUNDIR/$side" TWX_UPSTREAM=twgs-tap TWX_PORT_EXTRA_SCRIPTS=/live/stage-scripts \
        docker compose "${CF[@]}" -p "$proj" "$@"; }

collect() {   # collect CONTAINER PROGDIR TMP DEST: the session ends with `$ x` (the proxy exits and saves its settings,
              # and its container stops): wait up to 30 s for that, then copy the state files out (docker cp works on a
              # stopped container; a proxy that hangs at exit is copied as it is)
  local id="$1" src="$2" tmp="$3" dst="$4" i
  for i in $(seq 1 60); do [ "$(docker inspect -f '{{.State.Running}}' "$id" 2>/dev/null)" = true ] || break; sleep 0.5; done
  echo "proxy container running after the session: $(docker inspect -f '{{.State.Running}} exit={{.State.ExitCode}}' "$id" 2>/dev/null)"
  rm -rf "$tmp"; mkdir -p "$tmp" "$dst"
  rm -rf "$dst/data" "$dst/logs"   # an earlier run's state: a log of another date would be compared instead of this run's
  docker cp "$id:$src/." "$tmp" >/dev/null 2>&1 || echo "docker cp from $id failed"
  (cd "$tmp" && tar cf - data logs twxp.cfg *.txt *.cfg *.dat 2>/dev/null) | tar xf - -C "$dst" 2>/dev/null
  rm -rf "$tmp"
}
side_oracle() {   # up -> ready -> reset TWGS -> session -> collect data
  local log="$RUNDIR/oracle.log" ora
  {
    dcs "$P_ORA" oracle up -d --wait twgs twgs-tap runner twx-original >/dev/null 2>&1 \
      || { dcs "$P_ORA" oracle restart twx-original >/dev/null 2>&1; dcs "$P_ORA" oracle up -d --wait twx-original >/dev/null 2>&1; } \
      || { echo "oracle stack did not become ready"; return 1; }
    ora=$(dcs "$P_ORA" oracle ps -q twx-original | head -1)
    docker cp "$RUNDIR/oracle/stage-scripts/." "$ora":/wine/drive_c/TWX27/Scripts/
    dcs "$P_ORA" oracle exec -T twgs /opt/twgs/reset-twgs.sh ${TWGS_SCENARIO:-} | tail -1
    dcs "$P_ORA" oracle exec -T runner python3 /work/tests/harness/live_session.py --side oracle --out "/work/$LIVE/oracle"; echo "oracle session rc=$?"
    collect "$ora" /wine/drive_c/TWX27 "$RUNDIR/oracle/prog" "$LIVE/oracle/data"
  } >"$log" 2>&1
}
side_port() {
  local log="$RUNDIR/port.log" prt
  {
    dcs "$P_PRT" port up -d --wait twgs twgs-tap runner twx-port >/dev/null 2>&1 || { echo "port stack did not become ready"; return 1; }
    prt=$(dcs "$P_PRT" port ps -q twx-port | head -1)
    for i in $(seq 1 60); do dcs "$P_PRT" port exec -T twx-port test -f /port/out/.ready 2>/dev/null && break; sleep 0.5; done
    dcs "$P_PRT" port exec -T twgs /opt/twgs/reset-twgs.sh ${TWGS_SCENARIO:-} | tail -1
    dcs "$P_PRT" port exec -T runner python3 /work/tests/harness/live_session.py --side port --out "/work/$LIVE/port"; echo "port session rc=$?"
    collect "$prt" /port/prog "$RUNDIR/port/prog" "$LIVE/port/data"
    docker cp "$prt":/port/out/twxpd.stdout "$LIVE/port/twxpd.stdout" 2>/dev/null
    docker cp "$prt":/port/out/twxpd.stderr "$LIVE/port/twxpd.stderr" 2>/dev/null
    [ "$PORT_KIND" = gui ] && docker cp "$prt":/port/out/. "$LIVE/port/gui-out" 2>/dev/null   # provisioning screenshots, Xvfb/openbox log
  } >"$log" 2>&1
}

T0=$(date +%s)
if [ "$PAR_JOBS" -ge 2 ]; then
  echo "== oracle and port sessions, concurrently (run $PAR_RUN, separate TWGS instances)"
  side_oracle & po=$!; side_port & pp=$!
  wait $po; wait $pp
else
  echo "== oracle session"; side_oracle; echo "== port session"; side_port
fi
echo "== oracle side"; tail -n 4 "$RUNDIR/oracle.log"
echo "== port side";   tail -n 4 "$RUNDIR/port.log"
echo "sessions done in $(( $(date +%s) - T0 ))s"
echo "== compare"
dcs "$P_PRT" port exec -T -e "LIVE_DIR=/work/$LIVE" runner pytest -q -p no:cacheprovider /work/tests/harness/test_live_compare.py; rc=$?
exit $rc
