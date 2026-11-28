param([Parameter(Mandatory)][string]$Msi, [Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][string]$Md5)
$ErrorActionPreference = 'Stop'
$msi = (Resolve-Path $Msi).Path
New-Item -ItemType Directory -Force $Target | Out-Null
$tgt = (Resolve-Path $Target).Path
$p = Start-Process msiexec.exe -ArgumentList @('/a', "`"$msi`"", '/qn', "TARGETDIR=`"$tgt`"", '/l*v', "`"$tgt\..\msiexec-admin.log`"") -Wait -PassThru
"msiexec /a exit code $($p.ExitCode)"
$exe = Get-ChildItem $tgt -Recurse -Filter twxp.exe | Select-Object -First 1
if (-not $exe) { throw 'twxp.exe not found after administrative extraction' }
$dir = $exe.DirectoryName
Get-ChildItem $dir | Format-Table Name, Length -AutoSize | Out-String | Write-Host
$sum = (Get-FileHash $exe.FullName -Algorithm MD5).Hash.ToLower()
"twxp.exe md5 $sum (expected $Md5)"
if ($sum -ne $Md5) { throw 'MD5 mismatch' }
foreach ($f in 'twxc.exe') { if (-not (Test-Path (Join-Path $dir $f))) { throw "$f missing" } }
if ($env:GITHUB_OUTPUT) { "progdir=$dir" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8 }
