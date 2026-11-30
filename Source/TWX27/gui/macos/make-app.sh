#!/bin/sh
# Builds "TWX Proxy DB.app" around the macOS GUI binary (build-gui.mk macos-app). Runs on a Mac.
#   make-app.sh <twxp binary> <output .app> <Source/TWX27 dir>
# Name and version come from core/TWXBrand.pas and core/Core.pas, the icon from the original's
# TWXProxy_Icon.ico (sips, iconset, iconutil). The bundle is ad-hoc signed (codesign -s -) so
# that it starts on Apple Silicon; Developer ID signing and notarisation need the owner's account.
# LSUIElement: like the original this is a tray-resident program (status item) with no main
# window and no Dock icon.
set -eu
BIN=$1; APP=$2; SRC=$3
NAME=$(sed -n "s/^ *ProductName *= *'\(.*\)';.*/\1/p" "$SRC/core/TWXBrand.pas" | head -1)
VER=$(sed -n "s/^ *ProgramVersion *= *'\(.*\)';.*/\1/p" "$SRC/core/Core.pas" | head -1)
REL=$(sed -n "s/^ *ReleaseNumber *= *\([0-9]*\);.*/\1/p" "$SRC/core/Core.pas" | head -1)
LETTER=$(printf "\\$(printf '%03o' $((REL + 96)))")
[ -n "$NAME" ] && [ -n "$VER" ] && [ -n "$REL" ] || { echo "make-app: cannot read name/version" >&2; exit 1; }
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/twxp"
# the icons' file, read from the bundle when the program directory has none (gui/ProgramFiles.pas)
cp "$SRC/TWXP.dll" "$APP/Contents/Resources/twxp.dll"
ICON=""
TMP=$(mktemp -d)
if sips -s format png "$SRC/TWXProxy_Icon.ico" --out "$TMP/base.png" >/dev/null 2>&1; then
  mkdir "$TMP/twxp.iconset"
  for s in 16 32 64 128 256 512; do
    sips -z $s $s "$TMP/base.png" --out "$TMP/twxp.iconset/icon_${s}x${s}.png" >/dev/null
  done
  # iconutil wants the @2x names for the doubled sizes
  cp "$TMP/twxp.iconset/icon_32x32.png"   "$TMP/twxp.iconset/icon_16x16@2x.png"
  cp "$TMP/twxp.iconset/icon_64x64.png"   "$TMP/twxp.iconset/icon_32x32@2x.png"
  cp "$TMP/twxp.iconset/icon_256x256.png" "$TMP/twxp.iconset/icon_128x128@2x.png"
  cp "$TMP/twxp.iconset/icon_512x512.png" "$TMP/twxp.iconset/icon_256x256@2x.png"
  rm "$TMP/twxp.iconset/icon_64x64.png"
  if iconutil -c icns "$TMP/twxp.iconset" -o "$APP/Contents/Resources/twxp.icns"; then ICON=twxp; fi
fi
[ -n "$ICON" ] || echo "make-app: WARNING no icon (sips/iconutil could not convert the .ico)" >&2
rm -rf "$TMP"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>io.github.mrdon.twxproxy-db</string>
  <key>CFBundleExecutable</key><string>twxp</string>
  <key>CFBundleIconFile</key><string>$ICON</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VER</string>
  <key>CFBundleVersion</key><string>$VER$LETTER</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --verbose=2 "$APP"
echo "make-app: $APP ($NAME $VER$LETTER)"
