#!/bin/bash
# Layout check on the Mac: every candidate face forced, one JSON line per caption, then the
# analysis of tests/gui/check_clipping.py (--no-run) against the original geometry.
#   clipping.sh <twxp-layoutcheck binary> <out dir>
set +e
BIN=$(cd "$(dirname "$1")" && pwd)/$(basename "$1"); mkdir -p "$2/raw"; OUT=$(cd "$2" && pwd)
P=$RUNNER_TEMP/prog-clip; rm -rf "$P"; mkdir -p "$P/data" "$P/scripts"; cp "$BIN" "$P/twxp"
SCEN=("chain" "none" "Helvetica" "Arial" "Geneva" "Lucida Grande" "Verdana" "Tahoma" "Helvetica Neue" "Arial Narrow" "Trebuchet MS" "Menlo")
NAMES=()
for s in "${SCEN[@]}"; do
  if [ "$s" = chain ]; then ( cd "$P" && TWXP_LAYOUT_OUT="$OUT/raw/chain.jsonl" ./twxp > "$OUT/raw/chain.log" 2>&1 )
  else ( cd "$P" && TWXP_LAYOUT_FONT="$s" TWXP_LAYOUT_OUT="$OUT/raw/$s.jsonl" ./twxp > "$OUT/raw/$s.log" 2>&1 ); fi
  echo "$s rc=$? $(wc -l < "$OUT/raw/$s.jsonl" 2>/dev/null) lines"
  NAMES+=("$s")
done
IFS=,; python3 tests/gui/check_clipping.py --no-run --out "$OUT" --scenarios "${NAMES[*]}"
exit 0
