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

# ---- GUI-automation helpers shared by twx-export-twx, twx-import-twx, twx-setup-logging, twx-play-cap ----
# Facts (observed on 2.7.00a under Wine, 1280x1024 Xvfb):
#  * The tray popup opens with a right click on the tray icon at (13,39). Its layout depends on state
#    (connected: "Disconnect"; a script running: extra "Stop Script" / "Stop All Scripts" rows shift
#    everything below by 38 px), so the helpers select items with their mnemonic keys instead of
#    coordinates (twx_tray_keys): View=v (History=h, Play Log/Capture File=p), Data=d (Recording=r,
#    Export Warp Data=e, Import Warp Data=i, Export Bubble List=b, Export Deadend List=d,
#    Export TWX File=t, Import TWX File=w), Setup=e, Exit=x. (Disconnected, no script: View (48,144),
#    Data (49,163), Setup (51,201), Export TWX (186,282), Import TWX (186,301), Play (199,163).)
#  * Delphi dialogs are centred on the screen. A Wine file dialog is 557x360; its "File name" edit is at
#    (+309,+304) from the dialog's top-left. MessageDlg windows are titled Information / Confirm /
#    Error / Warning; buttons sit at +72 from the top.
#  * The Setup form is not really closed by OK/Cancel: its X window stays mapped as a ghost that no
#    longer repaints or reacts. `twx-tray setup` always brings the live form back (Program tab first).

twx_fail() {        # twx_fail MESSAGE : report, screenshot, exit 1 (loud failure for every helper)
  local me; me="$(basename "$0")"
  echo "$me: FAILED: $*" >&2
  twx-screenshot "/work/out/${me}-failure.png" >&2 || true
  exit 1
}

twx_tray_keys() {   # twx_tray_keys KEY [KEY...] : right-click the tray icon, then press mnemonic keys
  twx_rclick 13 39
  local k
  for k in "$@"; do xdotool key "$k"; sleep 0.5; done
}

twx_tray_path() {   # twx_tray_path X Y [X Y ...] : right-click the tray icon, then click each menu point
  twx_rclick 13 39
  while [ $# -ge 2 ]; do twx_click "$1" "$2"; sleep 0.5; shift 2; done
}

twx_winpath() {     # unix absolute path -> Wine path on Z:
  case "$1" in /*) echo "Z:${1//\//\\}" ;; *) echo "twx: path must be absolute: $1" >&2; return 1 ;; esac
}

twx_win_geom() {    # twx_win_geom WID : sets WX WY WW WH
  eval "$(xdotool getwindowgeometry --shell "$1" | sed -e 's/^X=/WX=/' -e 's/^Y=/WY=/' -e 's/^WIDTH=/WW=/' -e 's/^HEIGHT=/WH=/')"
}

twx_dialog_name() { # twx_dialog_name SECONDS : wait for a MessageDlg-style window, print its title
  local i=0 w n
  while :; do
    for w in $(xdotool search --onlyvisible --name '^(Information|Confirm|Error|Warning)$' 2>/dev/null); do
      n="$(xdotool getwindowname "$w")"; echo "$w $n"; return 0
    done
    i=$((i+1)); [ "$i" -ge "$(( $1 * 5 ))" ] && return 1
    sleep 0.2
  done
}

twx_msgbox_click() { # twx_msgbox_click WID ok|yes|no
  twx_win_geom "$1"
  case "$2" in
    ok)  twx_click $(( WX + WW / 2 )) $(( WY + 72 )) ;;
    yes) twx_click $(( WX + WW / 2 - 41 )) $(( WY + 72 )) ;;
    no)  twx_click $(( WX + WW / 2 + 39 )) $(( WY + 72 )) ;;
    *) echo "twx_msgbox_click: bad button $2" >&2; return 1 ;;
  esac
}

twx_file_dialog() { # twx_file_dialog TITLE UNIXPATH : type the path into a Wine file dialog and press Enter
  local w
  w="$(twx_wait_window "$1" 15)" || return 1
  sleep 0.6
  twx_win_geom "$w"
  twx_settext $(( WX + 309 )) $(( WY + 304 )) "$(twx_winpath "$2")" || return 1
  xdotool key Return
}

twx_cb() {          # twx_cb X Y : print 1 if the checkbox centred at X,Y is ticked (black check mark pixels)
  local n
  n="$(import -window root -crop 7x7+$(( $1 - 3 ))+$(( $2 - 3 )) -depth 8 txt:- | grep -c -E '#(0|1|2|3)[0-9A-F]{5} ')"
  [ "$n" -gt 5 ] && echo 1 || echo 0
}

twx_cpu_ticks() {   # utime+stime (clock ticks) of every twxp.exe/wine process, summed
  local t=0 p
  for p in $(pgrep -f 'twxp.exe'); do
    t=$(( t + $(awk '{print $14+$15}' "/proc/$p/stat" 2>/dev/null || echo 0) ))
  done
  echo "$t"
}

twx_wait_idle() {   # twx_wait_idle SECONDS : wait until TWXP's CPU use is near its idle baseline
  # (an idle Wine TWXP burns ~2 ticks per 1.5 s on timers; real work such as an import burns tens)
  local i=0 a b
  while :; do
    a="$(twx_cpu_ticks)"; sleep 1.5; b="$(twx_cpu_ticks)"
    [ "$(( b - a ))" -le 8 ] && return 0
    i=$((i+1)); [ "$i" -ge "$(( $1 / 2 + 1 ))" ] && return 1
  done
}

# Application-level exception boxes (Delphi Application.OnException) are titled "TWX Proxy" and are small; the real
# main window of that name is 1x1. They are modal: while one is up no tray menu works. Dismiss them (OK) after
# saving a screenshot of each to /work/out/twx-errorbox-N.png; print the count.
twx_dismiss_errors() {
  local n=0 w
  for w in $(xdotool search --onlyvisible --name '^TWX Proxy$' 2>/dev/null); do
    twx_win_geom "$w"
    if [ "$WW" -gt 20 ] && [ "$WW" -lt 700 ]; then
      n=$((n+1))
      twx-screenshot "/work/out/twx-errorbox-$(date +%H%M%S)-$n.png" >/dev/null 2>&1 || true
      twx_click $(( WX + WW / 2 )) $(( WY + WH - 21 ))
      sleep 0.6
    fi
  done
  echo "$n"
}

# The Windows file dialogs change the process's current directory and the original's export / import /
# play-capture handlers do not restore it (only miLoadClick does: SetCurrentDir(FProgramDir) after its dialog).
# Afterwards relative lookups such as `scripts\name.ts` fail ("Cannot open file C:\TWX27\name"). Opening the
# tray "Load Script" dialog and cancelling it runs that SetCurrentDir, so every dialog helper ends with this
# unless TWX_NO_CWD_RESET=1 (used by the test that demonstrates the quirk).
twx_reset_cwd() {
  [ "${TWX_NO_CWD_RESET:-0}" = 1 ] && return 0
  twx_tray_keys l
  twx_wait_window "Load Script" 15 >/dev/null || twx_fail "'Load Script' dialog (cwd reset) did not appear"
  sleep 0.6
  xdotool key Escape
  sleep 0.8
  if xdotool search --onlyvisible --name '^Load Script$' >/dev/null 2>&1; then
    local w; w="$(xdotool search --onlyvisible --name '^Load Script$' | head -1)"
    twx_win_geom "$w"
    twx_click $(( WX + 502 )) $(( WY + 333 ))      # Cancel button
    sleep 0.8
    xdotool search --onlyvisible --name '^Load Script$' >/dev/null 2>&1 && twx_fail "'Load Script' dialog would not close"
  fi
}
