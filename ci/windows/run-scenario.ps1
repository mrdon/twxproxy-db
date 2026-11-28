# Drives the original TWXP.exe: provision a game through the Setup form, exit cleanly, restart, exit again.
param(
  [Parameter(Mandatory)][string]$ProgDir,
  [Parameter(Mandatory)][string]$Out,
  [string]$Build = '2.7.00a',
  [string]$ExitMethod = 'telnet',      # telnet | wmclose | wmquit
  [string]$Variant = 'none',           # none | program (touch Program tab) | scriptarg | nodatadir (let TWX create data\ itself)
  [string]$GameName = 'test', [int]$ListenPort = 2300, [int]$SrvPort = 2002, [int]$Sectors = 1000
)
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'twxlib.ps1')
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$script:OutDir = (Resolve-Path $Out).Path
$ProgDir = (Resolve-Path $ProgDir).Path
$exe = Join-Path $ProgDir 'twxp.exe'
$script:menuKey = '$'
Log "build=$Build exit=$ExitMethod variant=$Variant progdir=$ProgDir"
Log ("session: user={0} sessionId={1} interactive={2}" -f $env:USERNAME, (Get-Process -Id $PID).SessionId, [Environment]::UserInteractive)
Log ("screen: {0}" -f [System.Windows.Forms.SystemInformation]::VirtualScreen)
Log ("os: {0}" -f [Environment]::OSVersion.VersionString)

$dbg = New-Object DbgCapture (Join-Path $script:OutDir 'debugstring.txt'); $dbg.Start()
$fsw = New-Object FsWatch $ProgDir, (Join-Path $script:OutDir 'fswatch.txt')

# Start state: like the Wine oracle, pre-create data\ and logs\ (otherwise a welcome dialog is shown).
if ($Variant -ne 'nodatadir') { New-Item -ItemType Directory -Force -Path (Join-Path $ProgDir 'data'), (Join-Path $ProgDir 'logs') | Out-Null }
List-Files $ProgDir 'before'

function Start-Twx([string[]]$argv) {
  $psi = @{ FilePath = $exe; WorkingDirectory = $ProgDir; PassThru = $true }
  if ($argv -and $argv.Count) { $psi.ArgumentList = $argv }
  $p = Start-Process @psi
  Log "started twxp.exe pid=$($p.Id) args='$($argv -join ' ')'"
  $p
}

function Stop-Twx($p, [string]$label) {
  # Returns $true if the program exited by itself.
  if ($Variant -eq 'client' -and $ExitMethod -ne 'telnet') {
    $script:holdClient = New-Object Net.Sockets.TcpClient; $script:holdClient.Connect('127.0.0.1', $ListenPort)
    Log 'holding a telnet client connection open during the exit'; Start-Sleep -Seconds 2
  }
  switch ($ExitMethod) {
    'telnet' {
      [void](Invoke-Telnet $ListenPort @($script:menuKey, 'X', 'Y') "exit-$label" 1500)
    }
    'wmclose' {
      foreach ($w in (Get-TwxTop $p.Id)) { Log "WM_CLOSE -> $($w.Cls) '$($w.Text)'"; [Win]::Close($w.H) }
    }
    'wmquit' {
      foreach ($t in $p.Threads) { [void][Win]::PostThreadMessage([uint32]$t.Id, 0x0012, [IntPtr]::Zero, [IntPtr]::Zero) }
      Log 'WM_QUIT posted to all threads'
    }
  }
  $t0 = Get-Date
  while (((Get-Date) - $t0).TotalSeconds -lt 40 -and -not $p.HasExited) {
    [void](Dismiss-Dialogs $p.Id "exit-$label")
    Start-Sleep -Milliseconds 400
  }
  if ($p.HasExited) { Log "twxp.exe exited by itself, exit code $($p.ExitCode), after $([int]((Get-Date) - $t0).TotalMilliseconds) ms"; return $true }
  Log 'twxp.exe did NOT exit within 40 s'
  Shot "noexit-$label"; Dump-Windows "noexit-$label" $p.Id
  return $false
}

# ---------------------------------------------------------------- generation 1
$t1 = Get-Date
$argv = @()
if ($Variant -eq 'scriptarg') { $argv = @('1_Port.ts') }
$p = Start-Twx $argv
Start-Sleep -Seconds 3
Shot 'launch+3s'
Dump-Windows 'launch' $p.Id

$setup = $null
$ok = Wait-Until { $script:setup = Find-Win $p.Id 'TfrmSetup'; [bool]$script:setup } 60 $p.Id 'waiting-for-setup'
if (-not $ok) { Shot 'no-setup'; Dump-Windows 'no-setup' $p.Id; Log 'FATAL: Setup form never appeared'; $dbg.Stop(); exit 2 }
Start-Sleep -Seconds 2
$setup = Find-Win $p.Id 'TfrmSetup'
Log "Setup form: $setup"
Shot 'setup-open'
Dump-Windows 'setup-open' $p.Id
Dump-Uia 'setup-open' $setup.H

$kids = [Win]::Children($setup.H)
$panels = $kids | Where-Object { $_.Cls -eq 'TPanel' }
$edits = $kids | Where-Object { $_.Cls -eq 'TEdit' -and $_.Vis } | Sort-Object { $_.T }, { $_.L }
Log "visible TEdit count (server tab): $(@($edits).Count)"
if (@($edits).Count -lt 9) { Log 'FATAL: expected 9 visible edits'; Shot 'edits-wrong'; $dbg.Stop(); exit 3 }
# order by (top,left): Name, Host, ServerPort, ListenPort, Sectors, LoginScript, LoginName, Password, Game
$set = @{0 = $GameName; 1 = '127.0.0.1'; 2 = "$SrvPort"; 3 = "$ListenPort"; 4 = "$Sectors"}
foreach ($i in 0..4) { [Win]::SetText($edits[$i].H, $set[$i]); Log "edit[$i] <- '$($set[$i])'" }
Start-Sleep -Milliseconds 800
foreach ($i in 0..4) { Log ("edit[$i] reads back '{0}'" -f ($edits[$i].Text)) }
$kids = [Win]::Children($setup.H)
foreach ($i in 0..4) { $h = $edits[$i].H; $cur = ($kids | Where-Object { $_.H -eq $h }).Text; Log "edit[$i] now '$cur'" }
Shot 'setup-filled'

$innerOk = $kids | Where-Object { $_.Cls -eq 'TButton' -and $_.Text -eq '&OK' -and $panels.H -contains $_.Parent } | Select-Object -First 1
$outerOk = $kids | Where-Object { $_.Cls -eq 'TButton' -and $_.Text -eq '&OK' -and $_.Parent -eq $setup.H } | Select-Object -First 1
Log "inner OK: $innerOk"; Log "outer OK: $outerOk"
if (-not $innerOk -or -not $outerOk) { Log 'FATAL: OK buttons not found'; Shot 'buttons'; $dbg.Stop(); exit 4 }
[Win]::BtnClick($innerOk.H)
$xdb = Join-Path $ProgDir "data\$GameName.xdb"
$ok = Wait-Until { Test-Path $xdb } 20 $p.Id 'inner-ok'
Log "data\$GameName.xdb created: $ok"
Start-Sleep -Seconds 1
Shot 'after-inner-ok'

if ($Variant -eq 'program') {
  try {
    $cb = $null
    $offs = @(11, 37, 24, 50)
    for ($try = 1; $try -le 4 -and -not $cb; $try++) {
      $pc = [Win]::Children($setup.H) | Where-Object { $_.Cls -eq 'TPageControl' } | Select-Object -First 1
      Log "try $try : page control rect ($($pc.L),$($pc.T),$($pc.R),$($pc.B))"
      [void][Win]::SetForegroundWindow([IntPtr]$setup.H)
      [Win]::Click($pc.L + 71, $pc.T + $offs[$try - 1])          # the "Program" tab header; its offset below the control top varies with the form state
      Start-Sleep -Milliseconds 1200
      $cb = [Win]::Children($setup.H) | Where-Object { $_.Cls -eq 'TCheckBox' -and $_.Text -like 'Broadcast*' -and $_.Vis } | Select-Object -First 1
    }
    Shot 'program-tab'
    $kids = [Win]::Children($setup.H)
    if ($cb) {
      Log 'Program tab is showing'
      [Win]::BtnClick($cb.H); Log "toggled checkbox '$($cb.Text)'"; Start-Sleep -Milliseconds 500
      $pe = $kids | Where-Object { $_.Cls -eq 'TEdit' -and $_.Vis } | Sort-Object { $_.T }
      foreach ($e in $pe) { Log "program-tab edit: $e" }
      [Win]::SetText($pe[0].H, '#'); [Win]::SetText($pe[1].H, '30'); Start-Sleep -Milliseconds 500
      Log 'set MenuKey=# and MaxBubbleSize=30'
      $script:menuKey = '#'
      Shot 'program-tab-toggled'
    } else { Log 'Program tab did NOT open (click missed)' }
  } catch { Log "program tab step failed: $_" }
}

Dump-Windows 'before-outer-ok' $p.Id
[Win]::BtnClick($outerOk.H)
$ok = Wait-Until { Test-Listening $ListenPort } 40 $p.Id 'outer-ok'
Log "listening on $ListenPort after outer OK: $ok"
Start-Sleep -Seconds 2
Shot 'after-outer-ok'
Dump-Windows 'running' $p.Id
List-Files $ProgDir 'after-setup'
Get-ChildItem $ProgDir -Filter '*.dat' | ForEach-Object { Log "after Setup-OK: $($_.Name) $($_.Length) bytes (Setup OK calls SaveStateValues)" }
if (-not (Get-ChildItem $ProgDir -Filter '*.dat')) { Log 'after Setup OK: NO .dat file exists' }
Copy-Item -Path (Join-Path $ProgDir '*.dat') -Destination (Join-Path $script:OutDir 'after-setup-ok') -ErrorAction SilentlyContinue -Force
if (Test-Path (Join-Path $ProgDir 'TWX2401.dat')) { New-Item -ItemType Directory -Force (Join-Path $script:OutDir 'after-setup-ok') | Out-Null; Copy-Item (Join-Path $ProgDir '*.dat') (Join-Path $script:OutDir 'after-setup-ok') -Force }

if (-not $ok) { Log 'listener never came up; trying exit anyway' }
[void](Invoke-Telnet $ListenPort @() 'banner1' 1500)
Start-Sleep -Seconds 1
$exited1 = Stop-Twx $p 'gen1'
if (-not $exited1) { Log 'forcing kill (LAST RESORT, after clean exit failed)'; Stop-Process -Id $p.Id -Force; Start-Sleep 2 }
Save-EventLog 'gen1' $t1
List-Files $ProgDir 'after-exit1'
$dats = Get-ChildItem $ProgDir -Filter '*.dat'
if ($dats) { foreach ($d in $dats) { Log "AFTER EXIT 1: $($d.Name) $($d.Length) bytes $($d.LastWriteTime)" } } else { Log 'AFTER EXIT 1: NO .dat FILE WRITTEN' }
$gen1 = Join-Path $script:OutDir 'gen1'; New-Item -ItemType Directory -Force $gen1 | Out-Null
Copy-Item (Join-Path $ProgDir '*.dat') $gen1 -ErrorAction SilentlyContinue
Copy-Item (Join-Path $ProgDir 'twxp.cfg') $gen1 -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- generation 2 (reload proof)
Log '---- generation 2: restart with whatever generation 1 left behind'
$t2 = Get-Date
$p2 = Start-Twx @()
Start-Sleep -Seconds 3
Shot 'gen2-launch+3s'
$listening = Wait-Until { Test-Listening $ListenPort } 40 $p2.Id 'gen2-start'
$setup2 = Find-Win $p2.Id 'TfrmSetup'
Log "gen2: listening on $ListenPort = $listening ; Setup form visible = $([bool]$setup2)"
Start-Sleep -Seconds 2
Shot 'gen2-running'
Dump-Windows 'gen2-running' $p2.Id
if ($listening) {
  $b2 = Invoke-Telnet $ListenPort @() 'banner2' 1500
  $m = [regex]::Match($b2, 'Press \x1b\[33;1m(.)')
  Log "gen2 banner terminal-menu key = '$($m.Groups[1].Value)' (expected '$($script:menuKey)')"
}
if ($setup2 -and -not $listening) { Log 'gen2: Setup form came up -> settings NOT restored'; }
if (-not $setup2 -and $listening) {
  # prove which values were restored: open Setup? (not needed) -- just record
  Log 'gen2: came up listening without a Setup form -> settings WERE restored'
}
$exited2 = Stop-Twx $p2 'gen2'
if (-not $exited2) { Log 'forcing kill gen2'; Stop-Process -Id $p2.Id -Force; Start-Sleep 2 }
Save-EventLog 'gen2' $t2
List-Files $ProgDir 'after-exit2'
$gen2 = Join-Path $script:OutDir 'gen2'; New-Item -ItemType Directory -Force $gen2 | Out-Null
Copy-Item (Join-Path $ProgDir '*.dat') $gen2 -ErrorAction SilentlyContinue
Copy-Item (Join-Path $ProgDir 'twxp.cfg') $gen2 -ErrorAction SilentlyContinue
foreach ($d in (Get-ChildItem $gen1, $gen2 -Filter '*.dat' -ErrorAction SilentlyContinue)) { Log ("{0} {1} sha256={2}" -f $d.FullName.Substring($script:OutDir.Length), $d.Length, (Get-FileHash $d.FullName -Algorithm SHA256).Hash) }
Start-Sleep -Seconds 1
$dbg.Stop()
Log 'done'
