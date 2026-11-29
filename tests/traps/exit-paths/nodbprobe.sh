#!/bin/bash
# nodbprobe.sh : the original with no database (Setup form shown, no listener), left through tray Exit.
# Run: docker run --rm --network none -v $PWD/tests/traps/exit-paths:/probe:ro -v OUTDIR:/work/out \
#   --entrypoint bash twx/twx-original /probe/nodbprobe.sh
set -u
export DISPLAY=:99 WINEPREFIX=/wine WINEDEBUG=+seh
. /usr/local/bin/twx-lib.sh
dir=/wine/drive_c/TWX27; O=/work/out
Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
for i in $(seq 1 100); do xdpyinfo -display :99 >/dev/null 2>&1 && break; sleep 0.1; done
cd $dir; mkdir -p data logs; rm -rf data/* logs/* twxp.cfg *.dat
wine ./twxp.exe >$O/twxp-wine.log 2>&1 & p=$!
twx_wait_window Setup 60 >/dev/null || { echo "no Setup form"; exit 1; }
sleep 2; ls -la $dir/*.dat 2>/dev/null || echo "no .dat before exit"
xdotool key Escape; sleep 0.5
twx-tray exit
for i in $(seq 1 100); do kill -0 $p 2>/dev/null || break; sleep 0.2; done
kill -0 $p 2>/dev/null && echo "still running"
ls -la --time-style=full-iso $dir/TWX2401.dat 2>/dev/null || echo "no TWX2401.dat after exit"
grep -c '"Saving Module' $O/twxp-wine.log; grep -c EXCEPTION_ACCESS $O/twxp-wine.log
[ -e $dir/TWX2401.dat ] && cp $dir/TWX2401.dat $O/ && sha256sum $dir/TWX2401.dat
wineserver -k
