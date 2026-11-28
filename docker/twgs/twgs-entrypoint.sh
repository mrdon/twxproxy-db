#!/bin/bash
# Run TWGS (twgs.exe, a GUI app) headless under Xvfb and stay in the foreground.
# The game port (23) and admin port (2003) come from the imported registry.
set -euo pipefail

READY=/tmp/twgs.ready
rm -f "$READY"

/opt/twgs/twgs-start.sh

# Stay in the foreground; exit (so Docker restarts/flags us) if twgs.exe dies
# outside of a reset (reset-twgs.sh holds /tmp/twgs.resetting while it works).
trap '/opt/twgs/twgs-stop.sh; exit 0' TERM INT
while true; do
  sleep 2 &
  wait $!
  if [ ! -e /tmp/twgs.resetting ] && ! pgrep -f 'twgs\.exe' >/dev/null; then
    echo "twgs.exe exited unexpectedly" >&2
    exit 1
  fi
done
