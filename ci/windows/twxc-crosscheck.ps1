# Compile every T1 corpus script with the ORIGINAL twxc.exe on native Windows and compare with fixtures/golden/t1.
param([Parameter(Mandatory)][string]$ProgDir, [Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path; $Repo = (Resolve-Path $Repo).Path
$twxc = Join-Path (Resolve-Path $ProgDir).Path 'twxc.exe'
$gold = Join-Path $Repo 'fixtures\golden\t1'
$rows = Import-Csv -Delimiter "`t" (Join-Path $gold 'MANIFEST.tsv')
"manifest rows: $($rows.Count); twxc: $twxc; md5 $((Get-FileHash $twxc -Algorithm MD5).Hash)" | Tee-Object -FilePath (Join-Path $Out 'summary.txt')
$overlays = @{ 'twxs27' = @(,@('SupG/SupGInclude', 'SupGInclude')); 'pro211-dist' = @(,@('Extras/XBotCmd.ts', 'XBotCmd.ts')) }
function PackRoot($pack) { if ($pack -eq 'source-twx27') { 'Source/TWX27/Scripts' } else { "corpus/scripts/$pack" } }
function Mask([byte[]]$b) { $c = $b.Clone(); foreach ($i in 11, 14, 15) { if ($c.Length -gt $i) { $c[$i] = 0 } }; ,$c }
$res = New-Object System.Collections.Generic.List[object]
foreach ($pack in ($rows | Select-Object -ExpandProperty pack -Unique)) {
  $stage = Join-Path $env:RUNNER_TEMP "stage-$pack"
  if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
  New-Item -ItemType Directory -Force "$stage\scripts" | Out-Null
  $root = Join-Path $Repo (PackRoot $pack)
  Copy-Item "$root\*" "$stage\scripts" -Recurse -Force
  foreach ($ov in $overlays[$pack]) {
    $src = Join-Path "$stage\scripts" $ov[0]
    if (Test-Path $src) { Copy-Item $src (Join-Path "$stage\scripts" $ov[1]) -Recurse -Force }
  }
  $prefix = ((PackRoot $pack) + '/')
  foreach ($r in ($rows | Where-Object { $_.pack -eq $pack })) {
    $rel = $r.source.Substring($prefix.Length)
    $arg = 'scripts\' + ($rel -replace '/', '\')
    $cts = Join-Path $stage ($arg.Split('.')[0] + '.cts')     # TWXC keeps everything before the FIRST '.'
    Remove-Item $cts -ErrorAction SilentlyContinue
    $so = Join-Path $env:RUNNER_TEMP 'twxc.out'
    $p = Start-Process $twxc -ArgumentList "`"$arg`"" -WorkingDirectory $stage -Wait -PassThru -NoNewWindow -RedirectStandardOutput $so -RedirectStandardError "$so.err"
    $outText = (Get-Content $so -Raw -ErrorAction SilentlyContinue)
    $produced = Test-Path $cts
    $goldFile = Join-Path $gold ("$pack\" + (($rel -replace '/', '\') -replace '\.[tT][sS]$', '.cts'))
    $status = ''; $detail = ''
    if ($r.result -eq 'ok') {
      if (-not $produced) { $status = 'MISMATCH-noOutput'; $detail = ($outText -replace "`r?`n", ' | ') }
      else {
        $b = [IO.File]::ReadAllBytes($cts)
        $sha = (Get-FileHash $cts -Algorithm SHA256).Hash.ToLower()
        if ($sha -eq $r.cts_sha256) { $status = 'EXACT' }
        else {
          $g = [IO.File]::ReadAllBytes($goldFile)
          $mb = Mask $b; $mg = Mask $g
          if ($mb.Length -eq $mg.Length -and [System.Linq.Enumerable]::SequenceEqual([byte[]]$mb, [byte[]]$mg)) { $status = 'MASKED-EQUAL'; $detail = "offs11/14/15 native=($($b[11]),$($b[14]),$($b[15])) wine=($($g[11]),$($g[14]),$($g[15]))" }
          else { $status = 'MISMATCH-bytes'; $detail = "len native=$($b.Length) wine=$($g.Length)" }
        }
      }
    } else {
      if ($produced) { $status = 'MISMATCH-shouldFail'; $detail = 'native produced a .cts, Wine rejected' }
      else {
        $errFile = Join-Path $gold ("$pack\" + (($rel -replace '/', '\') -replace '\.[tT][sS]$', '.err.txt'))
        $norm = { param($t) (($t -replace "`r", '') -replace 'Z:\\s\\', '' -replace '(?m)^Compiling script.*\n', '').Trim() }
        $a = & $norm $outText; $e = & $norm (Get-Content $errFile -Raw)
        if ($a -eq $e) { $status = 'FAIL-SAME-TEXT' } else { $status = 'FAIL-DIFF-TEXT'; $detail = "native: $($a -replace "`n", ' | ') // wine: $($e -replace "`n", ' | ')" }
      }
    }
    $res.Add([pscustomobject]@{ pack = $pack; source = $r.source; wine_result = $r.result; status = $status; detail = $detail })
    if ($produced -and $r.result -eq 'ok' -and $status -like 'MISMATCH*') {
      $dst = Join-Path $Out ("mismatch\$pack\" + ($rel -replace '/', '\') -replace '\.[tT][sS]$', '.cts'); New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null; Copy-Item $cts $dst
    }
  }
}
$res | Export-Csv -Delimiter "`t" -NoTypeInformation (Join-Path $Out 'compare.tsv')
$res | Group-Object pack, wine_result, status | Sort-Object Name | ForEach-Object { "{0,5}  {1}" -f $_.Count, $_.Name } | Tee-Object -FilePath (Join-Path $Out 'summary.txt') -Append
"TOTAL: $($res.Count); EXACT: $(@($res | ? status -eq 'EXACT').Count); MASKED-EQUAL: $(@($res | ? status -eq 'MASKED-EQUAL').Count); MISMATCH*: $(@($res | ? status -like 'MISMATCH*').Count)" | Tee-Object -FilePath (Join-Path $Out 'summary.txt') -Append
