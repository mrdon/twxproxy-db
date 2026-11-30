#!/bin/bash
# gui_session.sh: one scripted session of the port's Linux GUI build under Xvfb (runs INSIDE a
# twxg/gui-test container, repo at /work). Started by tests/gui/run_gui_session.sh.
#
# Env: BIN (binary, e.g. out/bin/linux-x86_64/twxp-gtk2), WS (label: gtk2|qt6|win32;
#      win32 = the win64 .exe under Wine in a twx/wine-base container, like the reference set),
#      EXIT (tray|menu: leave through the tray menu's Exit or the terminal menu's $ X),
#      SHOTS (1: take the T8 screenshot set), OUT (output dir, under /work).
# Steps: empty program dir -> welcome box -> Setup in new-game mode -> create database `test`
# (1000 sectors, server 127.0.0.1:2002 = tests/gui/fake_server.py, listen 2300) with the keyboard
# -> terminal client: banner, $ menu, $ C connect, relay a line, latency probe -> tray menus,
# History, Setup tabs, About, License, a script window -> exit -> settings file copied out.
set -u
: "${BIN:?}" "${WS:?}" "${EXIT:=tray}" "${SHOTS:=1}" "${OUT:?}"
export DISPLAY=:99 TWXP_FAKE_NOW='2026-03-14 12:00:00' TWXP_TEST_MODE=1 NO_AT_BRIDGE=1
OUTD=/work/$OUT
mkdir -p "$OUTD/full" "$OUTD/term"
P=/tmp/prog
FAILURES=0
EXE=./twxp
if [ "$WS" = win32 ]; then
  P=/wine/drive_c/twxport; EXE="wine ./twxp.exe"; export WINEPREFIX=/wine WINEDEBUG=-all
fi
log() { echo "[gui_session $WS] $*" >&2; }
trap 'chown -R "${HOST_UID:-1000}:${HOST_GID:-1000}" "$OUTD"' EXIT

# --- display, window manager, system tray (top-left, like Wine's tray stub) ---
Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >"$OUTD/xvfb.log" 2>&1 &
for i in $(seq 50); do xdpyinfo >/dev/null 2>&1 && break; sleep 0.1; done
if [ "$WS" = win32 ]; then
  # as tests/gui/reference: no window manager, Wine draws the frames; Wine's tray stub (top-left)
  wine reg add 'HKCU\Software\Wine\X11 Driver' /v Managed /t REG_SZ /d N /f >/dev/null 2>&1
else
  openbox >"$OUTD/openbox.log" 2>&1 &
  stalonetray --geometry 1x1+0+0 -i 24 --kludges=force_icons_size >"$OUTD/stalonetray.log" 2>&1 &
fi
sleep 1

python3 /work/tests/gui/fake_server.py --port 2002 --log "$OUTD/server-received.bin" &

# --- empty program dir: the binary, and twxp.dll for the icons (as in the original install) ---
rm -rf "$P"; mkdir -p "$P/scripts"
if [ "$WS" = win32 ]; then cp "/work/$BIN" "$P/twxp.exe"; else cp "/work/$BIN" "$P/twxp"; fi
cp /work/Source/TWX27/TWXP.dll "$P/twxp.dll"
cp -r /work/tests/gui/scripts/. "$P/scripts/"

cd "$P" && $EXE >"$OUTD/twxproxy.log" 2>&1 &
GUI_PID=$!

# --- helpers ---
wait_win() { # wait_win TITLE SECONDS -> window id
  local i w
  for i in $(seq $(( $2 * 5 ))); do
    w=$(xdotool search --onlyvisible --name "^$1\$" 2>/dev/null | tail -1)
    [ -n "$w" ] && { echo "$w"; return 0; }
    sleep 0.2
  done
  return 1
}
activate() { xdotool windowactivate --sync "$1" 2>/dev/null || xdotool windowfocus --sync "$1" 2>/dev/null; sleep 0.2; }
full() { import -window root "$OUTD/full/$1.png"; }
winshot() { # winshot ID TITLE : full screen + the window with its frame
  local w; w=$(wait_win "$2" 10) || { log "no window '$2' for $1"; full "$1"; return 1; }
  sleep 0.8; full "$1"
  import -frame -window "$w" "$OUTD/$1.png" 2>/dev/null || import -window "$w" "$OUTD/$1.png"
  echo "$1 $(xdotool getwindowgeometry "$w" | tr '\n' ' ')" >>"$OUTD/geometry.txt"
}
base() { xdotool mousemove 1200 1000; sleep 0.3; import -window root /tmp/base.png; }
menushot() { # menushot ID : crop = bounding box of what changed since `base`
  sleep 0.8; full "$1"
  local g; g=$(convert /tmp/base.png "$OUTD/full/$1.png" -compose difference -composite \
               -threshold 0 -trim -format '%wx%h%O' info: 2>/dev/null)
  if [ -n "$g" ]; then convert "$OUTD/full/$1.png" -crop "$g" +repage "$OUTD/$1.png"; fi
  echo "$1 menu $g" >>"$OUTD/geometry.txt"
}
# right click on the tray icon: popup menu (stalonetray at +0+0; Wine's tray stub icon at 13,39)
if [ "$WS" = win32 ]; then
  tray() { xdotool mousemove 13 39 click 3; sleep 1; }
else
  tray() { xdotool mousemove 12 12 click 3; sleep 1; }
fi
# Tray menu items. Linux widgetsets: the menu mnemonics (keyboard). Wine: the popup does not get
# keyboard focus (as tests/gui/reference found for the original), so items are hovered/clicked at
# fixed rows. The port's menu items are 22 px high under Wine (the LCL owner-draws items of a
# menu with Images), the original's 19 px (tests/gui/reference/take_reference.sh).
MENU_STATE=idle
declare -A KEYS=([connect]=c [load]=l [stop]=s [stopall]=a [quick]=q [bot]=b [view]=v [data]=d
                 [help]=h [setup]=e [exit]=x)
declare -A ROW_idle=([connect]=52 [load]=82 [quick]=104 [bot]=126 [view]=155 [data]=177 [help]=199
                     [setup]=221 [exit]=250)
declare -A ROW_running=([connect]=52 [load]=82 [stop]=104 [stopall]=126 [quick]=148 [bot]=170
                        [view]=199 [data]=221 [help]=243 [setup]=265 [exit]=294)
row() { local -n R="ROW_$MENU_STATE"; echo "${R[$1]}"; }
menu_sub() { # menu_sub ITEM : open the tray popup and the item's submenu
  tray
  if [ "$WS" = win32 ]; then xdotool mousemove 60 "$(row "$1")"; sleep 1.2; else key "${KEYS[$1]}"; fi
}
menu_click() { # menu_click ITEM : a plain item
  tray
  if [ "$WS" = win32 ]; then xdotool mousemove 60 "$(row "$1")" click 1; sleep 0.5; else key "${KEYS[$1]}"; fi
}
menu_subclick() { # menu_subclick ITEM N KEY : the N-th (0-based) entry of ITEM's submenu (KEY: its mnemonic)
  menu_sub "$1"
  if [ "$WS" = win32 ]; then
    local y; y=$(( $(row "$1") + 22 * $2 )); local x=190
    xdotool mousemove $x "$(row "$1")"; sleep 0.3; xdotool mousemove $x $y click 1; sleep 0.5
  else key "$3"; fi
}
menu_close() { if [ "$WS" = win32 ]; then xdotool mousemove 1100 950 click 1; sleep 0.5; else key Escape Escape; fi; }

# next page of the Setup PageControl (gtk2: Ctrl+PgDn; Qt and Windows: Ctrl+Tab)
if [ "$WS" = gtk2 ]; then NEXTTAB=ctrl+Next; else NEXTTAB=ctrl+Tab; fi
key() { xdotool key --delay 120 "$@"; sleep 0.4; }
client_click() { # client_click WID X Y : click at client coordinates of a window
  eval "$(xdotool getwindowgeometry --shell "$1")"
  xdotool mousemove $((X + $2)) $((Y + $3)) click 1; sleep 0.5
}
client_click_bottom() { # client_click_bottom WID X DY_FROM_BOTTOM
  eval "$(xdotool getwindowgeometry --shell "$1")"
  if [ "$WS" != win32 ]; then
    # xdotool reports a wrong position for windows under openbox (Qt, and GTK2 for this window):
    # the corner is xwininfo's
    X=$(xwininfo -id "$1" | sed -n 's/.*Absolute upper-left X: *//p')
    Y=$(xwininfo -id "$1" | sed -n 's/.*Absolute upper-left Y: *//p')
  fi
  xdotool mousemove $((X + $2)) $((Y + HEIGHT - $3)) click 1; sleep 0.5
}
listening() { python3 - "$1" <<'PY'
import sys
port = int(sys.argv[1])
for f in ("/proc/net/tcp", "/proc/net/tcp6"):
    for ln in open(f).read().splitlines()[1:]:
        p = ln.split()
        if p[3] == "0A" and int(p[1].split(":")[1], 16) == port:
            sys.exit(0)
sys.exit(1)
PY
}
term() { python3 /work/tests/gui/term.py --port 2300 --out "$OUTD/term/$1" "${@:2}"; }

# --- 1. welcome box (data\ is missing) ---
if w=$(wait_win Information 20); then
  [ "$SHOTS" = 1 ] && winshot dialog-welcome Information
  activate "$w"; key Return
else
  log "no welcome box"; full no-welcome
fi

# --- 2. Setup in new-game mode, create database `test` ---
w=$(wait_win Setup 20) || { log "FAILED: no Setup form"; full failure; kill $GUI_PID; exit 1; }
[ "$SHOTS" = 1 ] && winshot setup-server-newgame Setup
activate "$w"; sleep 0.3
# focus is on Name (btnAddClick); tab order: Name, Server address, Server Port, RLogin,
# Listening Port, Sectors (gui/FormSetup.lfm TabOrder)
key ctrl+a; xdotool type --delay 60 test
key Tab ctrl+a; xdotool type --delay 60 127.0.0.1
key Tab ctrl+a; xdotool type --delay 60 2002
key Tab Tab ctrl+a; xdotool type --delay 60 2300
key Tab ctrl+a; xdotool type --delay 60 1000
[ "$SHOTS" = 1 ] && winshot setup-server-filled Setup
key alt+o                       # inner "&OK" (btnSave): creates data\test.xdb
sleep 1
[ -e "$P/data/test.xdb" ] || log "data/test.xdb not created by inner OK"
if [ "$WS" = win32 ]; then         # outer "&OK" (btnOKMain): saves settings, opens DB, listens
  # under Wine the second Alt+O does not reach the button: click it (client 253,363 + frame 4,30)
  eval "$(xdotool getwindowgeometry --shell "$w")"; xdotool mousemove $((X + 257)) $((Y + 393)) click 1
else
  key alt+o
fi
for i in $(seq 50); do listening 2300 && break; sleep 0.2; done
listening 2300 && log "listening on 2300" || { log "FAILED: not listening"; full failure; }
ls -la "$P" "$P/data" >"$OUTD/progdir-after-setup.txt" 2>&1
cp "$P/TWX2401.dat" "$OUTD/TWX2401-after-setup.dat" 2>/dev/null

# --- 3. terminal: banner, $ menu, connect, relay, latency (stays connected until exit) ---
term session recv:2 send:'$' recv:1.5 send:'c' recv:3 send:'hello proxy\r' recv:1.5 latency:200 \
  >"$OUTD/term-session.txt" 2>&1
grep -a -q "hello proxy" "$OUTD/server-received.bin" && log "relay: server received the line" \
  || log "FAILED: relay: line not seen by the server"

# --- 4. exit (phase 1) ---
exit_gui() { # exit_gui tray|menu STATUSFILE
  if [ "$1" = tray ]; then
    log "exit via tray menu"; menu_click exit
  else
    log "exit via \$ X"; term "exit-$2" send:'$' recv:1 send:'x' recv:3
  fi
  for i in $(seq 60); do kill -0 $GUI_PID 2>/dev/null || break; sleep 0.25; done
  if kill -0 $GUI_PID 2>/dev/null; then
    log "FAILED: still running after exit"; full "exit-failure-$2"; kill $GUI_PID
    echo "still-running" >"$OUTD/exit-status-$2"
  else
    wait $GUI_PID; rc=$?; log "exited rc=$rc"; echo "$rc" >"$OUTD/exit-status-$2"
  fi
  # (an `[ -e ] && cp` as the last command made the function, and the whole script, exit 1
  # whenever there was no console log: every non-Windows run)
  if [ -e "$P/twxp-console.log" ]; then cp "$P/twxp-console.log" "$OUTD/twxp-console-$2.log"; fi
  return 0
}
exit_gui "$EXIT" phase1
cp "$P/TWX2401.dat" "$OUTD/TWX2401.dat" 2>/dev/null || log "no TWX2401.dat written"
cp "$P/twxp.cfg" "$OUTD/twxp.cfg" 2>/dev/null
ls -la "$P" "$P/data" >"$OUTD/progdir-final.txt" 2>&1
[ "$SHOTS" = 1 ] || exit 0

# --- 5. phase 2: restart (the database opens by itself), load a script, T8 screenshots ---
cd "$P" && $EXE >"$OUTD/twxproxy-phase2.log" 2>&1 &
GUI_PID=$!
for i in $(seq 50); do listening 2300 && break; sleep 0.2; done
sleep 2
term phase2 recv:2 send:'$' recv:1 send:'s' recv:1 send:'s' recv:1 send:'gui_window\r' recv:3 \
  >"$OUTD/term-phase2.txt" 2>&1 &
TERM_PID=$!
sleep 9
winshot script-window "Test Window"
MENU_STATE=running
base; tray; menushot tray-popup-running; menu_close
base; menu_sub stop; menushot tray-popup-stop; menu_close
base; menu_sub stopall; menushot tray-popup-stopall; menu_close
# stop the script (Stop All Scripts > All (Including System)): the window goes away
menu_subclick stopall 0 a; sleep 1.5
MENU_STATE=idle
base; tray; menushot tray-popup; menu_close
base; menu_sub quick; menushot tray-popup-quick; menu_close
base; menu_sub bot; menushot tray-popup-bot; menu_close
base; menu_sub view; menushot tray-popup-view; menu_close
base; menu_sub data; menushot tray-popup-data; menu_close
base; menu_sub help; menushot tray-popup-help; menu_close
# History via the tray menu: View > History
menu_subclick view 0 h
if hw=$(wait_win History 10); then
  winshot history-messages History
  client_click_bottom "$hw" 140 16; winshot history-fighters History
  client_click_bottom "$hw" 230 16; winshot history-computer History
  client_click_bottom "$hw" 30 16
  # the three views must be three different pictures (a click that missed its tab shows the same one)
  for pair in "history-messages history-fighters" "history-messages history-computer" "history-fighters history-computer"; do
    set -- $pair
    if [ -e "$OUTD/$1.png" ] && cmp -s "$OUTD/$1.png" "$OUTD/$2.png"; then
      log "FAILED: $1 and $2 are the same picture: a History tab click missed"; FAILURES=$((FAILURES + 1))
    fi
  done
  activate "$hw"; base; key alt+v; menushot history-menu-view; key Escape
  activate "$hw"; key alt+c       # &Close
  wait_win History 1 >/dev/null && { log "History still open, Alt+F4"; key alt+F4; }
fi
# Setup via the tray menu, every visible tab
menu_click setup
if sw=$(wait_win Setup 10); then
  winshot setup-server Setup
  activate "$sw"; client_click "$sw" 30 10
  if [ "$WS" = qt6 ]; then
    # Qt: Ctrl+Tab does not switch the PageControl here; click the tab headers. xdotool reports
    # a wrong position for Qt windows under openbox, so use xwininfo's absolute client corner.
    qx=$(xwininfo -id "$sw" | sed -n 's/.*Absolute upper-left X: *//p')
    qy=$(xwininfo -id "$sw" | sed -n 's/.*Absolute upper-left Y: *//p')
    xdotool mousemove $((qx + 97)) $((qy + 12)) click 1; sleep 0.5; winshot setup-program Setup
    xdotool mousemove $((qx + 167)) $((qy + 12)) click 1; sleep 0.5; winshot setup-logging Setup
    xdotool mousemove $((qx + 244)) $((qy + 12)) click 1; sleep 0.5; winshot setup-autorun Setup
  elif [ "$WS" = win32 ]; then
    # Wine: Ctrl+Tab does not reach the tab control either; the window (Wine-drawn frame
    # included) starts at xwininfo's corner, tab headers 44 px below its top
    qx=$(xwininfo -id "$sw" | sed -n 's/.*Absolute upper-left X: *//p')
    qy=$(xwininfo -id "$sw" | sed -n 's/.*Absolute upper-left Y: *//p')
    xdotool mousemove $((qx + 75)) $((qy + 44)) click 1; sleep 0.5; winshot setup-program Setup
    xdotool mousemove $((qx + 128)) $((qy + 44)) click 1; sleep 0.5; winshot setup-logging Setup
    xdotool mousemove $((qx + 184)) $((qy + 44)) click 1; sleep 0.5; winshot setup-autorun Setup
  else
    key $NEXTTAB; winshot setup-program Setup
    key $NEXTTAB; winshot setup-logging Setup
    key $NEXTTAB; winshot setup-autorun Setup
  fi
  key Escape; activate "$sw"; key alt+c   # outer &Cancel
  sleep 0.5; wait_win Setup 1 >/dev/null && { log "Setup still open, Alt+F4"; key alt+F4; }
fi
# About (Help > About) and License (About's &License)
menu_subclick help 3 a
if aw=$(wait_win About 10); then
  winshot about About
  activate "$aw"; key alt+l
  if lw=$(wait_win "License Agreement" 10); then
    winshot license "License Agreement"; activate "$lw"; key alt+o
  fi
  activate "$aw"; key alt+c
fi
wait $TERM_PID
exit_gui tray phase2
[ "$FAILURES" = 0 ] || exit 1
