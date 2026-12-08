# verify_sealed_wim.ps1 - read-only proof that the Stage A seal landed in work\install.wim.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\DSHUReverse\IsoMaker'
$wim = Join-Path $root 'work\install.wim'
$mount = Join-Path $root 'work\mount_verify'
$log = Join-Path $root 'work\harness\stageA_seal_verify.log'
$rep = Join-Path $root 'work\harness\stageA_seal_verify.json'
function Log($m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Add-Content -LiteralPath $log -Value $line -Encoding UTF8 }
function Sha([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
"=== verify sealed wim $(Get-Date -Format s) ===" | Out-File $log -Encoding UTF8

$targets = [ordered]@{
    'Windows\System32\drivers\winhv.sys'    = '215177c0a878272e8860c8b143da1f6c9ffdfd7111002b4a9f90ca60d09947f4'
    'Windows\System32\drivers\vmbkmcl.sys'  = 'e99d371113e2e2fc00e4acc806335796d45ed26b18ac1f29ccfe64df02843a95'
    'Windows\System32\drivers\hvsocket.sys' = 'd79367f359e2e93fcc9c789956209e3c50adbc5ffa3eab4869c4a88861ba65ab'
    'Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}\HyperV-HvSocket-Package~31bf3856ad364e35~amd64~~10.0.18362.1.cat' = '7773b33eefd907c2'
}
$res = [ordered]@{ wim = [ordered]@{ path = $wim; size = (Get-Item -LiteralPath $wim).Length; sha256 = (Sha $wim) }; files = @(); all_ok = $false; mounted = $false }
Log "wim size=$($res.wim.size) sha256=$($res.wim.sha256)"

if (Test-Path -LiteralPath (Join-Path $mount 'Windows')) { & dism /English /Unmount-Image "/MountDir:$mount" /Discard 2>&1 | Out-File $log -Append -Encoding utf8 }
if (-not (Test-Path -LiteralPath $mount)) { New-Item -ItemType Directory -Path $mount -Force | Out-Null }
& dism /English /Mount-Image "/ImageFile:$wim" /Index:1 "/MountDir:$mount" /ReadOnly 2>&1 | Out-File $log -Append -Encoding utf8
if ($LASTEXITCODE -ne 0) { Log "FATAL read-only mount failed exit=$LASTEXITCODE" } else {
    $res.mounted = $true
    Log 'mounted read-only'
    foreach ($rel in $targets.Keys) {
        $p = Join-Path $mount $rel
        $ex = Test-Path -LiteralPath $p
        $h = if ($ex) { Sha $p } else { $null }
        $exp = $targets[$rel]
        if ($exp.Length -ge 64) { $ok = $ex -and ($h -eq $exp) }
        else { $ok = $ex -and $h -and $h.StartsWith($exp) }
        $row = [ordered]@{ path = $rel; exists = $ex; size = if ($ex) { (Get-Item -LiteralPath $p).Length } else { 0 }; sha256 = $h; ok = [bool]$ok }
        $res.files += $row
        Log ("{0} exists={1} size={2} sha={3} ok={4}" -f (Split-Path $rel -Leaf), $ex, $row.size, ($(if ($h) { $h.Substring(0, 16) } else { '-' })), $ok)
    }
    & dism /English /Unmount-Image "/MountDir:$mount" /Discard 2>&1 | Out-File $log -Append -Encoding utf8
    Log "unmount exit=$LASTEXITCODE"
}
$res.all_ok = (@($res.files | Where-Object { -not $_.ok })).Count -eq 0 -and $res.files.Count -eq $targets.Count
Log "ALL_OK=$($res.all_ok)"
[IO.File]::WriteAllText($rep, ($res | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
Log "report -> $rep"
if ($res.all_ok) { exit 0 } else { exit 3 }