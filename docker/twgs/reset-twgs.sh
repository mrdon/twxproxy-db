#!/bin/bash
# Restore TWGS (game files + registry) to the snapshot taken at image build
# time, so every test run starts from identical server state.
set -euo pipefail
touch /tmp/twgs.resetting
trap 'rm -f /tmp/twgs.resetting' EXIT
/opt/twgs/twgs-stop.sh
rm -rf "$TWGS_DIR/Game"
tar -C / -xpf /opt/twgs/snapshot.tar
/opt/twgs/twgs-start.sh
echo "TWGS reset to snapshot $(cat /opt/twgs/snapshot.sha256 | cut -c1-12)"
