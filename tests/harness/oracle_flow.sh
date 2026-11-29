#!/bin/bash
# oracle_flow.sh : the whole oracle end-to-end flow (make test-oracle), host side.
#
#   runner (pytest) --telnet--> twx-original (Wine) --telnet--> twgs
#
# The pytest process runs in the `runner` container, which has no docker CLI, but the test needs host-side
# actions in the middle of a live session (staging scripts, driving the original's GUI with xdotool, copying
# files out of the oracle, restarting it). It asks for them through a tiny file RPC: it writes
# out/oracle-rpc/N.req, this script executes the request with `docker compose` and writes N.resp
# (first line = exit code, rest = output). Only the verbs below are accepted.
#
#   @restart             restart the oracle (fresh program dir and database), wait until ready, stage scripts
#   @stage               copy Pack1 + includes (from /corpus) and tests/harness/oracle_scripts into the oracle
#   @snap NAME           copy the live data\test.xdb (and test.cfg) to /work/out/oracle-files/xdb/NAME.*
#   @snapcap NAME        copy the newest logs\*.cap to /work/out/oracle-files/cap/NAME.cap
#   @put NAME            copy out/oracle-rpc/put/NAME to /work/out/oracle-files/in/NAME inside the oracle
#   @export-nocwd FILE   twx-export-twx without the working-directory reset
#   twx-export-twx|twx-import-twx|twx-setup-logging|twx-play-cap|twx-reset-cwd|twx-dismiss-errors|twx-screenshot|twx-copy-data ARGS...
#
# Env: COMPOSE (default: the Makefile's), SERVICES (default "twgs twx-original runner"), FLOW_TESTS
# (default: the three oracle test files), WAIT_TWGS (seconds to wait for a free TWGS, default 600),
# FORCE_RESTART=1 (private project only, see below), SKIP_RESET=1 (development: reuse the last run's artifacts).
# Everything the oracle produced ends up in test-results/phase0/oracle/ (gitignored) and, for the files
# worth keeping as future fixtures, out/oracle-files/{twx,cap,xdb}/ with a README.md.
set -u
cd "$(dirname "$0")/../.."
COMPOSE="${COMPOSE:-HOST_UID=$(id -u) HOST_GID=$(id -g) docker compose -f docker/compose.yaml}"
SERVICES="${SERVICES:-twgs twx-original runner}"
FLOW_TESTS="${FLOW_TESTS:-test_oracle.py test_oracle_xdb.py test_oracle_offline.py}"
RPC=out/oracle-rpc
ART=test-results/phase0/oracle
OF=/work/out/oracle-files                          # inside the oracle (volume oracle-out)
WINDIR=/wine/drive_c/TWX27
dc() { env $COMPOSE "$@"; }
ox() { dc exec -T twx-original "$@"; }

wait_ready() {
  for i in $(seq 1 180); do ox test -f /work/out/.ready 2>/dev/null && return 0; sleep 1; done
  echo "oracle did not become ready"; return 1
}

stage() {
  # Pack1 scripts and the pack's Include dir from the read-only corpus mount (cp -n: never overwrite what the
  # installer put there), the way an install lays them out: scripts\<script>.ts, scripts\Include\<file>.ts.
  ox sh -c "mkdir -p $WINDIR/Scripts/Include $OF/xdb $OF/cap $OF/twx $OF/in &&
            cp -n /corpus/scripts/pro211-dist/Pack1/*.ts $WINDIR/Scripts/ &&
            cp -n /corpus/scripts/pro211-dist/Include/*.ts $WINDIR/Scripts/Include/ &&
            ls $WINDIR/Scripts | wc -l" || return 1
  for f in tests/harness/oracle_scripts/*.ts; do
    dc cp "$f" "twx-original:$WINDIR/Scripts/$(basename "$f")" || return 1
  done
}

# wait for a free TWGS (one connection at a time, shared with other test runs)
twgs_busy() {
  dc exec -T twgs sh -c "awk 'NR>1 && \$4==\"01\" && substr(\$2,10,4)==\"0017\"' /proc/net/tcp" | grep -q .
}

serve_one() {   # serve_one REQFILE
  local req="$1" id out rc cmd name
  id="${req%.req}"; cmd="$(cat "$req")"; rm -f "$req"
  case "$cmd" in
    @restart)
      ox rm -f /work/out/.ready
      if dc restart twx-original >/dev/null 2>&1 && wait_ready && stage >/dev/null 2>&1; then out=restarted; rc=0
      else out="restart failed"; rc=1; fi ;;
    @stage) out="$(stage 2>&1)"; rc=$? ;;
    "@snap "*)
      name="${cmd#@snap }"; [[ "$name" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo 2 >"$id.resp"; return; }
      out="$(ox sh -c "cp $WINDIR/data/test.xdb $OF/xdb/$name.xdb && { [ ! -e $WINDIR/data/test.cfg ] || cp $WINDIR/data/test.cfg $OF/xdb/$name.cfg; } && ls -l $OF/xdb/$name.xdb" 2>&1)"; rc=$? ;;
    "@snapcap "*)
      name="${cmd#@snapcap }"; [[ "$name" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo 2 >"$id.resp"; return; }
      out="$(ox sh -c "f=\$(ls -t $WINDIR/logs/*.cap | head -1) && cp \"\$f\" $OF/cap/$name.cap && ls -l \"\$f\" $OF/cap/$name.cap" 2>&1)"; rc=$? ;;
    "@put "*)
      name="${cmd#@put }"; [[ "$name" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo 2 >"$id.resp"; return; }
      out="$(dc cp "$RPC/put/$name" "twx-original:$OF/in/$name" 2>&1)"; rc=$? ;;
    "@export-nocwd "*)   # export WITHOUT the helper's working-directory reset (to observe the original's quirk)
      out="$(ox env TWX_NO_CWD_RESET=1 twx-export-twx "${cmd#@export-nocwd }" 2>&1)"; rc=$? ;;
    twx-export-twx\ *|twx-import-twx\ *|twx-setup-logging*|twx-play-cap\ *|twx-reset-cwd|twx-dismiss-errors|twx-screenshot*|twx-copy-data\ *)
      # shellcheck disable=SC2086
      out="$(ox $cmd 2>&1)"; rc=$? ;;
    *) out="refused: $cmd"; rc=2 ;;
  esac
  printf '%s\n%s\n' "$rc" "$out" >"$id.resp.tmp" && mv "$id.resp.tmp" "$id.resp"
}

serve_until() {   # serve_until PID : serve requests until PID exits
  local pid="$1" r
  while kill -0 "$pid" 2>/dev/null; do
    for r in "$RPC"/*.req; do [ -e "$r" ] && serve_one "$r"; done
    sleep 0.2
  done
}

# ---- 1. stack, free TWGS, fresh state ---------------------------------------------------------------
dc up -d --wait $SERVICES || exit 1
mkdir -p "$ART" "$RPC/put"; rm -f "$RPC"/*.req "$RPC"/*.resp "$RPC"/*.tmp
if [ "${SKIP_RESET:-0}" = 1 ]; then
  # development: re-run later test files against the artifacts of an earlier full run (no reset, no cleanup)
  stage || exit 1
else
  # FORCE_RESTART=1: the oracle of THIS compose project may hold a stale game connection (a failed earlier run);
  # restart it first so TWGS is free. Only use it on a private project: in a shared one that connection may be live.
  [ "${FORCE_RESTART:-0}" = 1 ] && { dc restart twx-original >/dev/null 2>&1; sleep 3; }
  waited=0
  while twgs_busy; do
    [ "$waited" -ge "${WAIT_TWGS:-600}" ] && { echo "TWGS still has a connection after ${WAIT_TWGS:-600}s: another test run is using it"; exit 1; }
    [ "$waited" -eq 0 ] && echo "TWGS is busy (another session); waiting..."
    sleep 5; waited=$((waited+5))
  done
  dc exec -T twgs /opt/twgs/reset-twgs.sh >/dev/null || exit 1
  ox sh -c "rm -rf $OF /work/out/twx-errorbox-*.png /work/out/*-failure.png /work/out/xdb-copy" 2>/dev/null; ox rm -f /work/out/.ready
  dc restart twx-original >/dev/null 2>&1 || exit 1
  wait_ready || exit 1
  stage || exit 1
  find "$ART" -mindepth 1 -delete
fi

# ---- 2. the tests ------------------------------------------------------------------------------------
rc=0
for t in $FLOW_TESTS; do
  echo "=== $t"
  dc exec -T -e ORACLE_RPC=/work/$RPC runner pytest -q -x -p no:cacheprovider "/work/tests/harness/$t" &
  pid=$!
  serve_until $pid
  wait $pid || { rc=$?; echo "!!! $t failed (rc=$rc)"; break; }
  if [ "$t" = test_oracle.py ]; then   # the data dir of the session, as the old recipe copied it out
    ox twx-copy-data /work/out/xdb-copy >/dev/null
    dc exec -T runner sh -c "mkdir -p $ART/xdb && find $ART/xdb -mindepth 1 -delete && cp -r /oracle-out/xdb-copy/. $ART/xdb/"
  fi
done

# ---- 3. artifacts -------------------------------------------------------------------------------------
dc exec -T runner sh -c "mkdir -p /work/$ART/files /work/out/oracle-files && cp -r /oracle-out/oracle-files/. /work/$ART/files/ 2>/dev/null; \
  for d in twx cap xdb; do mkdir -p /work/out/oracle-files/\$d; cp -r /oracle-out/oracle-files/\$d/. /work/out/oracle-files/\$d/ 2>/dev/null; done; true"
dc exec -T runner sh -c "mkdir -p /work/$ART/gui && cp /oracle-out/twx-errorbox-*.png /oracle-out/*-failure.png /work/$ART/gui/ 2>/dev/null; true"
[ -f tests/harness/oracle_files_README.md ] && cp tests/harness/oracle_files_README.md out/oracle-files/README.md
echo "oracle flow rc=$rc; artifacts in $ART and out/oracle-files"
exit $rc
