#!/bin/sh
# Build the preview release packages from the binaries in out/bin (run `make build` and the GUI
# build first; `make package` does both). Host side: needs docker (for the Qt binding library
# of the toolchain image), dpkg-deb, tar and zip. Output: out/release/.
#
#   twxproxy-db_<debver>_amd64.deb        Qt6 GUI + twxpd + twxc, Debian/Ubuntu
#   twxproxy-db-<ver>-linux-x86_64.run    the same GUI as one self-unpacking file
#   twxproxy-db-<ver>-linux-x86_64.tar.gz twxpd and twxc only (static, no dependencies)
#   twxproxy-db-<ver>-win64.zip           twxp.exe, twxpd.exe, twxc.exe, TWXP.dll, scripts
#
# Linux GUI data lives in the per-user data directory (twxp --user-data: $XDG_DATA_HOME/twxproxy);
# stock scripts are copied there when missing and never overwritten.
set -eu
cd "$(dirname "$0")/.."
VER="${VER:-$(git describe --always --dirty | sed 's/^v//')}"
DEBVER="${DEBVER:-$(printf %s "$VER" | sed 's/-db\./+db/; s/-/~/g')}"
LIN=out/bin/linux-x86_64; WIN=out/bin/win64
REL=out/release; W=out/release/.work
SCRIPTS=corpus/scripts/twxp27-2.7.00a      # the stock scripts of the original 2.7.00a
for f in $LIN/twxp-qt6 $LIN/twxpd $LIN/twxc $WIN/twxp.exe $WIN/twxpd.exe $WIN/twxc.exe; do
  [ -x "$f" ] || { echo "package: $f is missing (build first)" >&2; exit 1; }
done
rm -rf "$REL"; mkdir -p "$REL" "$W/lib"
# the Qt6 binding library the LCL needs (LGPL, from the toolchain image the GUI was built in)
python3 tests/lib/with_slots.py 0 --label package -- docker run --rm --user "$(id -u):$(id -g)" \
  -v "$PWD/$W/lib:/o" twx/toolchain sh -c 'cp -L /usr/lib/x86_64-linux-gnu/libQt6Pas.so.6 /o/'

# ---- program folder shared by the .deb and the .run -------------------------------------------
P="$W/program"; mkdir -p "$P"
cp $LIN/twxp-qt6 "$P/twxp"; cp $LIN/twxpd $LIN/twxc "$P/"
cp Source/TWX27/TWXP.dll "$P/twxp.dll"; cp "$W/lib/libQt6Pas.so.6" "$P/"
cp -r "$SCRIPTS" "$P/scripts"; cp LICENSE "$P/"
cat > "$P/twxproxy-db" <<'L'
#!/bin/sh
# TWX Proxy DB launcher: per-user data directory, stock scripts added when missing
here=$(dirname "$(readlink -f "$0")")
data="${XDG_DATA_HOME:-$HOME/.local/share}/twxproxy"
mkdir -p "$data" && chmod 700 "$data"
cp -rn "$here/scripts" "$data/" 2>/dev/null || true
LD_LIBRARY_PATH="$here${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" exec "$here/twxp" --user-data "$@"
L
chmod 755 "$P/twxproxy-db"

# ---- .deb -------------------------------------------------------------------------------------
D="$W/deb"; mkdir -p "$D/DEBIAN" "$D/usr/lib" "$D/usr/bin" "$D/usr/share/applications" "$D/usr/share/doc/twxproxy-db"
cp -r "$P" "$D/usr/lib/twxproxy-db"
mv "$D/usr/lib/twxproxy-db/LICENSE" "$D/usr/share/doc/twxproxy-db/copyright"
ln -s ../lib/twxproxy-db/twxproxy-db "$D/usr/bin/twxproxy-db"
ln -s ../lib/twxproxy-db/twxpd "$D/usr/bin/twxpd"
cat > "$D/usr/share/applications/twxproxy-db.desktop" <<'L'
[Desktop Entry]
Type=Application
Name=TWX Proxy DB
Comment=Trade Wars 2002 helper proxy (port of TWX Proxy 2.7)
Exec=twxproxy-db
Terminal=false
Categories=Game;Network;
L
cat > "$D/DEBIAN/control" <<L
Package: twxproxy-db
Version: $DEBVER
Architecture: amd64
Maintainer: twxproxy-db project <noreply@example.invalid>
Depends: libc6, libqt6core6t64 | libqt6core6, libqt6gui6, libqt6widgets6, libqt6printsupport6, libx11-6
Installed-Size: $(du -sk "$D/usr" | cut -f1)
Section: games
Priority: optional
Homepage: https://github.com/mrdon/twxproxy-db
Description: TWX Proxy DB, a port of TWX Proxy 2.7 (preview)
 Helper proxy and script engine for Trade Wars 2002, ported from the
 Delphi original to Free Pascal/Lazarus with a Qt6 interface and a
 headless daemon (twxpd). Preview build for testing.
L
find "$D" -type d -exec chmod 755 {} +; find "$D" -type f ! -perm -100 -exec chmod 644 {} +
dpkg-deb --root-owner-group --build "$D" "$REL/twxproxy-db_${DEBVER}_amd64.deb" >/dev/null

# ---- .run: one self-unpacking file ------------------------------------------------------------
RUN="$REL/twxproxy-db-$VER-linux-x86_64.run"
cat > "$RUN" <<'L'
#!/bin/sh
# TWX Proxy DB (Qt6 GUI), one self-unpacking file. Unpacks the program into its data directory on
# first run (or when this file is newer) and starts it. Needs the system Qt6 libraries.
set -e
data="${XDG_DATA_HOME:-$HOME/.local/share}/twxproxy"
self=$(readlink -f "$0"); prog="$data/.program"
if [ ! -x "$prog/twxproxy-db" ] || [ "$self" -nt "$prog/.stamp" ]; then
  rm -rf "$prog"; mkdir -p "$prog"
  sed '1,/^__PAYLOAD__$/d' "$self" | tar -xzf - -C "$prog"
  touch "$prog/.stamp"
fi
exec "$prog/twxproxy-db" "$@"
exit 1
__PAYLOAD__
L
tar -C "$P" -czf - . >> "$RUN"; chmod 755 "$RUN"

# ---- headless tarball and Windows zip ---------------------------------------------------------
T="$W/twxproxy-db-$VER-linux-x86_64"; mkdir -p "$T"
cp $LIN/twxpd $LIN/twxc LICENSE "$T/"; cp -r "$SCRIPTS" "$T/scripts"
tar -C "$W" -czf "$REL/twxproxy-db-$VER-linux-x86_64.tar.gz" "$(basename "$T")"
Z="$W/twxproxy-db-$VER-win64"; mkdir -p "$Z"
cp $WIN/twxp.exe $WIN/twxpd.exe $WIN/twxc.exe LICENSE "$Z/"; cp Source/TWX27/TWXP.dll "$Z/TWXP.dll"; cp -r "$SCRIPTS" "$Z/scripts"
(cd "$W" && zip -qr "../$(basename "$Z").zip" "$(basename "$Z")")
rm -rf "$W"
(cd "$REL" && sha256sum * > SHA256SUMS && ls -la)
