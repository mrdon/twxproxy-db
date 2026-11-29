#!/bin/bash
# Runs INSIDE a twx/twx-original container (started by tests/t4/original_reads_port.sh). Not part of make test / CI.
#
# For each scenario: put a settings file (or none) into a fresh original 2.7.00a install as TWX2401.dat, start
# TWXP.exe with NO database (so it opens Setup by itself), read the Setup form (Program and Logging tabs), cancel
# Setup, delete the file (only a save by the original can bring it back) and exit through the tray menu, which
# makes the original save its settings. Mounts: /o results (rw), /in port-written files (ro), /golden t4 fixtures (ro).
# Env: HOST_UID HOST_GID
set -u
. /usr/local/bin/twx-lib.sh
export DISPLAY=:99 WINEPREFIX=/wine WINEDEBUG=-all
bdir="$(twx_build_dir 2.7.00a)"
log() { echo "[t4-roundtrip] $*" | tee -a /o/log.txt; }
rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
Xvfb "$DISPLAY" -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
for i in $(seq 1 100); do xdpyinfo -display "$DISPLAY" >/dev/null 2>&1 && break; sleep 0.1; done
echo "T4 original reads port: $(date -u +%FT%TZ) twxp.exe md5 $(md5sum "$bdir/twxp.exe" | cut -d' ' -f1)" > /o/log.txt

dialogs() {   # prints the titles of any MessageDlg-style windows (Information/Confirm/Error/Warning) that are up
  local w n out=""
  for w in $(xdotool search --onlyvisible --name '^(Information|Confirm|Error|Warning)$' 2>/dev/null); do
    out="$out $(xdotool getwindowname "$w")"
  done
  echo "$out"
}

checks() {    # print the visible check boxes (1 = ticked) of the Program and Logging tabs
  twx_click 527 41; sleep 0.6   # Program tab
  echo "program: reconnect=$(twx_cb 490 141) broadcast=$(twx_cb 490 165) cache=$(twx_cb 490 188) localecho=$(twx_cb 490 212)" \
       "streaming=$(twx_cb 490 236) lerkers=$(twx_cb 490 260) external=$(twx_cb 490 304)"
  twx-screenshot "$1-program.png" >/dev/null
  twx_click 577 41; sleep 0.6   # Logging tab
  echo "logging: logdata=$(twx_cb 482 77) ansi=$(twx_cb 514 101) binary=$(twx_cb 514 125) notify=$(twx_cb 482 205)"
  twx-screenshot "$1-logging.png" >/dev/null
  twx_click 480 41; sleep 0.6   # back to Server
}

scenario() {  # scenario LABEL INPUTFILE|-
  local label="$1" input="$2" d="$bdir" out="/o/$1" dlg
  mkdir -p "$out"
  wineserver -k 2>/dev/null; sleep 1
  cd "$d" || exit 1
  rm -rf data/* logs/* *.dat twxp.cfg
  [ "$input" != - ] && cp "$input" "$d/TWX2401.dat"
  log "== $label: input $( [ "$input" = - ] && echo '(none: defaults)' || echo "$input $(sha256sum "$input" | cut -c1-16)" )"
  (wine ./twxp.exe >"$out/twxp-wine.log" 2>&1 &)
  twx_wait_window Setup 60 >/dev/null || { twx-screenshot "$out/no-setup.png"; log "$label: FAIL Setup form did not appear"; return 1; }
  sleep 2
  dlg="$(dialogs)"
  log "$label: (a) after start: error dialogs:${dlg:- none}"
  [ -n "$dlg" ] && twx-screenshot "$out/start-dialog.png" >/dev/null
  twx-screenshot "$out/setup-server.png" >/dev/null
  checks "$out/setup" | tee "$out/checks.txt" | while read -r l; do log "$label: (c) $l"; done
  # md5 of the 24x16 crop around the terminal menu key box and the bubble size box: differs between '$'/25 and '#'/40
  for box in "menukey 628 82" "bubble 628 105"; do
    set -- $box
    twx_click 527 41; sleep 0.6
    log "$label: (c) crop $1 md5 $(import -window root -crop 26x20+$2+$3 -depth 8 txt:- | md5sum | cut -c1-12)"
  done
  twx_click 480 41; sleep 0.4
  twx_click 683 351; sleep 1.2          # inner Cancel
  twx_click 788 394; sleep 1.5          # outer Cancel
  twx-screenshot "$out/after-cancel.png" >/dev/null
  rm -f "$d/TWX2401.dat"                # whatever exists afterwards was written by the original
  twx-tray exit
  for i in $(seq 1 40); do pgrep -f 'C:.*twxp.exe|[t]wxp.exe' >/dev/null || break; sleep 0.5; done
  dlg="$(dialogs)"
  log "$label: (a) after exit: error dialogs:${dlg:- none}; twxp.exe $(pgrep -f '[t]wxp.exe' >/dev/null && echo STILL RUNNING || echo exited)"
  if [ -f "$d/TWX2401.dat" ]; then
    cp "$d/TWX2401.dat" "$out/readback-TWX2401.dat"
    log "$label: original saved TWX2401.dat: $(stat -c %s "$d/TWX2401.dat") bytes sha256 $(sha256sum "$d/TWX2401.dat" | cut -c1-16)"
    if [ "$label" = port-distinctive ]; then
      if cmp -s "$input" "$d/TWX2401.dat"; then log "$label: (b) IDENTICAL to the input file"; else log "$label: (b) DIFFERENT from the input file"; fi
    fi
  else
    log "$label: (b) the original wrote NO TWX2401.dat on exit"
    twx-screenshot "$out/no-save.png" >/dev/null
  fi
  wineserver -k 2>/dev/null
}

scenario port-distinctive /in/port-distinctive-TWX2401.dat
scenario file-2621-renamed /golden/wine/2.6.21a-dbopen-setup-ok/TWX27.dat
scenario defaults-control -
chown -R "${HOST_UID:-0}:${HOST_GID:-0}" /o 2>/dev/null
exit 0
