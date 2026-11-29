#!/bin/bash
# What does the app look like to System Events? Starts the bare binary in a fresh program dir
# (new-game Setup appears), screenshots, dumps windows and the accessibility tree.
#   explore.sh <twxp binary> <out dir>
set +e
BIN=$(cd "$(dirname "$1")" && pwd)/$(basename "$1"); mkdir -p "$2"; OUT=$(cd "$2" && pwd)
P=$RUNNER_TEMP/prog-explore; rm -rf "$P"; mkdir -p "$P"; cp "$BIN" "$P/twxp"; cp Source/TWX27/TWXP.dll "$P/twxp.dll"
( cd "$P" && TWXP_FAKE_NOW='2026-03-14 12:00:00' TWXP_TEST_MODE=1 ./twxp > "$OUT/twxp.stdout" 2>&1 & echo $! > "$OUT/pid" )
sleep 8
echo "pid $(cat "$OUT/pid") alive: $(kill -0 "$(cat "$OUT/pid")" 2>&1 && echo yes)"
screencapture -x "$OUT/01-start.png"; echo "screencapture rc=$?"
cat > "$OUT/dump.applescript" <<'AS'
on dumpElems(w)
  tell application "System Events"
    set res to ""
    try
      set els to entire contents of w
    on error e
      return "entire contents failed: " & e
    end try
    repeat with el in els
      set r to "?"
      set n to ""
      set d to ""
      set p to ""
      set s to ""
      try
        set r to role of el
      end try
      try
        set n to name of el
      end try
      try
        set d to description of el
      end try
      try
        set p to (position of el as string)
      end try
      try
        set s to (size of el as string)
      end try
      set res to res & r & " | " & n & " | " & d & " | " & p & " | " & s & linefeed
    end repeat
    return res
  end tell
end dumpElems
tell application "System Events"
  set out to "processes: " & (name of every process whose background only is false) & linefeed
  set out to out & "bg processes with twxp: " & (name of every process whose name contains "twx") & linefeed
  tell process "twxp"
    set out to out & "frontmost: " & (frontmost as string) & linefeed
    set out to out & "windows: " & (count of windows) & linefeed
    repeat with w in windows
      set out to out & "WINDOW " & (name of w) & " pos " & (position of w as string) & " size " & (size of w as string) & linefeed
      set out to out & my dumpElems(w)
    end repeat
    try
      set out to out & "menu bars: " & (count of menu bars) & linefeed
      repeat with mb in menu bars
        set out to out & "MENUBAR items: " & (count of menu bar items of mb) & " : " & (name of menu bar items of mb as string) & linefeed
      end repeat
    on error e
      set out to out & "menu bars error: " & e & linefeed
    end try
  end tell
  return out
end tell
AS
dump() { osascript "$OUT/dump.applescript" > "$OUT/ax-$1.txt" 2>&1; echo "dump $1 rc=$?"; screencapture -x "$OUT/shot-$1.png"; }
dump welcome
echo "== click OK on the welcome box"
osascript -e 'tell application "System Events" to tell process "twxp" to click button "OK" of window 1'; echo "rc=$?"
sleep 3
dump setup
echo "== status item / menu bars"
osascript -e 'tell application "System Events" to tell process "twxp" to return (count of menu bars)' 2>&1
osascript -e 'tell application "System Events" to tell process "twxp" to return name of every menu bar item of menu bar 1' 2>&1
osascript -e 'tell application "System Events" to tell process "twxp" to return (count of menu bar items of menu bar 2)' 2>&1
osascript -e 'tell application "System Events" to tell process "twxp" to return (every UI element)' 2>&1 | head -c 600
echo
echo "== quit by Apple event"
osascript -e 'tell application "System Events" to tell process "twxp" to set frontmost to true' 2>&1
osascript -e 'tell application "twxp" to quit' 2>&1; echo "quit rc=$?"
sleep 4
echo "alive after quit: $(kill -0 "$(cat "$OUT/pid")" 2>&1 && echo yes || echo no)"
ls -la "$P" | head -20
cat "$OUT/twxp.stdout" | head -20
kill "$(cat "$OUT/pid")" 2>/dev/null
exit 0
