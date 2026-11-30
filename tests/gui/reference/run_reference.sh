#!/bin/bash
# run_reference.sh : regenerate the reference screenshot set of the ORIGINAL
# TWX Proxy 2.7.00a GUI (Wine/Xvfb in the existing twx/twx-original image).
#
#   tests/gui/reference/run_reference.sh
#
# Outputs: out/gui/reference/{<id>.png,full/<id>.png,manifest.json}, copied to
# test-results/phase4/reference/. Uses a throw-away container named
# twxg-ref-<pid>; the image is not rebuilt or modified.
set -eu
. "$(dirname "$0")/../../lib/slots.sh"
slots_hold 1 "gui reference" "$@"      # host-wide limit on heavy containers (tests/lib/slots.py)
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
IMAGE="${IMAGE:-twx/twx-original}"
NAME="twxg-ref-$$"
# made here, as the calling user: a directory the container's root makes first stays root's and
# breaks the next test that writes there (test-t4-gui)
mkdir -p "$REPO/out/gui/reference/full" "$REPO/test-results/phase4/reference/full"
trap 'docker rm -f "$NAME" >/dev/null 2>&1 || true' EXIT

docker run --rm --name "$NAME" \
  -v "$REPO:/repo" \
  -e OUT=/repo/out/gui/reference \
  --entrypoint bash "$IMAGE" -c '
    rc=0
    bash /repo/tests/gui/reference/take_reference.sh || rc=$?
    if [ "$rc" = 0 ]; then
      dst=/repo/test-results/phase4/reference
      mkdir -p "$dst/full"
      rm -f "$dst"/*.png "$dst"/full/*.png
      cp /repo/out/gui/reference/*.png /repo/out/gui/reference/manifest.json "$dst/"
      cp /repo/out/gui/reference/full/*.png "$dst/full/"
    fi
    chown -R '"$(id -u):$(id -g)"' /repo/out/gui /repo/test-results/phase4 2>/dev/null
    exit "$rc"'
