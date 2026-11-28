#!/bin/bash
# Start twgs.exe and wait until its game port is listening.
set -euo pipefail
cd "$TWGS_DIR"
xvfb-run-wine wine twgs.exe >>/tmp/twgs.log 2>&1 &

# Do not probe by connecting: unactivated TWGS accepts only ONE connection at
# a time, so a probe (or a Docker healthcheck) would lock real clients out.
# Look at the kernel's listening sockets instead (0A = LISTEN, 0017 = port 23).
for _ in $(seq 1 300); do
  if awk '$4=="0A" && $2 ~ /:0017$/ {f=1} END {exit !f}' /proc/net/tcp; then
    touch /tmp/twgs.ready
    echo "TWGS listening on port 23"
    exit 0
  fi
  sleep 0.2
done
echo "TWGS did not start listening on port 23" >&2
exit 1
