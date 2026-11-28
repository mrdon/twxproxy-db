#!/bin/bash
# The determinism study matrix used for the report (serial: the lab has one proxy). ~45 min.
# Output: out/replay-dryrun/runs/<tag>/run-NN ; summarize with compare_runs.py.
cd "$(dirname "$0")/../.."
S="python3 tests/replay/study.py"
FT=(--env ORACLE_IMAGE=twxreplay/twx-original-faketime --env "REPLAY_FAKETIME=2026-03-14 15:09:26")
inj() { echo "--inject tests/replay/inject/t6-$1.json"; }
set -x
$S --rec sess-new --n 20 --tag A0-real-new                                   # option none: real clock
$S --rec sess-new --n 20 --tag A1-pinned-new "${FT[@]}"                       # option A: pinned clock
$S --rec sess-return --n 10 --tag A1-pinned-return "${FT[@]}"
$S --rec sess-ports --n 20 --tag A1-pinned-ports $(inj ports) "${FT[@]}"
$S --rec sess-quicklogs --n 10 --tag A1-pinned-quicklogs $(inj quicklogs) "${FT[@]}"
$S --rec sess-ansi --n 10 --tag A1-pinned-ansi $(inj ansi) "${FT[@]}"
$S --rec sess-clv --n 10 --tag A1-pinned-clv $(inj clv) "${FT[@]}"
# chunk policy: recorded boundaries, no delay / 5 ms apart
$S --rec sess-new --n 20 --tag P1-recorded0-new --policy recorded --gap-ms 0 "${FT[@]}"
$S --rec sess-ports --n 20 --tag P1-recorded0-ports $(inj ports) --policy recorded --gap-ms 0 "${FT[@]}"
$S --rec sess-clv --n 10 --tag P1-recorded0-clv $(inj clv) --policy recorded --gap-ms 0 "${FT[@]}"
$S --rec sess-ports --n 10 --tag P2-recorded5-ports $(inj ports) --policy recorded --gap-ms 5 "${FT[@]}"
echo MATRIX DONE
