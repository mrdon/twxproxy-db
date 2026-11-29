#!/bin/bash
# Build one scenario snapshot (image build time): restore the pristine base snapshot, start TWGS,
# apply scenarios/<name>.json with tedit.py (creates the players through the game, edits them with
# TEDIT, verifies every value in TEDIT and in the game), stop TWGS and tar the state.
#   build-scenario.sh <name>      -> /opt/twgs/snapshots/<name>.tar, .sha256, .apply.log
set -euo pipefail
name="$1"
mkdir -p /opt/twgs/snapshots
/opt/twgs/reset-twgs.sh base
python3 -u /opt/twgs/tedit.py apply "/opt/twgs/scenarios/$name.json" \
  | tee "/opt/twgs/snapshots/$name.apply.log"
/opt/twgs/twgs-stop.sh
rm -f /tmp/twgs.ready /tmp/twgs.log
tar -C / -cpf "/opt/twgs/snapshots/$name.tar" \
  "wine/drive_c/Program Files/EIS/TWGS/Game" wine/system.reg wine/user.reg wine/userdef.reg
sha256sum "/opt/twgs/snapshots/$name.tar" > "/opt/twgs/snapshots/$name.sha256"
# Leave the image's live state on the pristine base snapshot (what the entrypoint starts from), not on
# the scenario just built.
rm -rf "$TWGS_DIR/Game"
tar -C / -xpf /opt/twgs/snapshot.tar
echo "scenario $name: $(du -h "/opt/twgs/snapshots/$name.tar" | cut -f1)"
