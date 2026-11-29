#!/bin/bash
# Build the script tree both proxies get for the live comparison, host side, from corpus/ (read only):
#   twxp27-2.7.00a (minus _root)  <- what the oracle ships with
#   + pro211-dist/Pack1 + Pack2 + Include/   (files that already exist are NOT overwritten)
#   + mombot47/*  + zedbot220/*   (minus _root), laid out as their installers do (mombot/ subdir; zedbot flat)
# Output: out/live/stage-scripts (or the directory given as $1, e.g. a per-run dir of a parallel run)
set -eu
cd "$(dirname "$0")/../.."
dst="${1:-out/live/stage-scripts}"
mkdir -p "$(dirname "$dst")"
find "$dst" -mindepth 1 -delete 2>/dev/null || true
mkdir -p "$dst"
add() { for f in "$1"/*; do [ "$(basename "$f")" = _root ] || cp -a --update=none "$f" "$dst/"; done; }
add corpus/scripts/twxp27-2.7.00a
add corpus/scripts/pro211-dist/Pack1
mkdir -p "$dst/Include"; cp -a --update=none corpus/scripts/pro211-dist/Include/. "$dst/Include/"   # pack includes, never overwriting
add corpus/scripts/pro211-dist/Pack2
add corpus/scripts/mombot47
add corpus/scripts/zedbot220
echo "staged $(find "$dst" -type f | wc -l) files in $dst"
