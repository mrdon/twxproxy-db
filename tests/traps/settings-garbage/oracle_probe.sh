#!/bin/bash
# oracle_probe.sh: what the ORIGINAL does at start-up with a TWX2401.dat whose TModGUI section holds a
# `StartupScripts.Strings` property (TWX2401-garbage.dat: written by the original itself at the end of a
# session, test-results/phase3/verifier-1/manual/filesA/oracle/TWX2401.dat).
# Runs inside twx/twx-original (never rebuilt), no network. Host side:
#   docker run --rm --name twxp3fix-garbage --network none --entrypoint bash \
#     -v $PWD/tests/traps/settings-garbage:/probe:ro -v OUT:/work/out twx/twx-original /probe/oracle_probe.sh
# Case "winedbg": Wine's default (AeDebug starts winedbg: the "serious problem" crash dialog).
# Case "nodebugger": AeDebug's Debugger set to a program that does not exist, so the system's unhandled-exception filter declines and
#   the Delphi RTL's own top-level handler runs (what a Windows without a JIT debugger/WER dialog gets).
# For each: is port 2300 listening, window titles and texts, a screenshot, the exit code, and whether
# TWX2401.dat changed.
set -u
. /usr/local/bin/twx-lib.sh
export DISPLAY=:99 WINEPREFIX=/wine WINEDEBUG=-all
O=/work/out
rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
for i in $(seq 50); do xdpyinfo -display :99 >/dev/null 2>&1 && break; sleep 0.1; done
grep -q twxu.twfm.net /etc/hosts || echo "127.0.0.1 twxu.twfm.net" >> /etc/hosts
dir="$(twx_build_dir 2.7.00a)"; cd "$dir"
run_case() {
  local name="$1"
  echo "=== case $name"
  wineserver -k 2>/dev/null; sleep 1
  rm -rf data/* logs/* twxp.cfg *.dat
  cp /probe/TWX2401-garbage.dat TWX2401.dat
  md5sum TWX2401.dat | sed 's/^/  before: /'
  wine ./twxp.exe >$O/$name-wine.log 2>&1 &
  local wpid=$!
  if twx_wait_port 2300 20; then echo "  listening on 2300"; else echo "  NOT listening after 20 s"; fi
  echo "  windows:"
  xdotool search --onlyvisible --name '.' 2>/dev/null | while read w; do echo "    '$(xdotool getwindowname $w)'"; done | sort | uniq -c
  twx-screenshot $O/$name-screen.png >/dev/null 2>&1 || true
  # press Enter on whatever dialog is up (OK / Close), then wait for the process
  for w in $(xdotool search --onlyvisible --name '.' 2>/dev/null); do xdotool windowactivate --sync $w key Return 2>/dev/null; done
  sleep 1
  w=$(xdotool search --onlyvisible --name '^Application Error$' 2>/dev/null | head -1)
  if [ -n "$w" ]; then  # the Delphi message box: click its OK button (centred, 81 px below the top)
    eval "$(xdotool getwindowgeometry --shell $w)"; xdotool mousemove $((X + WIDTH / 2)) $((Y + 81)) click 1
  fi
  for i in $(seq 1 40); do kill -0 $wpid 2>/dev/null || break; sleep 0.5; done
  if kill -0 $wpid 2>/dev/null; then echo "  still running after the dialog was answered"; else wait $wpid; echo "  wine exit code: $?"; fi
  md5sum TWX2401.dat | sed 's/^/  after:  /'
  ls -la data | sed 's/^/  data: /'
  echo "  wine log:"; sed 's/^/    /' $O/$name-wine.log | head -20
  wineserver -k 2>/dev/null; sleep 1
}
[ "${CASES:-winedbg nodebugger}" = nodebugger ] || run_case winedbg
# a Debugger that cannot be started: Wine's UnhandledExceptionFilter then returns EXCEPTION_EXECUTE_HANDLER
wine reg add 'HKLM\Software\Microsoft\Windows NT\CurrentVersion\AeDebug' /v Debugger /t REG_SZ /d 'c:\nodebugger.exe %ld %ld' /f >/dev/null 2>&1
wine reg query 'HKLM\Software\Microsoft\Windows NT\CurrentVersion\AeDebug' 2>&1 | sed 's/^/  AeDebug: /'
run_case nodebugger
