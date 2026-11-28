#!/bin/bash
# Runs INSIDE a twx/twx-original container (mounted read-only by make_t1_goldens.py).
# Compiles every script in /list/<pack>.txt with the ORIGINAL TWXC.exe under Wine.
#
# env:  PACK BUILD (2.7.00a|2.6.21a)  OVERLAYS ("src=dst;src=dst", relative to the pack)
#       HOST_UID HOST_GID
# mounts: /pack (ro) pack tree, /list (ro) lists, /out result tree, /raw raw stdout dir
#
# Layout (mirrors a real install, where TWXC/TWXP run with cwd = program dir):
#   /s                program dir (cwd for every compile)
#   /s/scripts/       = copy of the pack (the Scripts dir)
#   /s/scripts/<dst>  = overlays (e.g. SupG/SupGInclude copied up to scripts\SupGInclude)
# Each script is compiled as  twxc.exe scripts\<rel>.ts  (same call shape as the proxy).
set -u
. /usr/local/bin/twx-lib.sh
export DISPLAY=:99 WINEPREFIX=/wine WINEDEBUG=-all
bdir="$(twx_build_dir "$BUILD")" || exit 2

rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
Xvfb "$DISPLAY" -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
for i in $(seq 1 100); do xdpyinfo -display "$DISPLAY" >/dev/null 2>&1 && break; sleep 0.1; done

stage=/s
mkdir -p "$stage/scripts"
cp -a /pack/. "$stage/scripts/"
chmod -R u+w "$stage"
IFS=';' read -r -a ovs <<<"${OVERLAYS:-}"
for ov in "${ovs[@]}"; do
  [ -n "$ov" ] || continue
  src="${ov%%=*}"; dst="${ov#*=}"
  [ -e "$stage/scripts/$src" ] && cp -a "$stage/scripts/$src" "$stage/scripts/$dst"
done

# warm up wine so the first real compile is not special
(cd "$stage" && wine "$bdir/twxc.exe" >/dev/null 2>&1)

cd "$stage" || exit 1
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  w="${rel//\//\\}"
  # TWXC.dpr StripFileExtension keeps everything before the FIRST '.' of the path, so
  # "ls_X.010.ts" writes "ls_X.cts" (and may overwrite a sibling's): copy it out right away.
  sp="scripts/$rel"; cts="$stage/${sp%%.*}.cts"
  rm -f "$cts"                       # never mistake a shipped .cts for fresh output
  mkdir -p "/raw/$(dirname "$rel")"
  timeout 120 wine "$bdir/twxc.exe" "scripts\\$w" >"/raw/$rel.out" 2>/dev/null
  echo $? >"/raw/$rel.rc"
  if [ -f "$cts" ]; then
    mkdir -p "/out/$(dirname "$rel")"
    cp -f "$cts" "/out/${rel%.[tT][sS]}.cts"
  fi
done <"/list/$PACK.txt"
chown -R "${HOST_UID:-0}:${HOST_GID:-0}" /out /raw 2>/dev/null
exit 0
