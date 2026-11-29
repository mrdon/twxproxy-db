#!/bin/bash
# What can this runner do with a GUI session? Everything is logged, nothing fails the job.
OUT=${1:-out/probe}; mkdir -p "$OUT"
exec > >(tee "$OUT/probe.txt") 2>&1
set +e
echo "== sw_vers"; sw_vers; uname -m
echo "== console user / WindowServer"; stat -f '%Su' /dev/console; pgrep -lf WindowServer | head -2; pgrep -lf Dock | head -2
echo "== displays"; system_profiler SPDisplaysDataType 2>&1 | head -20
echo "== screencapture -x"; screencapture -x "$OUT/probe-screen.png"; echo rc=$?; ls -l "$OUT/probe-screen.png"; file "$OUT/probe-screen.png"
echo "== osascript plain"; osascript -e 'return "hello"'; echo rc=$?
echo "== osascript System Events: process list"; timeout 30 osascript -e 'tell application "System Events" to get name of every process whose background only is false'; echo rc=$?
echo "== osascript System Events: keystroke (needs Accessibility)"; timeout 30 osascript -e 'tell application "System Events" to keystroke "x" using {command down, shift down}'; echo rc=$?
echo "== TCC user db"; sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" 'select service,client,auth_value from access' 2>&1 | head -40
echo "== TCC system db"; sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" 'select service,client,auth_value from access' 2>&1 | head -40
echo "== tools"; for t in cliclick swift python3 sips iconutil codesign; do printf '%s: ' $t; command -v $t || echo none; done
python3 --version
echo "== CGEvent via python (Quartz)"; python3 -c 'import Quartz; print("Quartz ok")' 2>&1 | tail -1
echo "== CGPreflightScreenCaptureAccess / AXIsProcessTrusted via swift"
cat > "$OUT/p.swift" <<'SW'
import Cocoa
import ApplicationServices
print("AXIsProcessTrusted:", AXIsProcessTrusted())
print("CGPreflightScreenCaptureAccess:", CGPreflightScreenCaptureAccess())
SW
timeout 120 swift "$OUT/p.swift" 2>&1 | tail -5
