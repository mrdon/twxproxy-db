# T8 GUI session on a native Windows desktop: the same steps and screenshot ids as
# tests/gui/gui_session.sh (Linux/Wine harness), for the port's twxproxy.exe or the original twxp.exe.
#   phase 1: empty program dir -> welcome box -> Setup in new-game mode, create `test`
#            (127.0.0.1:2002 = tests/gui/fake_server.py, listen 2300, 1000 sectors) -> terminal
#            session through the proxy (banner, $, c, relay, latency) -> exit via the tray menu
#   phase 2: restart, load gui_window via the $ menu, tray menus, History, Setup tabs, About,
#            License -> exit via the tray menu
# Windows are driven by window messages (WM_SETTEXT, BM_CLICK, the tray icon's callback message)
# and by real mouse input for menus and tabs (positions from GetMenuItemRect / TCM_GETITEMRECT).
param(
  [Parameter(Mandatory)][ValidateSet('port', 'original')][string]$Mode,
  [Parameter(Mandatory)][string]$Exe,        # program to copy into the empty program dir
  [Parameter(Mandatory)][string]$ProgDir,    # created fresh
  [Parameter(Mandatory)][string]$Out,
  [string]$Repo = '.',
  [string]$ExtraDir = ''                     # original: the extracted MSI dir (its top-level dlls are copied)
)
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'guilib.ps1')
$Repo = (Resolve-Path $Repo).Path
New-Item -ItemType Directory -Force -Path $Out, (Join-Path $Out 'full'), (Join-Path $Out 'term') | Out-Null
$script:OutDir = (Resolve-Path $Out).Path
$FullDir = Join-Path $script:OutDir 'full'
$TermDir = Join-Path $script:OutDir 'term'
$BaseFile = Join-Path $env:TEMP "twxg-base-$Mode.png"
$script:Items = @(); $script:Failures = @(); $script:Notes = @()
$VS = [System.Windows.Forms.SystemInformation]::VirtualScreen
$ParkX = $VS.Right - 20; $ParkY = [int]($VS.Top + $VS.Height / 2)
$PopX = 40; $PopY = 40        # the tray popup opens at the cursor: top-left, like Wine's tray stub
[void][G]::AllowSetForegroundWindow(-1)

function Fail([string]$m) {
  $script:Failures += $m; Log "FAILED: $m"
  try { $n = $script:Failures.Count; [void](Full "fail-$n"); Log "  full/fail-$n.png"
    if ($script:TwxPid) { Get-TwxTop $script:TwxPid | Where-Object { $_.Vis } | ForEach-Object { Log "  visible: $_" } } } catch { }
}
function Note([string]$m) { $script:Notes += $m; Log "NOTE: $m" }
function Grab([string]$path) { [G]::Capture($path, $VS.Left, $VS.Top, $VS.Width, $VS.Height) }
function Full([string]$id) { $f = Join-Path $FullDir "$id.png"; Grab $f; $f }
function Record([string]$id, [string]$title, $g, [string]$how, [bool]$ok = $true) {
  $geo = $null
  if ($g) { $geo = [ordered]@{ x = $g[0]; y = $g[1]; w = $g[2]; h = $g[3] } }
  $script:Items += [ordered]@{ id = $id; file = $(if ($ok) { "$id.png" } else { $null }); full_file = "full/$id.png";
    window_title = $title; window_geometry = $geo; how = $how; ok = $ok }
}
function Park { [void][G]::SetCursorPos($ParkX, $ParkY); Start-Sleep -Milliseconds 300 }

function WinShot([string]$id, [string]$title, [string]$how) {
  $w = Wait-Title $script:TwxPid $title 10
  if (-not $w) { Fail "${id}: no window '$title'"; [void](Full $id); Record $id $title $null $how $false; return $null }
  Start-Sleep -Milliseconds 800
  $f = Full $id
  $r = [G]::Frame($w.H)
  $g = @(($r[0] - $VS.Left), ($r[1] - $VS.Top), ($r[2] - $r[0]), ($r[3] - $r[1]))
  [G]::Crop($f, (Join-Path $script:OutDir "$id.png"), $g[0], $g[1], $g[2], $g[3])
  Record $id $title $g $how
  Log "shot $id '$title' $($g -join ',') (GetWindowRect $(([G]::WinRect($w.H)) -join ','))"
  $w
}
function Base { Park; Grab $BaseFile }
function MenuShot([string]$id, [string]$title, [string]$how, [long]$withWin = 0) {
  # crop = what changed against the base shot, looked for only around the popup menu windows (and
  # the window that owns a menu bar): other windows on the runner desktop (its console) keep changing
  Start-Sleep -Milliseconds 900
  $f = Full $id
  $rs = @(Menu-Windows $script:TwxPid | ForEach-Object { , @($_.L, $_.T, $_.R, $_.B) })
  if ($withWin) { $rs += , ([G]::Frame($withWin)) }
  if (-not $rs.Count) { Fail "${id}: no popup menu visible"; Record $id $title $null $how $false; return }
  $u = @(($rs | ForEach-Object { $_[0] } | Measure-Object -Minimum).Minimum, ($rs | ForEach-Object { $_[1] } | Measure-Object -Minimum).Minimum,
         ($rs | ForEach-Object { $_[2] } | Measure-Object -Maximum).Maximum, ($rs | ForEach-Object { $_[3] } | Measure-Object -Maximum).Maximum)
  $lim = [int[]]@(($u[0] - $VS.Left - 8), ($u[1] - $VS.Top - 8), ($u[2] - $VS.Left + 8), ($u[3] - $VS.Top + 8))
  $box = [G]::DiffBox($BaseFile, $f, $lim)
  $menus = ($rs | ForEach-Object { "($($_ -join ','))" }) -join ' '
  if (-not $box) { Fail "${id}: nothing changed against the base shot"; Record $id $title $null $how $false; return }
  [G]::Crop($f, (Join-Path $script:OutDir "$id.png"), $box[0], $box[1], $box[2], $box[3])
  Record $id $title $box "$how; popup menu windows: $menus"
  Log "menushot $id $($box -join ',') menus: $menus"
}

# ---------------------------------------------------------------- tray icon and its popup menu
function Tray-Locate {
  $l = New-Object 'System.Collections.Generic.List[long]'
  $tops = @(Get-TwxTop $script:TwxPid)
  foreach ($w in $tops) { $l.Add([long]$w.H) }
  $s = [G]::TrayFind($l)
  if ($s) {
    $p = $s.Split(' '); $h = [long]$p[0]; $cls = ($tops | Where-Object { $_.H -eq $h }).Cls
    # LCL win32 (TTrayIconClass): WM_USER+25; VCL TTrayIcon (TPUtilWindow): WM_SYSTEM_TRAY_MESSAGE = WM_USER+1
    $msg = if ($cls -eq 'TTrayIconClass') { 0x419 } else { 0x401 }
    $script:Tray = @{ H = $h; Id = [long]$p[1]; Msg = $msg }
    Log "tray icon: hwnd=0x$('{0:X}' -f $h) cls=$cls uID=$($p[1]) rect=($($p[2]),$($p[3]),$($p[4]),$($p[5])) msg=0x$('{0:X}' -f $msg)"
  } else {
    $t = $tops | Where-Object { $_.Cls -eq 'TTrayIconClass' } | Select-Object -First 1
    if ($t) { $script:Tray = @{ H = [long]$t.H; Id = 25; Msg = 0x419 }; Log 'tray icon: Shell_NotifyIconGetRect found nothing; using TTrayIconClass' }
    else { Fail 'tray icon not found'; ($tops | ForEach-Object { "  $_" }) -join "`n" | Write-Host }
  }
}
function Tray-Open {
  if (-not $script:Tray) { Tray-Locate }
  if (-not $script:Tray) { return $null }
  [void][G]::SetCursorPos($PopX, $PopY); Start-Sleep -Milliseconds 150
  [void][G]::PostMessage([IntPtr]$script:Tray.H, [uint32]$script:Tray.Msg, [IntPtr]$script:Tray.Id, [IntPtr]0x205)  # WM_RBUTTONUP
  $m = $null
  for ($i = 0; $i -lt 30 -and -not $m; $i++) { Start-Sleep -Milliseconds 100; $m = Menu-Windows $script:TwxPid | Select-Object -First 1 }
  if (-not $m) { Fail 'tray popup did not open'; Menu-Close; return $null }
  Park
  Start-Sleep -Milliseconds 400
  $m
}
$TrayText = @{ connect = 'Connect'; load = 'Load Script'; stop = 'Stop Script'; stopall = 'Stop All Scripts'; quick = 'Quick Load';
  bot = 'Load Bot'; view = 'View'; data = 'Data'; help = 'Help'; setup = 'Setup'; exit = 'Exit' }
$script:Dumped = @{}
function Menu-Find($menuWnd, [string]$text, [scriptblock]$fallback) {
  $items = @([G]::Items([G]::MenuOf($menuWnd.H), $menuWnd.H))
  $sig = ($items | ForEach-Object { $_.ToString() }) -join "`n"
  if (-not $script:Dumped[$sig]) { $script:Dumped[$sig] = 1; Log "menu items:`n$sig" }
  $it = $items | Where-Object { ($_.Text -replace '&', '') -replace '\t.*$', '' -eq $text } | Select-Object -First 1
  if (-not $it -and $fallback) { $it = & $fallback $items; if ($it) { Log "menu item '$text' by position: $it" } }
  if (-not $it) { Fail "menu item '$text' not found" }
  $it
}
function Tray-Item($m, [string]$key) {
  Menu-Find $m $TrayText[$key] {
    param($items)
    $real = @($items | Where-Object { -not $_.Sep }); $subs = @($real | Where-Object { $_.Sub }); $plain = @($real | Where-Object { -not $_.Sub })
    $order = if ($subs.Count -ge 7) { 'stop', 'stopall', 'quick', 'bot', 'view', 'data', 'help' } else { 'quick', 'bot', 'view', 'data', 'help' }
    $i = [array]::IndexOf($order, $key)
    if ($i -ge 0 -and $i -lt $subs.Count) { return $subs[$i] }
    switch ($key) { 'connect' { $plain[0] } 'load' { $plain[1] } 'setup' { $plain[$plain.Count - 2] } 'exit' { $plain[$plain.Count - 1] } }
  }
}
function Center($it) { @([int](($it.L + $it.R) / 2), [int](($it.T + $it.B) / 2)) }
function Menu-Sub([string]$key) {       # open the tray popup and hover KEY's submenu; returns the submenu window
  $m = Tray-Open; if (-not $m) { return $null }
  $it = Tray-Item $m $key; if (-not $it) { Menu-Close; return $null }
  $before = @(Menu-Windows $script:TwxPid | ForEach-Object { $_.H })
  $c = Center $it; [void][G]::SetCursorPos(($it.L + 30), $c[1])
  $sub = $null
  for ($i = 0; $i -lt 30 -and -not $sub; $i++) {
    Start-Sleep -Milliseconds 100
    $sub = Menu-Windows $script:TwxPid | Where-Object { $before -notcontains $_.H } | Select-Object -First 1
  }
  Start-Sleep -Milliseconds 800
  if (-not $sub) { Fail "submenu of '$key' did not open"; Menu-Close }
  $sub
}
function Menu-Click([string]$key) {
  $m = Tray-Open; if (-not $m) { return }
  $it = Tray-Item $m $key; if (-not $it) { Menu-Close; return }
  $c = Center $it; [G]::Click($c[0], $c[1], $false); Log "tray > $key"; Start-Sleep -Milliseconds 600
}
function Menu-SubClick([string]$key, [string]$text, [int]$fallbackIndex) {
  $sub = Menu-Sub $key; if (-not $sub) { return }
  $it = Menu-Find $sub $text { param($items) $r = @($items | Where-Object { -not $_.Sep }); if ($fallbackIndex -lt 0) { $r[$r.Count - 1] } else { $r[$fallbackIndex] } }
  if (-not $it) { Menu-Close; return }
  $c = Center $it; [void][G]::SetCursorPos($c[0], ($sub.T + 4)); Start-Sleep -Milliseconds 200
  [G]::Click($c[0], $c[1], $false); Log "tray > $key > $text"; Start-Sleep -Milliseconds 600
}
function Menu-Close {
  [G]::Click($ParkX, $ParkY, $false); Start-Sleep -Milliseconds 400
  for ($i = 0; $i -lt 4 -and (Menu-Windows $script:TwxPid).Count; $i++) {
    foreach ($w in (Menu-Windows $script:TwxPid)) { [void][G]::PostMessage([IntPtr]$w.H, 0x100, [IntPtr]0x1B, [IntPtr]0) }
    Start-Sleep -Milliseconds 400
  }
  if ((Menu-Windows $script:TwxPid).Count) {
    Log 'menus still open after Escape: WM_CANCELMODE to the program windows'
    foreach ($w in (Get-TwxTop $script:TwxPid)) { [void][G]::PostMessage([IntPtr]$w.H, 0x1F, [IntPtr]0, [IntPtr]0) }
    Start-Sleep -Milliseconds 500
  }
  if ((Menu-Windows $script:TwxPid).Count) { Fail 'popup menu could not be closed' }
}
function Activate($w) {  # click the caption bar (a real activation, no keyboard needed)
  $r = [G]::Frame($w.H); [G]::Click(($r[0] + 70), ($r[1] + 10), $false); Start-Sleep -Milliseconds 400
}

# ---------------------------------------------------------------- program, server, terminal
function Start-Program([string[]]$argv) {
  if ($Mode -eq 'port') { $env:TWXP_TEST_MODE = '1'; $env:TWXP_FAKE_NOW = '2026-03-14 12:00:00' }
  else { Remove-Item Env:TWXP_TEST_MODE, Env:TWXP_FAKE_NOW -ErrorAction SilentlyContinue }
  $psi = @{ FilePath = $script:ProgExe; WorkingDirectory = $ProgDir; PassThru = $true }
  if ($argv -and $argv.Count) { $psi.ArgumentList = $argv }
  $p = Start-Process @psi
  $script:Proc = $p; $script:TwxPid = $p.Id; $script:Tray = $null
  Log "started $script:ProgExe pid=$($p.Id) args='$($argv -join ' ')'"
}
function Wait-Listen([int]$seconds) { Wait-Until { Test-Listening 2300 } $seconds $script:TwxPid 'listen' }
function Term([string]$name, [string[]]$steps) {
  $o = Join-Path $script:OutDir "term-$name.txt"
  & python (Join-Path $Repo 'tests\gui\term.py') --port 2300 --out (Join-Path $TermDir $name) @steps *> $o
  Log "term $name rc=$LASTEXITCODE -> $(Get-Content $o -Raw)"
}
function Exit-Program([string]$label) {
  Menu-Click exit
  $t0 = Get-Date
  while (((Get-Date) - $t0).TotalSeconds -lt 30 -and -not $script:Proc.HasExited) {
    [void](Dismiss-Dialogs $script:TwxPid "exit-$label"); Start-Sleep -Milliseconds 300
  }
  if ($script:Proc.HasExited) { Log "exited ($label) code $($script:Proc.ExitCode) after $([int]((Get-Date) - $t0).TotalMilliseconds) ms"; "$($script:Proc.ExitCode)" | Set-Content (Join-Path $script:OutDir "exit-status-$label") }
  else {
    Fail "still running 30 s after tray > Exit ($label)"; [void](Full "exit-failure-$label"); Dump-Windows "exit-failure-$label" $script:TwxPid
    Stop-Process -Id $script:TwxPid -Force; Start-Sleep 2; 'still-running' | Set-Content (Join-Path $script:OutDir "exit-status-$label")
  }
  Get-ChildItem $ProgDir -Filter '*.log' | ForEach-Object { Copy-Item $_.FullName (Join-Path $script:OutDir "$($_.BaseName)-$label.log") }
}
function Save-ProgFiles([string]$label) {
  $d = Join-Path $script:OutDir "progdir-$label"; New-Item -ItemType Directory -Force $d | Out-Null
  Get-ChildItem $ProgDir -Force -Recurse | Where-Object { $_.FullName -notmatch '\\scripts\\' } |
    Format-Table @{n = 'Path'; e = { $_.FullName.Substring($ProgDir.Length) } }, Length, LastWriteTime -AutoSize |
    Out-String -Width 300 | Set-Content "$d.txt"
  foreach ($f in 'TWX2401.dat', 'twxp.cfg', '*.log') { Copy-Item (Join-Path $ProgDir $f) $d -ErrorAction SilentlyContinue }
}

# ---------------------------------------------------------------- setup
Log "mode=$Mode exe=$Exe progdir=$ProgDir"
Log ("session: user={0} sessionId={1} interactive={2}" -f $env:USERNAME, (Get-Process -Id $PID).SessionId, [Environment]::UserInteractive)
Log ("screen: {0}; os: {1}" -f $VS, [Environment]::OSVersion.VersionString)
# the runner's own console window sits on the desktop: minimize everything before the program starts
try { (New-Object -ComObject Shell.Application).MinimizeAll(); Start-Sleep 1 } catch { Log "MinimizeAll failed: $_" }
$dbg = New-Object DbgCapture (Join-Path $script:OutDir 'debugstring.txt'); $dbg.Start()
if (Test-Path $ProgDir) { Remove-Item $ProgDir -Recurse -Force }
New-Item -ItemType Directory -Force (Join-Path $ProgDir 'scripts') | Out-Null
$ProgDir = (Resolve-Path $ProgDir).Path
if ($ExtraDir) { Get-ChildItem $ExtraDir -File | Where-Object { $_.Extension -match '^\.(dll|exe)$' } | ForEach-Object { Copy-Item $_.FullName $ProgDir } }
$script:ProgExe = Join-Path $ProgDir (Split-Path $Exe -Leaf)
Copy-Item $Exe $script:ProgExe -Force
if (-not (Test-Path (Join-Path $ProgDir 'twxp.dll'))) { Copy-Item (Join-Path $Repo 'Source\TWX27\TWXP.dll') (Join-Path $ProgDir 'twxp.dll') }
Copy-Item (Join-Path $Repo 'tests\gui\scripts\*') (Join-Path $ProgDir 'scripts') -Recurse
Get-ChildItem $ProgDir -Recurse | ForEach-Object { Log ("  {0,9} {1}" -f $_.Length, $_.FullName.Substring($ProgDir.Length)) }
$srv = Start-Process python -ArgumentList @((Join-Path $Repo 'tests\gui\fake_server.py'), '--port', '2002', '--log', (Join-Path $script:OutDir 'server-received.bin')) -PassThru -WindowStyle Hidden
Start-Sleep 1

# ---------------------------------------------------------------- phase 1
Start-Program @()
$w = Wait-Title $script:TwxPid 'Information' 20
if ($w) {
  [void](WinShot dialog-welcome Information 'First start, no data\ directory: welcome box')
  $b = [Win]::Children($w.H) | Where-Object { $_.Cls -match 'Button' -and $_.Vis } | Select-Object -First 1
  if ($b) { [Win]::BtnClick($b.H); Log "welcome box: clicked '$($b.Text)'" } else { [Win]::Close($w.H) }
} else { Fail 'no welcome box'; [void](Full no-welcome); Dump-Windows 'no-welcome' $script:TwxPid }

$sw = Wait-Title $script:TwxPid 'Setup' 20
if (-not $sw) { Fail 'no Setup form'; [void](Full failure); Dump-Windows 'no-setup' $script:TwxPid }
else {
  [void](WinShot setup-server-newgame Setup 'After OK on the welcome box: Setup, Server tab, <New Game> being edited')
  Dump-Windows 'setup-newgame' $script:TwxPid
  $kids = [Win]::Children($sw.H)
  $btn = { param($k, $t) $k | Where-Object { $_.Cls -match 'Button' -and $_.Vis -and $_.Text -eq $t } }
  $innerOk = & $btn $kids '&OK' | Where-Object { $_.Parent -ne $sw.H } | Select-Object -First 1
  $outerOk = & $btn $kids '&OK' | Where-Object { $_.Parent -eq $sw.H } | Select-Object -First 1
  Log "inner OK: $innerOk"; Log "outer OK: $outerOk"
  $edits = @()
  if ($innerOk) { $edits = @($kids | Where-Object { $_.Vis -and $_.Cls -match '^T?Edit$' -and $_.Parent -eq $innerOk.Parent } | Sort-Object { $_.T }, { $_.L }) }
  if ($edits.Count -lt 5) { Fail "Setup: expected >= 5 edits next to the inner OK, got $($edits.Count)" }
  else {
    # (top, left) order: Name, Server address, Server port, Listening port, Sectors
    $vals = 'test', '127.0.0.1', '2002', '2300', '1000'
    for ($i = 0; $i -lt 5; $i++) { [Win]::SetText($edits[$i].H, $vals[$i]) }
    Start-Sleep -Milliseconds 600
    $now = [Win]::Children($sw.H)
    for ($i = 0; $i -lt 5; $i++) { $h = $edits[$i].H; Log ("edit[$i] at ({0},{1}) = '{2}'" -f $edits[$i].L, $edits[$i].T, ($now | Where-Object { $_.H -eq $h }).Text) }
  }
  [void](WinShot setup-server-filled Setup 'Name test, server 127.0.0.1:2002, listening port 2300, sectors 1000 entered')
  if ($innerOk) { [Win]::BtnClick($innerOk.H); Log 'inner OK' }
  if (-not (Wait-Until { Test-Path (Join-Path $ProgDir 'data\test.xdb') } 15 $script:TwxPid 'inner-ok')) { Fail 'data\test.xdb not created by inner OK' }
  Start-Sleep 1
  if ($outerOk) { [Win]::BtnClick($outerOk.H); Log 'outer OK' }
}
if (Wait-Listen 30) { Log 'listening on 2300' } else { Fail 'not listening on 2300 after Setup'; [void](Full failure-listen); Dump-Windows 'no-listen' $script:TwxPid }
Save-ProgFiles 'after-setup'

Term session @('recv:2', 'send:$', 'recv:1.5', 'send:c', 'recv:3', 'send:hello proxy\r', 'recv:1.5', 'latency:200')
$rx = Join-Path $script:OutDir 'server-received.bin'
if ((Test-Path $rx) -and ([IO.File]::ReadAllText($rx) -match 'hello proxy')) { Log 'relay: server received the line' } else { Fail 'relay: line not seen by the server' }

Exit-Program phase1
Save-ProgFiles 'phase1-final'

# ---------------------------------------------------------------- phase 2
Start-Program @()
if (-not (Wait-Listen 20)) {
  Dump-Windows 'phase2-start' $script:TwxPid; [void](Full phase2-not-listening)
  if ($Mode -eq 'original') {
    Note 'phase 2: the original did not reopen the database by itself; restarted as twxp.exe test.xdb'
    Stop-Process -Id $script:TwxPid -Force; Start-Sleep 2
    Start-Program @('test.xdb')
    if (-not (Wait-Listen 20)) { Fail 'phase 2: not listening (also with test.xdb)' }
  } else { Fail 'phase 2: not listening (database did not reopen)' }
}
Start-Sleep 2
$termArgs = @((Join-Path $Repo 'tests\gui\term.py'), '--port', '2300', '--out', (Join-Path $TermDir 'phase2'),
  'recv:2', 'send:$', 'recv:1', 'send:s', 'recv:1', 'send:s', 'recv:1', 'send:gui_window\r', 'recv:3')
$tp = Start-Process python -ArgumentList $termArgs -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $script:OutDir 'term-phase2.txt')
Start-Sleep 9
[void](WinShot script-window 'Test Window' '$ S S gui_window: window test 300 200 "Test Window" ontop')
Base; if (Tray-Open) { MenuShot tray-popup-running '(popup menu)' 'tray popup while gui_window runs' }; Menu-Close
Base; if (Menu-Sub stop) { MenuShot tray-popup-stop '(popup menu)' 'hover Stop Script' }; Menu-Close
Base; if (Menu-Sub stopall) { MenuShot tray-popup-stopall '(popup menu)' 'hover Stop All Scripts' }; Menu-Close
Menu-SubClick stopall 'All (Including System)' 0; Start-Sleep 1.5
if (Find-Title $script:TwxPid 'Test Window') { Fail 'script window still open after Stop All Scripts > All' }
Base; if (Tray-Open) { MenuShot tray-popup '(popup menu)' 'tray popup, no script running' }; Menu-Close
foreach ($k in 'quick', 'bot', 'view', 'data', 'help') {
  Base; if (Menu-Sub $k) { MenuShot "tray-popup-$k" '(popup menu)' "hover $($TrayText[$k])" }; Menu-Close
}
# History via View > History
Menu-SubClick view 'History' 0
$hw = Wait-Title $script:TwxPid 'History' 10
if ($hw) {
  [void](WinShot history-messages History 'tray > View > History')
  foreach ($rb in @(@('Fighters', 'history-fighters'), @('Computer', 'history-computer'), @('Messages', $null))) {
    $b = Child-Button $hw.H $rb[0]
    if ($b) { [Win]::BtnClick($b.H); Start-Sleep -Milliseconds 500 } else { Fail "History: no radio button '$($rb[0])'" }
    if ($rb[1]) { [void](WinShot $rb[1] History "History: $($rb[0]) selected") }
  }
  Activate $hw; Base
  $bar = [G]::BarMenu($hw.H)
  $vi = @([G]::Items($bar, $hw.H)) | Select-Object -First 1
  Log "History menu bar item: $vi"
  if ($vi) { $c = Center $vi; [G]::Click($c[0], $c[1], $false); MenuShot history-menu-view History 'History: main menu View dropped down' $hw.H; Menu-Close }
  else { Fail 'History: no menu bar' }
  [void](Click-Button $hw.H '&Close' 'History close')
  if (Find-Title $script:TwxPid 'History') { Log 'History still open: WM_CLOSE'; [Win]::Close($hw.H) }
} else { Fail 'History did not open' }
# Setup via the tray menu, every visible tab
Menu-Click setup
$sw = Wait-Title $script:TwxPid 'Setup' 10
if ($sw) {
  [void](WinShot setup-server Setup 'tray > Setup, database test exists (view mode)')
  $pc = [Win]::Children($sw.H) | Where-Object { $_.Vis -and $_.Cls -match 'PageControl|SysTabControl32|TabControl' } | Select-Object -First 1
  if ($pc) {
    $n = [G]::TabCount($pc.H); Log "page control $pc tabs=$n"
    $names = @{ 1 = 'setup-program'; 2 = 'setup-logging'; 3 = 'setup-autorun' }
    foreach ($i in 1, 2, 3) {
      $r = [G]::TabRect($pc.H, $i)
      if ($r) { [G]::Click([int](($r[0] + $r[2]) / 2), [int](($r[1] + $r[3]) / 2), $false); Park; Log "tab $i rect $($r -join ',')" }
      else { Fail "Setup: no rect for tab $i" }
      [void](WinShot $names[$i] Setup "Setup: tab $i clicked")
    }
  } else { Fail 'Setup: no page control'; Dump-Windows 'setup-view' $script:TwxPid }
  $cancel = [Win]::Children($sw.H) | Where-Object { $_.Vis -and $_.Text -eq '&Cancel' -and $_.Parent -eq $sw.H } | Select-Object -First 1
  if ($cancel) { [Win]::BtnClick($cancel.H); Start-Sleep 1 } else { Fail 'Setup: no outer Cancel' }
  [void](Dismiss-Dialogs $script:TwxPid 'setup-cancel')
  if (Find-Title $script:TwxPid 'Setup') { Fail 'Setup still open after Cancel'; [Win]::Close($sw.H) }
} else { Fail 'Setup did not open from the tray' }
# About (Help > About) and License
Menu-SubClick help 'About' -1
$aw = Wait-Title $script:TwxPid 'About' 10
if ($aw) {
  [void](WinShot about About 'tray > Help > About')
  if (Click-Button $aw.H '&License' 'About license') {
    $lw = Wait-Title $script:TwxPid 'License Agreement' 10
    if ($lw) { [void](WinShot license 'License Agreement' 'About > License'); [void](Click-Button $lw.H '&OK' 'License OK') }
    else { Fail 'License did not open' }
  }
  [void](Click-Button $aw.H '&Close' 'About close')
} else { Fail 'About did not open' }
if (-not $tp.WaitForExit(20000)) { Log 'term phase2 still running: killing'; Stop-Process -Id $tp.Id -Force }
Exit-Program phase2
Save-ProgFiles 'phase2-final'
Stop-Process -Id $srv.Id -Force -ErrorAction SilentlyContinue
$dbg.Stop()

# ---------------------------------------------------------------- manifest
$lat = $null; $lf = Join-Path $TermDir 'session\latency.json'
if (Test-Path $lf) { $lat = Get-Content $lf -Raw | ConvertFrom-Json }
$m = [ordered]@{ mode = $Mode; exe = (Split-Path $Exe -Leaf); exe_md5 = (Get-FileHash $Exe -Algorithm MD5).Hash.ToLower()
  os = [Environment]::OSVersion.VersionString; screen = "$($VS.Width)x$($VS.Height)"
  dpi = (Get-ItemProperty 'HKCU:\Control Panel\Desktop' -Name LogPixels -ErrorAction SilentlyContinue).LogPixels
  latency_ms = $lat; failures = $script:Failures; notes = $script:Notes; items = $script:Items }
$m | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $script:OutDir 'manifest.json')
Log "done: $(@($script:Items | Where-Object { $_.ok }).Count) shots, $($script:Failures.Count) failures"
if ($lat) { Log "latency median $($lat.median) ms" }
exit 0
