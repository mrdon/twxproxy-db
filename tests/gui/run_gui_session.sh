#!/bin/bash
# run_gui_session.sh WS [EXIT] [SHOTS] : host side of tests/gui/gui_session.sh
#   WS    gtk2 | qt6           (binary out/bin/linux-x86_64/twxp-WS, built by build-gui.mk)
#         win32                (out/bin/win64/twxp.exe under Wine, image twx/wine-base)
#   EXIT  tray | menu          (default tray)
#   SHOTS 1 | 0                (default 1)
# Output: test-results/phase4/<WS>/ (screenshots) and test-results/phase4/runs/<WS>-<EXIT>/ (the
# session: logs, terminal transcripts, settings file). Uses image twxg/gui-test
# (tests/gui/docker/Dockerfile, built if missing) and a container named twxg-gui-<pid>.
set -eu
. "$(dirname "$0")/../lib/slots.sh"
slots_hold 1 "gui session" "$@"      # host-wide limit on heavy containers (tests/lib/slots.py)
cd "$(dirname "$0")/../.."
WS=${1:?gtk2|qt6}; EXIT=${2:-tray}; SHOTS=${3:-1}
IMAGE=twxg/gui-test; BIN=out/bin/linux-x86_64/twxp-$WS
if [ "$WS" = win32 ]; then IMAGE=twx/wine-base; BIN=out/bin/win64/twxp.exe
else docker image inspect twxg/gui-test >/dev/null 2>&1 || docker build -t twxg/gui-test tests/gui/docker; fi
RUN=test-results/phase4/runs/$WS-$EXIT
rm -rf "$RUN"; mkdir -p "$RUN"
docker run --rm --name "twxg-gui-$$" -e WS="$WS" -e EXIT="$EXIT" -e SHOTS="$SHOTS" \
  -e BIN="$BIN" -e OUT="$RUN" \
  -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  -v "$PWD":/work "$IMAGE" bash /work/tests/gui/gui_session.sh || echo "session script exit status $?"
if [ "$SHOTS" = 1 ]; then
  mkdir -p "test-results/phase4/$WS/full"
  cp "$RUN"/*.png "test-results/phase4/$WS/" 2>/dev/null || true
  cp "$RUN"/full/*.png "test-results/phase4/$WS/full/" 2>/dev/null || true
fi
echo "session output: $RUN"
