#!/bin/bash
# Start twgs.exe and wait until its game port is listening.
#
# Registration (offline, optional): if a runtime secret file is mounted at /run/secrets/twgs.env (or
# $TWGS_SECRET_FILE) with TWGS_Key and Lite_Code, twgs-register.py writes them to TWGS's registry BEFORE the
# server starts. The image and the snapshots never contain them, so every start (and every reset-twgs.sh,
# which restores the unregistered snapshot registry first) goes through here. Without the file TWGS stays
# unregistered: one simultaneous connection. The usable count is measured and kept in /tmp/twgs.nodes
# (read it with /opt/twgs/twgs-nodes).
set -euo pipefail
cd "$TWGS_DIR"

# TWGS only listens when the machine's own host name resolves (it does not under `docker run --network none`).
getent hosts "$(hostname)" >/dev/null 2>&1 || echo "127.0.0.1 $(hostname)" >> /etc/hosts 2>/dev/null || true

rm -f /tmp/twgs.registered /tmp/twgs.nodes
reg_rc=0
python3 /opt/twgs/twgs-register.py || reg_rc=$?
case "$reg_rc" in
  0)  touch /tmp/twgs.registered ;;
  10) echo "twgs: no registration secret (${TWGS_SECRET_FILE:-/run/secrets/twgs.env}): running UNREGISTERED, 1 simultaneous connection" ;;
  *)  echo "twgs: registration FAILED (rc $reg_rc): running UNREGISTERED, 1 simultaneous connection" >&2 ;;
esac

xvfb-run-wine wine twgs.exe >>/tmp/twgs.log 2>&1 &

# Do not probe by connecting: unregistered TWGS accepts only ONE connection at
# a time, so a probe (or a Docker healthcheck) would lock real clients out.
# Look at the kernel's listening sockets instead (0A = LISTEN, 0017 = port 23).
listening=
for _ in $(seq 1 300); do
  if awk '$4=="0A" && $2 ~ /:0017$/ {f=1} END {exit !f}' /proc/net/tcp; then
    listening=1
    break
  fi
  sleep 0.2
done
if [ -z "$listening" ]; then
  echo "TWGS did not start listening on port 23" >&2
  exit 1
fi

if [ -e /tmp/twgs.registered ]; then
  # Measure the limit once (server is idle now): a wrong key/code leaves it at 1.
  n=$(python3 /opt/twgs/twgs-nodes --probe)
  echo "$n" > /tmp/twgs.nodes
  if [ "$n" -gt 1 ]; then
    echo "twgs: REGISTERED from runtime secret: $n simultaneous connections available"
  else
    echo "twgs: registration secret supplied but TWGS still accepts only $n connection (key/code not accepted?)" >&2
  fi
else
  echo 1 > /tmp/twgs.nodes
fi
touch /tmp/twgs.ready
echo "TWGS listening on port 23"
