#!/bin/bash
# Shell helpers for the host-wide test slots (source this; see tests/lib/slots.py). Needs python3 on the host.
#
#   slots_hold N LABEL "$@"      FIRST thing in a host script that runs heavy containers (Wine or Xvfb+GUI) in one go:
#                                 re-executes the script under `with_slots.py N` (waits for N free slots, then runs it with
#                                 them held until it exits). A no-op when an outer holder already covers N slots.
#   slots_begin N LABEL / slots_end   hold N slots for a stretch of a script (also inside a background subshell: one
#                                 stretch at a time per shell; the slots are freed at slots_end or when the shell
#                                 dies, even by SIGKILL). slots_begin returns non-zero if N exceeds the limit.
# Anything with its own timeout must start that timer AFTER slots_hold / slots_begin returns.
_SLOTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
slots_hold() {
  local n="$1" label="$2"; shift 2
  [ "${TWX_SLOTS_HELD:-0}" -ge "$n" ] 2>/dev/null && return 0
  exec python3 "$_SLOTS_DIR/with_slots.py" "$n" --label "$label" -- "$(readlink -f "${BASH_SOURCE[1]}")" "$@"
}
slots_begin() {
  local n="$1" label="$2" line
  [ "${TWX_SLOTS_HELD:-0}" -ge "$n" ] 2>/dev/null && return 0
  coproc _SLOTH { python3 "$_SLOTS_DIR/slots.py" hold "$n" "$label"; }
  read -r line <&"${_SLOTH[0]}"
  [ "$line" = ACQUIRED ] || return 1
}
slots_end() {
  [ -n "${_SLOTH_PID:-}" ] || return 0
  eval "exec ${_SLOTH[1]}>&-"            # EOF on the holder's stdin: it releases the slots and exits
  wait "$_SLOTH_PID" 2>/dev/null
  return 0
}
