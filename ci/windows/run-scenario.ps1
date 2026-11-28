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
$menuKey = if ($Variant -eq 'program') {
  try {
    $pc = [Win]::Children($setup.H) | Where-Object { $_.Cls -eq 'TPageControl' } | Select-Object -First 1
    [void][Win]::SetForegroundWindow([IntPtr]$setup.H)
    [Win]::Click($pc.L + 71, $pc.T + 37)          # the "Program" tab header
    Start-Sleep -Seconds 1
    Shot 'program-tab'
    $kids = [Win]::Children($setup.H)
    $cb = $kids | Where-Object { $_.Cls -eq 'TCheckBox' -and $_.Text -like 'Broadcast*' -and $_.Vis } | Select-Object -First 1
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
