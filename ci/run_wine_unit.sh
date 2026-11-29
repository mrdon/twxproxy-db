#!/bin/sh
# The win64 FPCUnit tests (twxtests.exe) under Wine, from the host: `make -f build.mk test-win64-wine`.
# Needs docker and the images twx/toolchain (cross-compiles) and twx/wine-base (runs). Exit status is
# the test program's, so a failing test fails this. The log is out/wine-unit/twxtests.log.
#
# Wine runs as the calling user on a private copy of the image's prefix, so nothing under the repo
# is created as root. The repo is mounted read-write because the tests write out/t4, out/t2 and
# out/traps like they do on every other OS.
set -eu
cd "$(dirname "$0")/.."
# host-wide slot limit (tests/lib/slots.py): one slot while compiling, one while Wine runs the tests
WS="python3 tests/lib/with_slots.py 1 --label"
mkdir -p out/wine-unit
$WS win64-unit-build -- docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp/home -v "$PWD":/work -w /work twx/toolchain \
  make -f build.mk out/bin/win64/twxtests.exe TEST_T=win64
rc=0
$WS win64-unit-wine -- docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp/h -e WINEPREFIX=/tmp/h/prefix -v "$PWD":/work -w /work \
  twx/wine-base sh -c 'mkdir -p /tmp/h && cp -a /wine /tmp/h/prefix && xvfb-run-wine wine out/bin/win64/twxtests.exe' \
  > out/wine-unit/twxtests.log 2>&1 || rc=$?
grep -E '^(Number of|  SKIPPED|SKIPPED)' out/wine-unit/twxtests.log | sort | uniq -c || true
if [ "$rc" -ne 0 ]; then
  echo "twxtests.exe under Wine failed (exit $rc); see out/wine-unit/twxtests.log" >&2
  grep -nE 'Failed:|Error:' out/wine-unit/twxtests.log | head -40 >&2 || true
fi
exit "$rc"
