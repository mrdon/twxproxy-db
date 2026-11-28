#!/bin/sh
# Smoke test for the twx/toolchain image. Run INSIDE the container with the
# repo mounted at /work (non-root is fine):
#   docker run --rm --user $(id -u):$(id -g) -v "$PWD":/work -w /work twx/toolchain \
#       sh docker/toolchain/smoke/run.sh
# Outputs go under /work/out/smoke (gitignored).
set -eu
S=/work/docker/toolchain/smoke
O=/work/out/smoke
rm -rf "$O"; mkdir -p "$O/linux" "$O/win64"

echo "== uid $(id -u); fpc $(fpc -iV); lazbuild $(lazbuild --version)"

echo "== console: linux-x86_64"
fpc -Mdelphi -Sh -FU"$O/linux" -FE"$O/linux" "$S/hello.pas" >/dev/null
"$O/linux/hello"

echo "== console: win64 cross"
fpc -Twin64 -Px86_64 -Mdelphi -Sh -FU"$O/win64" -FE"$O/win64" "$S/hello.pas" >/dev/null
file "$O/win64/hello.exe" | tee /dev/stderr | grep -q 'PE32+ executable.*x86-64'

for proj in lpi/hello_lpi gui/hello_gui; do
  n=$(basename "$proj"); d=$O/$(dirname "$proj"); mkdir -p "$d"
  cp "$S/$proj".lpi "$S/$proj".lpr "$d/"
  echo "== lazbuild $n: linux-x86_64"
  (cd "$d" && lazbuild -q --os=linux --cpu=x86_64 "$n.lpi" >/dev/null && ls -l "$n")
  echo "== lazbuild $n: win64"
  (cd "$d" && lazbuild -q --os=win64 --cpu=x86_64 "$n.lpi" >/dev/null && file "$n.exe")
done

echo "== lazbuild hello_gui: linux qt6"
(cd "$O/gui" && lazbuild -q --widgetset=qt6 --build-mode=Default "hello_gui.lpi" >/dev/null && ls -l hello_gui)

echo "== run hello_lpi, and hello_gui (gtk2) under Xvfb"
"$O/lpi/hello_lpi"
(cd "$O/gui" && lazbuild -q --widgetset=gtk2 hello_gui.lpi >/dev/null && xvfb-run -a ./hello_gui --run)
echo "SMOKE OK"
