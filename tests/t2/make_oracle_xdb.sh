#!/bin/bash
# make_oracle_xdb.sh: have the ORIGINAL TWX Proxy 2.7.00a create a fresh database, for T2.
#
# Runs on the host (needs docker and the twx/twx-original image; never rebuilds it). A throwaway
# container (no network, no game server) starts TWXP.exe under Wine; its entrypoint drives the
# real Setup form (docker/twx-original/twx-provision), which creates data\test.xdb through
# TWXDatabase.CreateDatabase. The file is copied to out/t2/oracle/fresh-<sectors>.xdb together
# with the form values used (fresh-<sectors>.json), which run_t2.py passes to `twxdump create`.
# Writes under out/ only. Takes about a minute.
set -eu
. "$(dirname "$0")/../lib/slots.sh"
slots_hold 1 "t2 oracle xdb" "$@"      # host-wide limit on heavy containers (tests/lib/slots.py)
cd "$(dirname "$0")/../.."
sectors="${1:-1000}"
name="twxb-t2-oracle-$$"
run="out/t2/oracle-run-$$"
dest="out/t2/oracle"
mkdir -p "$run" "$dest"
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$run"; }
trap cleanup EXIT
# env = the image defaults, stated explicitly (they are the Setup form inputs)
docker run -d --name "$name" --network none -v "$PWD/$run":/work/out \
  -e TWX_BUILD=2.7.00a -e TWX_DB=test -e TWX_SERVER_HOST=twgs -e TWX_SERVER_PORT=23 \
  -e TWX_LISTEN_PORT=2300 -e TWX_SECTORS="$sectors" twx/twx-original >/dev/null
for i in $(seq 1 180); do
  [ -e "$run/.ready" ] && break
  if ! docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null | grep -q true; then break; fi
  sleep 1
done
[ -e "$run/.ready" ] || { docker logs "$name" | tail -20; echo "oracle did not become ready" >&2; exit 1; }
docker exec "$name" twx-copy-data /work/out/xdb-copy >/dev/null
docker exec "$name" chown -R "$(id -u):$(id -g)" /work/out
cp "$run/xdb-copy/data/test.xdb" "$dest/fresh-$sectors.xdb"
cat > "$dest/fresh-$sectors.json" <<JSON
{"sectors": $sectors, "form": {"address": "twgs", "serverport": "23", "listenport": "2300",
 "loginscript": "Login.ts", "uselogin": "0", "userlogin": "0", "loginname": "", "password": "",
 "iconfile": "", "game": ""}}
JSON
echo "wrote $dest/fresh-$sectors.xdb ($(stat -c %s "$dest/fresh-$sectors.xdb") bytes)"
