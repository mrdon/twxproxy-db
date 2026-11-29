#!/bin/bash
# oracle_flow.sh : the whole oracle end-to-end flow (make test-oracle), host side.
#
#   runner (pytest) --telnet--> twx-original (Wine) --telnet--> twgs
#
# The pytest process runs in the `runner` container, which has no docker CLI, but the test needs host-side
# actions in the middle of a live session (staging scripts, driving the original's GUI with xdotool, copying
# files out of the oracle, restarting it). It asks for them through a tiny file RPC: it writes
# <rpc dir>/N.req, this script executes the request with `docker compose` and writes N.resp
# (first line = exit code, rest = output). Only the verbs below are accepted.
#
#   @restart             restart the oracle (fresh program dir and database), wait until ready, stage scripts
#   @stage               copy Pack1 + includes (from /corpus) and tests/harness/oracle_scripts into the oracle
#   @snap NAME           copy the live data\test.xdb (and test.cfg) to /work/out/oracle-files/xdb/NAME.*
#   @snapcap NAME        copy the newest logs\*.cap to /work/out/oracle-files/cap/NAME.cap
#   @put NAME            copy <rpc dir>/put/NAME to /work/out/oracle-files/in/NAME inside the oracle
#   @export-nocwd FILE   twx-export-twx without the working-directory reset
#   twx-export-twx|twx-import-twx|twx-setup-logging|twx-play-cap|twx-reset-cwd|twx-dismiss-errors|twx-screenshot|twx-copy-data ARGS...
#
# PARALLEL. TWGS takes one connection at a time PER INSTANCE, and the parts of the flow that do not share state can
# each have their own private compose stack (project twxpar-<run>-<part>; never the shared `twx` project):
#   1. test_oracle.py (the live session: needs TWGS) on stack `main`; it produces the .twx/.cap/.xdb files the rest reads;
#   2. then, at the same time (up to JOBS):
#        test_oracle_xdb.py                                     offline analysis of those files   (stack main, oracle unused)
#        test_oracle_offline.py::test_cap_structure_and_payload                                   (stack main, oracle unused)
#        test_oracle_offline.py::test_twx_round_trip | ::test_cap_playback | ::test_cap_playback_damaged
#          each on its own oracle-only stack: each begins with @restart (fresh program dir and database), needs only
#          the files of step 1 (copied into its oracle) and none of them uses TWGS
# JOBS=1: one stack, the three test files in order, exactly the old serial flow. A failing part never stops the others;
# the flow fails at the end if any part failed. If step 1 fails, the parts that need its files are not run.
#
# Env: PAR_ID (run id), JOBS, TWX_ORIG_IMAGE (the original's image, default twx/twx-original), FLOW_TESTS (JOBS=1 only; default
# the three test files). Every run uses fresh private stacks (the old SKIP_RESET/FORCE_RESTART shortcuts for the shared
# stack are gone). Outputs: test-results/phase0/oracle/ (gitignored), out/oracle-files/{twx,cap,xdb}/ with a README.md,
# per-part logs in out/par/oracle-flow/<run>/<part>.log.
set -u
cd "$(dirname "$0")/../.."
. tests/harness/par.sh
. tests/lib/slots.sh
par_init oracle-flow
export HOST_UID=$(id -u) HOST_GID=$(id -g)
FLOW_TESTS="${FLOW_TESTS:-test_oracle.py test_oracle_xdb.py test_oracle_offline.py}"
RUNDIR="$PWD/out/par/oracle-flow/$PAR_RUN"
RUNREL="out/par/oracle-flow/$PAR_RUN"
ART=test-results/phase0/oracle
OF=/work/out/oracle-files                          # inside the oracle (volume oracle-out)
WINDIR=/wine/drive_c/TWX27
mkdir -p "$RUNDIR" "$ART" out/oracle-files

# ---- helpers: PROJ (compose project) and RPC (host dir of the file RPC) are set in each part's subshell ----
dc() { docker compose -f docker/compose.yaml -p "$PROJ" "$@"; }
ox() { dc exec -T twx-original "$@"; }

wait_ready() {
  local i
  for i in $(seq 1 600); do ox test -f /work/out/.ready 2>/dev/null && return 0; sleep 0.5; done
  echo "oracle did not become ready"; return 1
}

stage() {
  # Pack1 scripts and the pack's Include dir from the read-only corpus mount (cp -n: never overwrite what the
  # installer put there), the way an install lays them out: scripts\<script>.ts, scripts\Include\<file>.ts.
  local f
  ox sh -c "mkdir -p $WINDIR/Scripts/Include $OF/xdb $OF/cap $OF/twx $OF/in &&
            cp -n /corpus/scripts/pro211-dist/Pack1/*.ts $WINDIR/Scripts/ &&
            cp -n /corpus/scripts/pro211-dist/Include/*.ts $WINDIR/Scripts/Include/ &&
            ls $WINDIR/Scripts | wc -l" || return 1
  for f in tests/harness/oracle_scripts/*.ts; do
    dc cp "$f" "twx-original:$WINDIR/Scripts/$(basename "$f")" || return 1
  done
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
    sleep 0.1
  done
}

pytest_rpc() {   # pytest_rpc ARGS... : run pytest in this part's runner, serving its RPC requests meanwhile
  dc exec -T -e "ORACLE_RPC=/work/$RPCREL" runner pytest -q -x -p no:cacheprovider "$@" &
  local pid=$!
  serve_until $pid
  wait $pid
}

start_stack() {   # start_stack SERVICES... (oracle-only parts pass --no-deps to leave TWGS out)
  mkdir -p "$RPC/put"
  find "$RPC" -maxdepth 1 -type f -delete
  dc up -d --wait "$@" >/dev/null
}
fresh_oracle() {
  ox sh -c "rm -rf $OF /work/out/twx-errorbox-*.png /work/out/*-failure.png /work/out/xdb-copy" 2>/dev/null; ox rm -f /work/out/.ready
  dc restart twx-original >/dev/null 2>&1 || return 1
  wait_ready || return 1
  stage || return 1
}

# Host-wide slot limit (tests/lib/slots.py): the live main stack = TWGS + oracle (2 slots) while the live session runs; each
# oracle-only stack = 1 slot. Taken at once before the stack starts, released when the part ends (the main stack's idle containers
# stay up for the two offline parts, which only use the runner: not counted).
slotted() {   # slotted N LABEL FUNC ARGS...
  local n="$1" label="$2" rc; shift 2
  slots_begin "$n" "$label" || { echo "could not get $n slot(s)"; return 1; }
  "$@"; rc=$?
  slots_end
  return $rc
}

part_main_live() {   # test_oracle.py on `main` (+ the rest in order when JOBS=1)
  start_stack twgs twx-original runner || return 1
  dc exec -T twgs /opt/twgs/reset-twgs.sh ${TWGS_SCENARIO:-} >/dev/null || return 1
  fresh_oracle || return 1
  local rc=0 t
  for t in $LIVE_TESTS; do
    echo "=== $t"
    pytest_rpc "/work/tests/harness/$t" || { rc=$?; echo "!!! $t failed (rc=$rc)"; break; }
    if [ "$t" = test_oracle.py ]; then   # the data dir of the session, as the old recipe copied it out
      ox twx-copy-data /work/out/xdb-copy >/dev/null
      dc exec -T runner sh -c "mkdir -p $ART/xdb && find $ART/xdb -mindepth 1 -delete && cp -r /oracle-out/xdb-copy/. $ART/xdb/"
    fi
  done
  return $rc
}

part_oracle_only() {   # part_oracle_only NODEID : fresh oracle-only stack (no TWGS), files of step 1 copied in
  start_stack --no-deps twx-original runner || return 1
  wait_ready || return 1
  local c; c="$(dc ps -q twx-original | head -1)"
  ox sh -c "mkdir -p $OF" && docker cp "$RUNDIR/files/." "$c:$OF/" || return 1
  stage >/dev/null || return 1
  echo "=== $1"
  pytest_rpc "/work/tests/harness/$1"
}

part_offline_on_main() {   # tests that only read the files of step 1, on the finished main stack
  echo "=== $1"
  dc exec -T -e "ORACLE_RPC=/work/$RPCREL" runner pytest -q -x -p no:cacheprovider "/work/tests/harness/$1"
}

run_part() {   # run_part NAME PROJVAR FUNC ARGS... : background subshell; rc in $RUNDIR/NAME.rc
  local name="$1" pv="$2"; shift 2
  (
    PROJ="${!pv}"; RPC="$RUNDIR/rpc-$name"; RPCREL="$RUNREL/rpc-$name"; mkdir -p "$RPC/put"
    "$@" >"$RUNDIR/$name.log" 2>&1; echo $? >"$RUNDIR/$name.rc"
  ) &
}
throttle() { while [ "$(jobs -rp | wc -l)" -ge "$PAR_JOBS" ]; do wait -n; done; }

collect() {   # collect PROJ : the files of a stack's oracle volume into the artifact dirs (additive)
  PROJ="$1" dc exec -T runner sh -c "mkdir -p /work/$ART/files /work/out/oracle-files && cp -r /oracle-out/oracle-files/. /work/$ART/files/ 2>/dev/null; \
    for d in twx cap xdb; do mkdir -p /work/out/oracle-files/\$d; cp -r /oracle-out/oracle-files/\$d/. /work/out/oracle-files/\$d/ 2>/dev/null; done; \
    mkdir -p /work/$ART/gui && cp /oracle-out/twx-errorbox-*.png /oracle-out/*-failure.png /work/$ART/gui/ 2>/dev/null; true" >/dev/null 2>&1
}

find "$ART" -mindepth 1 -delete
T0=$(date +%s); rc=0
par_project main P_MAIN
PARTS="main"
echo "oracle flow: run $PAR_RUN, JOBS=$PAR_JOBS, logs in $RUNDIR"
if [ "$PAR_JOBS" -le 1 ]; then
  LIVE_TESTS="$FLOW_TESTS"; run_part main P_MAIN slotted 2 "oracle-flow main" part_main_live; wait
else
  LIVE_TESTS="test_oracle.py"; run_part main P_MAIN slotted 2 "oracle-flow main" part_main_live; wait
  if [ "$(cat "$RUNDIR/main.rc" 2>/dev/null)" = 0 ]; then
    mkdir -p "$RUNDIR/files"
    PROJ="$P_MAIN" dc exec -T runner sh -c "cp -r /oracle-out/oracle-files/. /work/$RUNREL/files/"
    par_project rt P_rt; par_project pb P_pb; par_project pd P_pd
    PARTS="main xdb capstruct rt pb pd"
    # the three oracle-only stacks are the long parts: start them first; the two file-reading parts are cheap
    throttle; run_part rt P_rt slotted 1 "oracle-flow rt" part_oracle_only test_oracle_offline.py::test_twx_round_trip
    throttle; run_part pb P_pb slotted 1 "oracle-flow pb" part_oracle_only test_oracle_offline.py::test_cap_playback
    throttle; run_part pd P_pd slotted 1 "oracle-flow pd" part_oracle_only test_oracle_offline.py::test_cap_playback_damaged
    throttle; run_part xdb P_MAIN part_offline_on_main test_oracle_xdb.py
    throttle; run_part capstruct P_MAIN part_offline_on_main test_oracle_offline.py::test_cap_structure_and_payload
    wait
  else
    echo "!!! step 1 (live session) failed: the dependent parts were not run"
  fi
fi

# ---- artifacts, then the verdict in a fixed order ------------------------------------------------------------
collect "$P_MAIN"
for v in P_rt P_pb P_pd; do [ -n "${!v:-}" ] && collect "${!v}"; done
[ -f tests/harness/oracle_files_README.md ] && cp tests/harness/oracle_files_README.md out/oracle-files/README.md
for n in $PARTS; do
  r="$(cat "$RUNDIR/$n.rc" 2>/dev/null || echo missing)"
  echo "---- part $n: rc=$r"; tail -n 6 "$RUNDIR/$n.log" 2>/dev/null | sed 's/^/    /'
  [ "$r" = 0 ] || rc=1
done
echo "oracle flow rc=$rc in $(( $(date +%s) - T0 ))s; artifacts in $ART and out/oracle-files; part logs in $RUNDIR"
exit $rc
