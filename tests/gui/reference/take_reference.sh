#!/bin/bash
# take_reference.sh : runs INSIDE a throw-away twx/twx-original container (see
# run_reference.sh). Drives the ORIGINAL TWX Proxy 2.7.00a GUI under Wine/Xvfb and
# writes the reference screenshot set + manifest.json to $OUT.
#
# Display: Xvfb :99 1280x1024x24, Wine default DPI (96). Wine runs with
# "Managed"=N (HKCU\Software\Wine\X11 Driver) so that, without a window manager,
# Wine itself draws the Windows-style non-client area (caption bar, border,
# min/max/close buttons). Otherwise Xvfb shows bare client areas.
#
# Phase 1: no data\ dir, no twxp.cfg -> "Welcome" box, Setup in <New Game> mode,
#          database `test` created through the real Setup form, then tray > Exit.
# Phase 2: restart with test.xdb (twxp.cfg now holds the default [Bot:*] and
#          [QuickLoad] sections) and capture tray menus, Setup tabs, About,
#          License, History, Load Script dialog and a script window.
set -u
OUT="${OUT:-/repo/out/gui/reference}"
HERE="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99 WINEPREFIX=/wine WINEDEBUG=-all
TWX=/wine/drive_c/TWX27
. /usr/local/bin/twx-lib.sh

mkdir -p "$OUT/full"
rm -f "$OUT"/*.png "$OUT"/full/*.png "$OUT/manifest.json"
JSONL="$OUT/.manifest.jsonl"; : > "$JSONL"
log() { echo "[take_reference] $*" >&2; }
die() { log "FAILED: $*"; import -window root "$OUT/failure.png"; exit 1; }

# ---------------------------------------------------------------- helpers
record() {  # record ID TITLE X Y W H HOW NOTES
  python3 - "$@" >> "$JSONL" <<'PY'
import json, sys
i, t, x, y, w, h, how, notes = sys.argv[1:9]
print(json.dumps({"id": i, "file": f"{i}.png", "full_file": f"full/{i}.png",
                  "window_title": t,
                  "window_geometry": {"x": int(x), "y": int(y), "w": int(w), "h": int(h)},
                  "how": how, "notes": notes}))
PY
}
shot() {    # shot ID TITLE X Y W H HOW NOTES : full screenshot + crop
  import -window root "$OUT/full/$1.png"
  convert "$OUT/full/$1.png" -crop "${5}x${6}+${3}+${4}" +repage "$OUT/$1.png"
  record "$@"
  log "shot $1 (${5}x${6}+${3}+${4})"
}
wgeom() {   # wgeom WID -> "X Y W H" (outer window incl. Wine-drawn frame)
  eval "$(xdotool getwindowgeometry --shell "$1")"
  echo "$X $Y $WIDTH $HEIGHT"
}
winshot() { # winshot ID TITLE HOW NOTES
  local w g
  w="$(twx_wait_window "$2" 20)" || die "window '$2' not found for $1"
  sleep 1.5
  g="$(wgeom "$w")"
  # shellcheck disable=SC2086
  shot "$1" "$2" $g "$3" "$4"
}
menushot() { # menushot ID TITLE HOW NOTES [X Y W H of a window to include]
  # Crop = bounding box of all visible popup-menu windows (+ the optional window);
  # pixels outside those rectangles are made transparent, so the desktop and the
  # tray stub behind the menus do not show in the cropped PNG.
  local id="$1" t="$2" how="$3" notes="$4" rects g; shift 4
  sleep 1.2
  rects="$({ python3 "$HERE/menuwins.py"; [ $# -eq 4 ] && echo "$@"; })"
  [ -n "$(python3 "$HERE/menuwins.py")" ] || die "no popup menu visible for $id"
  import -window root "$OUT/full/$id.png"
  g="$(python3 - "$OUT/full/$id.png" "$OUT/$id.png" "$rects" <<'PY'
import subprocess, sys
r = [list(map(int, l.split())) for l in sys.argv[3].splitlines() if l.strip()]
x0 = min(a[0] for a in r); y0 = min(a[1] for a in r)
x1 = max(a[0] + a[2] for a in r); y1 = max(a[1] + a[3] for a in r)
cmd = ["convert", "-size", f"{x1-x0}x{y1-y0}", "xc:none"]
for x, y, w, h in r:
    cmd += ["(", sys.argv[1], "-crop", f"{w}x{h}+{x}+{y}", "+repage", ")",
            "-geometry", f"+{x-x0}+{y-y0}", "-composite"]
subprocess.run(cmd + [sys.argv[2]], check=True)
print(x0, y0, x1 - x0, y1 - y0)
PY
)" || die "menu crop failed for $id"
  # shellcheck disable=SC2086
  record "$id" "$t" $g "$how" "$notes"
  log "menushot $id ($g)"
}
tray_open() { twx_rclick 13 39; sleep 0.8; }      # Wine tray stub: icon at top-left
# The tray popup does not reliably get keyboard focus (TrackPopupMenu without a
# foreground owner), so menu items are hovered/clicked at fixed rows. The popup
# opens at (13,39); item centres (y) are fixed at 1280x1024 / 96 dpi:
#   idle:    Connect 52, Load Script 79, Quick Load 98, Load Bot 117, View 143,
#            Data 162, Help 181, Setup 201, Exit 228
#   running: Connect 52, Load Script 79, Stop Script 98, Stop All 117, Quick 136,
#            Bot 155, View 182, Data 201, Help 220, Setup 239, Exit 266
# Submenus open to the right (x >= 124 idle, >= 140 running) with their first
# item level with the parent item, rows 19 px apart.
tray_item() { tray_open; twx_click 60 "$1"; }                 # click a plain item
tray_sub()  { tray_open; xdotool mousemove 60 "$1"; sleep 1.2; }   # hover a submenu parent
menus_close() { twx_click 1100 950; sleep 0.5; }  # click empty desktop
park_mouse() { xdotool mousemove 1100 950; sleep 0.3; }
click_rel() { # click_rel WID DX DY
  local g; read -r gx gy _ _ <<<"$(wgeom "$1")"
  twx_click $(( gx + $2 )) $(( gy + $3 ))
}
settext_rel() { # settext_rel WID DX DY TEXT
  local g; read -r gx gy _ _ <<<"$(wgeom "$1")"
  twx_settext $(( gx + $2 )) $(( gy + $3 )) "$4"
}
wait_gone() { # wait_gone TITLE SECONDS
  local i
  for i in $(seq 1 $(( $2 * 5 ))); do
    [ -z "$(xdotool search --onlyvisible --name "^$1\$" 2>/dev/null)" ] && return 0
    sleep 0.2
  done
  return 1
}

# ---------------------------------------------------------------- environment
rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
for i in $(seq 1 100); do xdpyinfo >/dev/null 2>&1 && break; sleep 0.1; done
xdpyinfo >/dev/null 2>&1 || die "Xvfb did not start"
grep -q twxu.twfm.net /etc/hosts || echo "127.0.0.1 twxu.twfm.net" >> /etc/hosts
wine reg add 'HKCU\Software\Wine\X11 Driver' /v Managed /t REG_SZ /d N /f >/dev/null 2>&1
wineserver -w
WINE_VERSION="$(wine --version)"

# trivial fake game server on 127.0.0.1:2002 (never actually connected to here)
python3 -c '
import socket
s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 2002)); s.listen(5)
while True:
    c, _ = s.accept(); c.sendall(b"Fake TWGS banner\r\n")
' >/tmp/fake-twgs.log 2>&1 &

cd "$TWX" || die "no $TWX"
rm -rf data logs twxp.cfg ./*.dat      # data\ missing -> Welcome box
# dummy scripts (Quick Load entries, a bot script, the window test script)
mkdir -p Scripts/Pack
printf 'echo "test"\r\n' > Scripts/1_Test.ts
cp Scripts/1_Test.ts Scripts/Misc.ts
cp Scripts/1_Test.ts Scripts/Pack/x.ts
printf 'dummy' > Scripts/z-bot.cts    # makes [Bot:Zed] "Zed Bot Unleashed" appear
printf 'window test 300 200 "Test Window" ontop\r\nsetWindowContents test "Line one*Line two*"\r\npause\r\n' \
  > Scripts/gui_window.ts

# ================================================================ PHASE 1
log "phase 1: first start without data\\"
wine ./twxp.exe >/tmp/twxp1.log 2>&1 &
winshot dialog-welcome Information \
  "First start of twxp.exe with no data\\ directory and no twxp.cfg." \
  "Modal MessageBox (MB_ICONINFORMATION) shown before the Setup form."
xdotool key Return; sleep 0.5
if [ -n "$(xdotool search --onlyvisible --name '^Information$' 2>/dev/null)" ]; then
  w="$(xdotool search --onlyvisible --name '^Information$' | head -1)"; click_rel "$w" 180 196
fi
winshot setup-server-newgame Setup \
  "First start (no database): after OK on the Welcome box TWX opens Setup by itself; Server tab, <New Game> being edited (Name field focused and selected)." \
  "Form shows top-centred (y=0). Game combo empty, Add/Edit/Reset/Delete and outer OK/Cancel disabled while editing."
SW="$(twx_wait_window Setup 5)"
settext_rel "$SW" 228 150 test
settext_rel "$SW" 228 171 127.0.0.1
settext_rel "$SW" 150 192 2002
settext_rel "$SW" 150 213 2300
settext_rel "$SW" 247 213 1000
click_rel "$SW" 142 351     # inner OK -> creates data\test.xdb
sleep 1
click_rel "$SW" 257 394     # outer OK -> opens DB, starts listener
twx_wait_port 2300 30 || die "not listening on 2300 after Setup"
[ -e data/test.xdb ] || die "data/test.xdb not created"
sleep 1
tray_item 228                # Exit
for i in $(seq 1 50); do twx_port_listening 2300 || break; sleep 0.2; done
twx_port_listening 2300 && die "phase 1 instance did not exit"
sleep 3

# ================================================================ PHASE 2
log "phase 2: restart with test.xdb"
wine ./twxp.exe test.xdb >/tmp/twxp2.log 2>&1 &
twx_wait_port 2300 30 || die "test.xdb did not open"
sleep 3

tray_open
menushot tray-popup "(popup menu, no title)" \
  "Right-click the Wine tray icon (13,39); no script running; database test open, not connected." \
  "Items with icons: View, Data, Help, Setup. Connect is the default (bold) item. Update Now! is hidden."
menus_close
for spec in "98 quick Quick Load" "117 bot Load Bot" "143 view View" "162 data Data" "181 help Help"; do
  set -- $spec; y="$1"; id="$2"; shift 2; name="$*"
  tray_sub "$y"
  menushot "tray-popup-$id" "(popup menu, no title)" \
    "Tray popup, then hover the mouse over '$name' (y=$y) to open its submenu (no submenu item highlighted)." \
    "Crop = union of the main popup and the submenu."
  menus_close
done

# ---- Setup (view mode) via tray
tray_item 201                # Setup
SW="$(twx_wait_window Setup 20)" || die "Setup via tray"
park_mouse
winshot setup-server Setup "Tray popup > Setup with database test existing (view mode), Server tab." \
  "Game combo shows test; edit fields disabled; Add/Edit/Reset/Delete and outer OK/Cancel enabled."
click_rel "$SW" 75 41
winshot setup-program Setup "From setup-server: click the Program tab." "Defaults of a fresh twxp.cfg."
click_rel "$SW" 125 41
winshot setup-logging Setup "Click the Logging tab." "Defaults of a fresh twxp.cfg."
click_rel "$SW" 178 41
winshot setup-autorun Setup "Click the Auto Run tab." "Registration and Auth Proxy tabs are TabVisible=False and never appear."
click_rel "$SW" 336 394     # outer Cancel
wait_gone Setup 10 || die "Setup did not close"

# ---- About / License
tray_sub 181; xdotool mousemove 200 181; sleep 0.3; twx_click 165 238   # Help > About
AW="$(twx_wait_window About 20)" || die "About"
park_mouse
winshot about About "Tray popup > Help > About." \
  "Borderless form (no caption). Version label reads 'TWX Proxy vversion.dll' because the version lookup through vversion.dll fails in the oracle; the form itself opens fine."
click_rel "$AW" 51 132      # License button
LW="$(twx_wait_window 'License Agreement' 20)" || die "License"
winshot license "License Agreement" "About > License button." \
  "Memo with the GPL text opens scrolled to the END (END OF TERMS AND CONDITIONS visible) under Wine."
click_rel "$LW" 239 329     # OK
wait_gone 'License Agreement' 10
click_rel "$AW" 148 132     # Close
wait_gone About 10

# ---- History
tray_sub 143; xdotool mousemove 200 143; sleep 0.3; twx_click 165 143   # View > History
HW="$(twx_wait_window History 20)" || die "History"
park_mouse
winshot history-messages History "Tray popup > View > History (Messages selected by default)." \
  "No game session, so the memo is empty (black background)."
click_rel "$HW" 114 346
winshot history-fighters History "History: click the Fighters radio button." "Empty memo (no session)."
click_rel "$HW" 210 346
winshot history-computer History "History: click the Computer radio button." "Empty rich edit (no session)."
click_rel "$HW" 18 346      # back to Messages
sleep 0.5
click_rel "$HW" 20 41       # main menu View
# shellcheck disable=SC2046
menushot history-menu-view History "History form: click the main-menu item View (Messages selected)." \
  "Crop = History window plus the dropped-down View menu (Font..., Colour...)." $(wgeom "$HW")
menus_close
click_rel "$HW" 492 346     # Close
wait_gone History 10

# ---- Load Script dialog + script window
tray_item 79                 # Load Script
twx_wait_window 'Load Script' 20 >/dev/null || die "Load Script dialog"
park_mouse
winshot dialog-load-script "Load Script" "Tray popup > Load Script (TOpenDialog, Wine common file dialog)." \
  "Opens in the Scripts dir with filter 'TW script (*.ts, *.cts)' and File name 'script.ts'."
xdotool type --delay 40 gui_window.ts; xdotool key Return
winshot script-window "Test Window" \
  "Load Script: Scripts\\gui_window.ts = window test 300 200 \"Test Window\" ontop / setWindowContents test \"Line one*Line two*\" / pause." \
  "TScriptWindow 300x200 (outer size incl. frame), centred, white background, text in the top-left."

tray_open
menushot tray-popup-running "(popup menu, no title)" \
  "Tray popup while gui_window.ts is running (paused)." "Stop Script and Stop All Scripts items appear (both with submenus)."
menus_close
tray_sub 98
menushot tray-popup-stop "(popup menu, no title)" \
  "Tray popup while a script runs, hover Stop Script (y=98) opens its submenu (lists running scripts)." "Extra id."
menus_close
tray_sub 117
menushot tray-popup-stopall "(popup menu, no title)" \
  "Tray popup while a script runs, hover Stop All Scripts (y=117) opens its submenu." \
  "Submenu: All (Including System) / Non-System Scripts."
menus_close

# ---- Exit (does the original ask anything?)
tray_item 266                # Exit (running layout)
sleep 3
EXIT_NOTE="tray > Exit with a script running: no confirmation dialog, the program just exits."
for w in $(xdotool search --onlyvisible --name '.' 2>/dev/null); do
  n="$(xdotool getwindowname "$w")"
  case "$n" in ''|'TWX Proxy'|'Test Window') ;; *)
    EXIT_NOTE="tray > Exit showed a window '$n'"
    winshot dialog-exit "$n" "Tray popup > Exit while a script runs." "Window shown on exit." ;;
  esac
done
log "$EXIT_NOTE"

# ---------------------------------------------------------------- manifest
python3 - "$JSONL" "$OUT/manifest.json" "$WINE_VERSION" "$EXIT_NOTE" <<'PY'
import json, sys, datetime
items = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
m = {"xvfb": "1280x1024x24", "dpi": "Wine default (96 dpi LogPixels); Xvfb reports 100x100 dpi",
     "wine_version": sys.argv[3], "twx_build": "2.7.00a",
     "date": datetime.date.today().isoformat(),
     "wine_config": "HKCU\\Software\\Wine\\X11 Driver Managed=N (no window manager; Wine draws caption bars and frames itself, default Wine theme, no visual styles)",
     "tray": "Wine's tray stub is an unmanaged window at the top-left of the screen (0,0 166x52); the icon sits at (13,39). Popup menus open at the click point.",
     "fonts": "No Microsoft fonts installed. The forms use 'MS Sans Serif' 8pt (Font.Height=-11 at PixelsPerInch 96), rendered with Wine's own bitmap re-creation sserife.fon; Wine's tahoma.ttf/marlett.ttf provide dialog and caption glyphs. The script window's default font 'Lucida Console' (bold, 9) is not installed, so Wine substitutes a proportional sans. System fonts available: fonts-liberation, fonts-dejavu-core.",
     "theme": "Wine default (classic, no visual styles): blue (#3399FF-ish) active caption, grey inactive caption, light grey (#F0F0F0) control faces.",
     "exit": sys.argv[4],
     "not_produced": [],
     "items": items}
json.dump(m, open(sys.argv[2], "w"), indent=2)
PY
rm -f "$JSONL"
log "done: $(ls "$OUT"/*.png | wc -l) images"
