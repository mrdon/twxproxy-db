#!/bin/bash
# Installs the official FPC for this architecture exactly as ci.yml's macOS job does (sha256 pinned):
# arm64 -> 3.2.4 RC2 universal installer, x86_64 -> 3.2.2 (the intelarm64 dmg's component package).
set -euxo pipefail
ARCH=$1
if [ "$ARCH" = arm64 ]; then
  URL='https://downloads.freepascal.org/fpc/beta/3.2.4-rc2/aarch64-macosx/fpc-3.2.4rc2.intelarm64-macosx.dmg'
  SHA=c92aa5d615e57198b767b6154ef0d85573b6e8b1b5a116266c3262177c39ff2a
  WANT='3\.2\.4(-?rc2)?'
else
  URL='https://downloads.sourceforge.net/project/freepascal/Mac%20OS%20X/3.2.2/fpc-3.2.2.intelarm64-macosx.dmg'
  SHA=05d4510c8c887e3c68de20272abf62171aa5b2ef1eba6bce25e4c0bc41ba8b7d
  WANT='3\.2\.2'
fi
sw_vers; uname -m; xcrun --show-sdk-path
for i in 1 2 3 4 5; do
  curl -fL --connect-timeout 20 --max-time 240 -o "$RUNNER_TEMP/fpc.dmg" "$URL" && break
  echo "download attempt $i failed"; sleep 5
done
echo "$SHA  $RUNNER_TEMP/fpc.dmg" | shasum -a 256 -c -
hdiutil attach "$RUNNER_TEMP/fpc.dmg" -nobrowse -readonly -noverify -noautoopen -mountpoint /Volumes/fpcdmg
mpkg=$(ls -d /Volumes/fpcdmg/*.mpkg /Volumes/fpcdmg/*.pkg 2>/dev/null | head -1 || true)
sudo installer -pkg "$mpkg" -target / || sudo installer -verbose -pkg "$mpkg"/Contents/Packages/*.pkg -target /
hdiutil detach /Volumes/fpcdmg
command -v fpc; echo "fpc -iV: $(fpc -iV)  fpc -iW: $(fpc -iW)"
fpc -iV | grep -qxE "$WANT" || { echo "FPC version does not match $WANT"; exit 1; }
fpc -iTO -iTP
