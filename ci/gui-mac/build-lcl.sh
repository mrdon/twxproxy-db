#!/bin/bash
# Builds LazUtils + the LCL with the cocoa widgetset from the official Lazarus 4.8 source tarball
# (SourceForge lazarus project, sha256 pinned by the caller). No lazbuild, no IDE.
#   build-lcl.sh <lazarus-4.8-0.tar.gz> <target dir>   -> <target dir>/lazarus
set -euo pipefail
TGZ=$1; DEST=$2
mkdir -p "$DEST"
tar xzf "$TGZ" -C "$DEST"
cd "$DEST/lazarus"
CPU=$(fpc -iTP)
export FPC=fpc
MJ=-j$(sysctl -n hw.ncpu)
t0=$(date +%s)
make $MJ -C packager/registration
make $MJ -C components/lazutils
make $MJ -C components/freetype
make $MJ -C lcl LCL_PLATFORM=cocoa
echo "LCL build seconds: $(( $(date +%s) - t0 ))"
ls lcl/units/$CPU-darwin/cocoa | head -5
ls lcl/units/$CPU-darwin/forms.ppu lcl/units/$CPU-darwin/cocoa/cocoawsforms.ppu components/lazutils/lib/$CPU-darwin/lazutils.ppu 2>&1 || true
