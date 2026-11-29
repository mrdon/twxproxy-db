#!/bin/bash
# run.sh oracle|port: the high-bit file name experiment (README.md "File names"). Host script (docker).
#   oracle: the ORIGINAL TWXP.exe under Wine (twx/twx-original, never rebuilt), Unix names in UTF-8 as
#           setup.sh makes them; port: out/bin/linux-x86_64/twxpd (make build) on the same tree.
# Output: out/traps/filenames/<side>/ (fn-out.txt: what the probe wrote; new-files.txt: the names and
# contents of the files it created; listing.term: the `$ s d` script directory listing). Then
# compare.py diffs the port's output with the committed oracle output (oracle/).
set -eu
side=${1:?usage: run.sh oracle|port}
. "$(dirname "$0")/../../lib/slots.sh"
[ "$side" = oracle ] && slots_hold 1 "traps filenames oracle" "$@"      # host-wide limit on Wine containers
cd "$(dirname "$0")/../../.."
out=out/traps/filenames/$side; rm -rf "$out"; mkdir -p "$out/src"
python3 tests/traps/filenames/gen_probe.py "$out/src"
H=/work/tests/traps/filenames
collect='
  ls -bR dirs > $O/ls-dirs.txt
  for f in new*; do printf "%s\t%s\n" "$(printf %s "$f" | od -An -tx1 | tr -d "\n")" "$(cat "$f" | od -An -c | tr -s " ")"; done > $O/new-files.txt
  cp fn-out.txt $O/ 2>/dev/null || echo "no fn-out.txt"
  python3 -c "import sys; d=open(sys.argv[1],\"rb\").read(); i=d.find(b\"Listing contents\"); j=d.find(b\"Script\x1b\", i); open(sys.argv[2],\"wb\").write(d[i:j])" $O/term.bin $O/listing.term'
if [ "$side" = oracle ]; then
  [ -f out/traps/probe.xdb ] || { echo "out/traps/probe.xdb missing: tests/traps/run_probes.sh makes it (twxdump create ... 1000)"; exit 2; }
  name=twxc3-fname-$$
  trap 'docker rm -f $name >/dev/null 2>&1 || true' EXIT
  docker run -d --name $name --network none --entrypoint sleep -v "$PWD":/work twx/twx-original infinity >/dev/null
  docker exec -e O=/work/$out -e H=$H $name bash -c '
    set -e
    export DISPLAY=:99 WINEPREFIX=/wine WINEDEBUG=-all
    Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
    for i in $(seq 50); do xdpyinfo -display :99 >/dev/null 2>&1 && break; sleep 0.1; done
    grep -q twxu.twfm.net /etc/hosts || echo "127.0.0.1 twxu.twfm.net" >> /etc/hosts
    mkdir -p /tmp/c && cp $O/src/fname.ts /tmp/c/ && cd /tmp/c && twxc --root /tmp/c --out /tmp/c fname.ts >/dev/null
    cd /wine/drive_c/TWX27; mkdir -p data logs; rm -rf data/* logs/* twxp.cfg *.dat
    S=$(ls -d [Ss]cripts | head -1); cp /tmp/c/fname.cts $O/src/incuser.ts $S/; cp /work/out/traps/probe.xdb data/
    bash $H/setup.sh
    nohup wine ./twxp.exe probe.xdb /script fname.cts >/tmp/twxp.log 2>&1 &
    python3 $H/client.py $O/term.bin $PWD/go.txt; sleep 1
    '"$collect"'
    chmod -R a+rw $O'
else
  B=out/bin/linux-x86_64; [ -x $B/twxpd ] || { echo "$B/twxpd missing: make build"; exit 2; }
  docker run --rm --name twxc3-fnport-$$ --network none --user "$(id -u):$(id -g)" -e HOME=/tmp/home -e O=/work/$out -e H=$H \
    -v "$PWD":/work -w /work twx/toolchain bash -c '
    set -e
    B=/work/out/bin/linux-x86_64; P=$O/prog; mkdir -p $P/scripts $P/data $P/logs
    (cd $O/src && $B/twxc fname.ts >/dev/null) && cp $O/src/fname.cts $O/src/incuser.ts $P/scripts/
    $B/twxdump create $P/data/probe.xdb 1000 >/dev/null
    cd $P; bash $H/setup.sh
    ($B/twxpd --dir $P probe.xdb /script fname.cts > $O/twxpd.log 2>&1 &)
    python3 $H/client.py $O/term.bin $P/go.txt; sleep 1
    '"$collect"
fi
echo "run.sh $side: output in $out"
