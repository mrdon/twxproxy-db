#!/bin/bash
# gui_session.sh: one scripted session of the port's Linux GUI build under Xvfb (runs INSIDE a
# twxg/gui-test container, repo at /work). Started by tests/gui/run_gui_session.sh.
#
# Env: BIN (binary, e.g. out/bin/linux-x86_64/twxproxy-gtk2), WS (label: gtk2|qt6),
#      EXIT (tray|menu: leave through the tray menu's Exit or the terminal menu's $ X),
#      SHOTS (1: take the T8 screenshot set), OUT (output dir, under /work).
# Steps: empty program dir -> welcome box -> Setup in new-game mode -> create database `test`
# (1000 sectors, server 127.0.0.1:2002 = tests/gui/fake_server.py, listen 2300) with the keyboard
# -> terminal client: banner, $ menu, $ C connect, relay a line, latency probe -> tray menus,
# History, Setup tabs, About, License, a script window -> exit -> settings file copied out.
set -u
: "${BIN:?}" "${WS:?}" "${EXIT:=tray}" "${SHOTS:=1}" "${OUT:?}"
export DISPLAY=:99 TWXP_FAKE_NOW='2026-03-14 12:00:00' NO_AT_BRIDGE=1
OUTD=/work/$OUT
mkdir -p "$OUTD/full" "$OUTD/term"
P=/tmp/prog
log() { echo "[gui_session $WS] $*" >&2; }
trap 'chown -R "${HOST_UID:-1000}:${HOST_GID:-1000}" "$OUTD"' EXIT

# --- display, window manager, system tray (top-left, like Wine's tray stub) ---
Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >"$OUTD/xvfb.log" 2>&1 &
for i in $(seq 50); do xdpyinfo >/dev/null 2>&1 && break; sleep 0.1; done
openbox >"$OUTD/openbox.log" 2>&1 &
stalonetray --geometry 1x1+0+0 -i 24 --kludges=force_icons_size >"$OUTD/stalonetray.log" 2>&1 &
sleep 1

python3 /work/tests/gui/fake_server.py --port 2002 --log "$OUTD/server-received.bin" &

# --- empty program dir: the binary, and twxp.dll for the icons (as in the original install) ---
rm -rf "$P"; mkdir -p "$P/scripts"
cp "/work/$BIN" "$P/twxproxy"
cp /work/Source/TWX27/TWXP.dll "$P/twxp.dll"
cp -r /work/tests/gui/scripts/. "$P/scripts/"

cd "$P" && ./twxproxy >"$OUTD/twxproxy.log" 2>&1 &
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
tray() { xdotool mousemove 12 12 click 3; sleep 1; }       # right click: popup menu
key() { xdotool key --delay 120 "$@"; sleep 0.4; }
client_click() { # client_click WID X Y : click at client coordinates of a window
  eval "$(xdotool getwindowgeometry --shell "$1")"
  xdotool mousemove $((X + $2)) $((Y + $3)) click 1; sleep 0.5
}
client_click_bottom() { # client_click_bottom WID X DY_FROM_BOTTOM
  eval "$(xdotool getwindowgeometry --shell "$1")"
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
  xdotool windowactivate --sync "$w" 2>/dev/null; key Return
else
  log "no welcome box"; full no-welcome
fi

# --- 2. Setup in new-game mode, create database `test` ---
w=$(wait_win Setup 20) || { log "FAILED: no Setup form"; full failure; kill $GUI_PID; exit 1; }
[ "$SHOTS" = 1 ] && winshot setup-server-newgame Setup
xdotool windowactivate --sync "$w" 2>/dev/null; sleep 0.3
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
key alt+o                       # outer "&OK" (btnOKMain): saves settings, opens DB, listens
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
    log "exit via tray menu"; tray; key x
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
}
exit_gui "$EXIT" phase1
cp "$P/TWX2401.dat" "$OUTD/TWX2401.dat" 2>/dev/null || log "no TWX2401.dat written"
cp "$P/twxp.cfg" "$OUTD/twxp.cfg" 2>/dev/null
ls -la "$P" "$P/data" >"$OUTD/progdir-final.txt" 2>&1
[ "$SHOTS" = 1 ] || exit 0

# --- 5. phase 2: restart (the database opens by itself), load a script, T8 screenshots ---
cd "$P" && ./twxproxy >"$OUTD/twxproxy-phase2.log" 2>&1 &
GUI_PID=$!
for i in $(seq 50); do listening 2300 && break; sleep 0.2; done
sleep 2
term phase2 recv:2 send:'$' recv:1 send:'s' recv:1 send:'s' recv:1 send:'gui_window\r' recv:3 \
  >"$OUTD/term-phase2.txt" 2>&1 &
TERM_PID=$!
sleep 9
winshot script-window "Test Window"
base; tray; menushot tray-popup-running
key s; menushot tray-popup-stop; key Escape Escape
base; tray; key a; menushot tray-popup-stopall; key Escape Escape
# stop the script (Stop All Scripts > All (Including System)): the window goes away
tray; key a a; sleep 1.5
base; tray; menushot tray-popup; key Escape
base; tray; key q; menushot tray-popup-quick; key Escape Escape
base; tray; key b; menushot tray-popup-bot; key Escape Escape
base; tray; key v; menushot tray-popup-view; key Escape Escape
base; tray; key d; menushot tray-popup-data; key Escape Escape
base; tray; key h; menushot tray-popup-help; key Escape Escape
# History via the tray menu: View > History
tray; key v h
if hw=$(wait_win History 10); then
  winshot history-messages History
  client_click_bottom "$hw" 140 16; winshot history-fighters History
  client_click_bottom "$hw" 230 16; winshot history-computer History
  client_click_bottom "$hw" 30 16
  xdotool windowactivate --sync "$hw" 2>/dev/null; base; key alt+v; menushot history-menu-view; key Escape
  xdotool windowactivate --sync "$hw" 2>/dev/null; key alt+c       # &Close
  wait_win History 1 >/dev/null && { log "History still open, Alt+F4"; key alt+F4; }
fi
# Setup via the tray menu, every visible tab
tray; key e
if sw=$(wait_win Setup 10); then
  winshot setup-server Setup
  xdotool windowactivate --sync "$sw"; client_click "$sw" 30 10
  key ctrl+Next; winshot setup-program Setup
  key ctrl+Next; winshot setup-logging Setup
  key ctrl+Next; winshot setup-autorun Setup
  key Escape; xdotool windowactivate --sync "$sw"; key alt+c   # outer &Cancel
  sleep 0.5; wait_win Setup 1 >/dev/null && { log "Setup still open, Alt+F4"; key alt+F4; }
fi
# About (Help > About) and License (About's &License)
tray; key h a
if aw=$(wait_win About 10); then
  winshot about About
  xdotool windowactivate --sync "$aw"; key alt+l
  if lw=$(wait_win "License Agreement" 10); then
    winshot license "License Agreement"; xdotool windowactivate --sync "$lw"; key alt+o
  fi
  xdotool windowactivate --sync "$aw" 2>/dev/null; key alt+c
fi
wait $TERM_PID
exit_gui tray phase2
