#!/bin/bash
# Shared shell helpers for the parallel runners (source this). See tests/harness/par.py for the model.
#   par_init WHAT          -> PAR_RUN (id: $PAR_ID or random), PAR_JOBS, installs the cleanup trap
#   par_project INST VAR   -> sets VAR to the compose project name twxpar-<run>-INST and registers it for cleanup
#                             (call it in the parent shell, not in $( ): a subshell would lose the registration)
#   par_cleanup            -> removes exactly the containers/networks/volumes of the registered projects
# Nothing here ever touches the shared `twx` project.
par_init() {
  PAR_WHAT="$1"
  PAR_RUN="$(printf '%s' "${PAR_ID:-}" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9-')"
  [ -n "$PAR_RUN" ] || PAR_RUN="$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
  PAR_JOBS="${JOBS:-}"; [ -n "$PAR_JOBS" ] || PAR_JOBS=$(( $(nproc) / 4 )); [ "$PAR_JOBS" -ge 1 ] || PAR_JOBS=1; [ "$PAR_JOBS" -le 8 ] || [ -n "${JOBS:-}" ] || PAR_JOBS=8
  PAR_PROJECTS=""
  trap 'par_cleanup' EXIT
  trap 'echo "[par] interrupted: cleaning up run $PAR_RUN" >&2; exit 130' INT TERM HUP
}
par_project() { local p="twxpar-$PAR_RUN-$1"; PAR_PROJECTS="$PAR_PROJECTS $p"; printf -v "$2" '%s' "$p"; }
par_cleanup() {
  local p ids
  trap - EXIT
  jobs -p | xargs -r kill 2>/dev/null
  for p in $PAR_PROJECTS; do
    ids="$(docker ps -aq --filter "label=com.docker.compose.project=$p")"
    [ -z "$ids" ] || docker rm -f -v $ids >/dev/null 2>&1
    docker network ls -q --filter "label=com.docker.compose.project=$p" | xargs -r docker network rm >/dev/null 2>&1
    docker volume ls -q --filter "label=com.docker.compose.project=$p" | xargs -r docker volume rm >/dev/null 2>&1
  done
}
