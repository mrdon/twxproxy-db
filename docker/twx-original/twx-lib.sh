# shellcheck shell=bash
# Shared helpers for the twx-original scripts (sourced).

twx_build_dir() {   # print the Wine C: dir (unix path) for a build name
  case "${1:-$TWX_BUILD}" in
    2.7.00a|27|2.7) echo /wine/drive_c/TWX27 ;;
    2.6.21a|2621|2.6) echo /wine/drive_c/TWX2621 ;;
    *) echo "twx: unknown build '$1' (expected 2.7.00a or 2.6.21a)" >&2; return 1 ;;
  esac
}

# True if TCP port $1 is in LISTEN state on any local address. Reads /proc, so
# it never opens a connection to TWX (a connect would show up as an "Active
# connection detected" broadcast on every attached terminal).
twx_port_listening() {
  python3 - "$1" <<'PY'
import sys
port = int(sys.argv[1])
for f in ("/proc/net/tcp", "/proc/net/tcp6"):
    try:
        lines = open(f).read().splitlines()[1:]
    except OSError:
        continue
    for ln in lines:
        p = ln.split()
        if p[3] == "0A" and int(p[1].split(":")[1], 16) == port:
            sys.exit(0)
sys.exit(1)
PY
}

twx_wait_port() {   # twx_wait_port PORT SECONDS
  local i=0
  while ! twx_port_listening "$1"; do
    i=$((i+1)); [ "$i" -ge "$(( $2 * 5 ))" ] && return 1
    sleep 0.2
  done
}

twx_wait_window() { # twx_wait_window NAME SECONDS -> prints window id
  local i=0 w
  while :; do
    w="$(xdotool search --onlyvisible --name "^$1\$" 2>/dev/null | head -1)"
    [ -n "$w" ] && { echo "$w"; return 0; }
    i=$((i+1)); [ "$i" -ge "$(( $2 * 5 ))" ] && return 1
    sleep 0.2
  done
}

# xdotool helpers (absolute screen coordinates; Xvfb is always 1280x1024 and
# TWX centres its Setup form, so the layout is fixed).
twx_click() { xdotool mousemove "$1" "$2"; sleep 0.15; xdotool click 1; sleep 0.35; }
twx_rclick() { xdotool mousemove "$1" "$2"; sleep 0.15; xdotool click 3; sleep 0.6; }
twx_settext() {     # twx_settext X Y TEXT : click a TEdit, replace its content
  twx_click "$1" "$2"
  xdotool key Home shift+End
  xdotool type --delay 40 -- "$3"
  sleep 0.2
}
