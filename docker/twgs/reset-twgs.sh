#!/bin/bash
# Restore TWGS (game files + registry) to a snapshot taken at image build time, so every test run
# starts from identical server state. The snapshots hold the UNREGISTERED registry; twgs-start.sh re-applies the
# optional registration from the runtime secret (/run/secrets/twgs.env) after the restore.
#   reset-twgs.sh             restore the pristine new-game snapshot (/opt/twgs/snapshot.tar)
#   reset-twgs.sh <scenario>  restore /opt/twgs/snapshots/<scenario>.tar (same universe, plus the
#                             TEDIT-prepared players/settings; see SCENARIOS.md)
#   reset-twgs.sh --list      list the available snapshots
set -euo pipefail
if [ "${1:-}" = "--list" ]; then
  echo "base (default)"; ls /opt/twgs/snapshots/*.tar 2>/dev/null | sed 's#.*/##; s#\.tar$##'; exit 0
fi
name="${1:-}"
if [ -z "$name" ] || [ "$name" = "base" ]; then
  tarball=/opt/twgs/snapshot.tar; sumfile=/opt/twgs/snapshot.sha256; label=base
else
  tarball="/opt/twgs/snapshots/$name.tar"; sumfile="/opt/twgs/snapshots/$name.sha256"; label="scenario $name"
  if [ ! -f "$tarball" ]; then
    echo "reset-twgs: no scenario '$name'. Available: base $(ls /opt/twgs/snapshots/*.tar 2>/dev/null | sed 's#.*/##; s#\.tar$##' | tr '\n' ' ')" >&2
    exit 2
  fi
fi
touch /tmp/twgs.resetting
trap 'rm -f /tmp/twgs.resetting' EXIT
/opt/twgs/twgs-stop.sh
rm -rf "$TWGS_DIR/Game"
tar -C / -xpf "$tarball"
/opt/twgs/twgs-start.sh
echo "TWGS reset to $label snapshot $(cut -c1-12 "$sumfile") ($(/opt/twgs/twgs-nodes) simultaneous connection(s)$([ -e /tmp/twgs.registered ] && echo ", registered"))"
