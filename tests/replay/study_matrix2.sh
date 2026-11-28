#!/bin/bash
# Second part: chunk-sensitivity stress (split policies) and proxy-state-leak experiment. ~12 min.
cd "$(dirname "$0")/../.."
S="python3 tests/replay/study.py"
FT=(--env ORACLE_IMAGE=twxreplay/twx-original-faketime --env "REPLAY_FAKETIME=2026-03-14 15:09:26")
inj() { echo "--inject tests/replay/inject/t6-$1.json"; }
set -x
$S --rec sess-new --n 10 --tag P3-split64-new --policy split:64 --gap-ms 0 "${FT[@]}"
$S --rec sess-ports --n 10 --tag P3-split64-ports $(inj ports) --policy split:64 --gap-ms 0 "${FT[@]}"
$S --rec sess-new --n 5 --tag P4-split1-new --policy split:1 --gap-ms 0 "${FT[@]}"
$S --rec sess-ports --n 5 --tag P4-split1-ports $(inj ports) --policy split:1 --gap-ms 0 "${FT[@]}"
python3 tests/replay/leak_experiment.py
echo MATRIX2 DONE
