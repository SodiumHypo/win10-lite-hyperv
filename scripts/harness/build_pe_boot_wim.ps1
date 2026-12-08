# build_pe_boot_wim.ps1 - inject the PE auto-install payload into boot.wim WITHOUT re-encapsulating.
#
# Two hard lessons baked in:
#  1. /Export-Image (also /Capture-Image, /Optimize, /Compress:recovery) re-encapsulates the WIM
#     and dropped Index 2 -> bootmgr failed with 0xc0000225 on \windows\system32\boot\winload.exe.
#  2. The media BCD's ramdisk device resolves to the "Windows Setup" image (Index 2): injecting
#     only Index 1 still booted setup.exe. So inject EVERY index and let whichever the loader
#     picks run our script.
#
# Method: copy -> for each index: mount RW, inject, hash-verify, /Unmount-Wim /Commit (in place).
[CmdletBinding()]
param(
    [int[]]$Indexes = @(1, 2)
)
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\DSHUReverse\IsoMaker'
$srcWim = Join-Path $root 'work\iso_build\stage\sources\boot.wim'
$outWim = Join-Path $root 'work\finish\boot_isomaker.wim'
$payload = @(
    (Join-Path $root 'work\finish\pe\winpeshl.ini'),
    (Join-Path $root 'work\finish\pe\isomaker_install.cmd')
)
$mountDir = Join-Path $root 'work\mount_pe'
$outDir = Join-Path $root 'work\harness'
$log = Join-Path $outDir 'pe_boot_wim3.log'
$rep = Join-Path $outDir 'pe_boot_wim3.json'
function Log($m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Add-Content -LiteralPath $log -Value $line -Encoding UTF8 }
function Sha([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
function WimIndexes([string]$p) {
    $o = & dism /English /Get-WimInfo "/WimFile:$p" 2>&1
    return @($o | Where-Object { $_ -match '^\s*Index\s*:\s*\d+' } | ForEach-Object { [int](($_ -split ':')[1].Trim()) })
}

"=== build pe boot wim (multi-index, in place) $(Get-Date -Format s) ===" | Out-File $log -Encoding UTF8
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
Log "elevated=$admin indexes=$($Indexes -join ',') src=$srcWim"
if (-not $admin) { Log 'FATAL not elevated'; exit 2 }
if (-not (Test-Path -LiteralPath $srcWim)) { Log 'FATAL source boot.wim missing'; exit 2 }
foreach ($p in $payload) { if (-not (Test-Path -LiteralPath $p)) { Log "FATAL payload missing: $p"; exit 2 } }

$report = [ordered]@{
    started_at = (Get-Date).ToString('s'); method = 'copy + mount each index + commit in place (no export)'
    source = $null; output = $null; per_index = @(); verified = $false
}
$srcIndexes = @(WimIndexes $srcWim)
$report.source = [ordered]@{ path = $srcWim; size = (Get-Item -LiteralPath $srcWim).Length; sha256 = (Sha $srcWim); indexes = $srcIndexes }
Log "source indexes=$($srcIndexes -join ',') size=$($report.source.size) sha=$($report.source.sha256)"

if (Test-Path -LiteralPath $outWim) { Remove-Item -LiteralPath $outWim -Force -ErrorAction SilentlyContinue }
Copy-Item -LiteralPath $srcWim -Destination $outWim -Force -ErrorAction Stop
Log "copied -> $outWim (indexes now $((@(WimIndexes $outWim)) -join ','))"

if (Test-Path -LiteralPath (Join-Path $mountDir 'Windows')) { & dism /English /Unmount-Wim "/MountDir:$mountDir" /Discard 2>&1 | Out-File $log -Append -Encoding utf8 }
if (-not (Test-Path -LiteralPath $mountDir)) { New-Item -ItemType Directory -Path $mountDir -Force | Out-Null }

$allOk = $true
foreach ($idx in $Indexes) {
    $row = [ordered]@{ index = $idx; injected = @(); mounted = $false; error = $null }
    try {
        & dism /English /Mount-Wim "/WimFile:$outWim" "/Index:$idx" "/MountDir:$mountDir" 2>&1 | Out-File $log -Append -Encoding utf8
        if ($LASTEXITCODE -ne 0) { throw "mount failed exit=$LASTEXITCODE" }
        $row.mounted = $true
        $sys32 = Join-Path $mountDir 'Windows\System32'
        if (-not (Test-Path -LiteralPath $sys32)) { throw 'no Windows\System32 in image' }
        foreach ($p in $payload) {
            $leaf = Split-Path $p -Leaf
            $dst = Join-Path $sys32 $leaf
            $it = Get-Item -LiteralPath $dst -ErrorAction SilentlyContinue
            if ($it -and $it.IsReadOnly) { $it.IsReadOnly = $false }
            [IO.File]::Copy($p, $dst, $true)
            $srcHash = Sha $p; $dstHash = Sha $dst
            $ok = ($srcHash -eq $dstHash)
            $row.injected += [ordered]@{ name = $leaf; size = (Get-Item -LiteralPath $dst).Length; ok = $ok }
            Log "index $idx inject $leaf : match=$ok"
            if (-not $ok) { throw "readback mismatch $leaf in index $idx" }
        }
        & dism /English /Unmount-Wim "/MountDir:$mountDir" /Commit 2>&1 | Out-File $log -Append -Encoding utf8
        if ($LASTEXITCODE -ne 0) { throw "commit failed exit=$LASTEXITCODE" }
        Log "index $idx committed"
    } catch {
        $row.error = $_.Exception.Message
        $allOk = $false
        Log "index $idx FATAL: $($row.error)"
        if (Test-Path -LiteralPath (Join-Path $mountDir 'Windows')) { & dism /English /Unmount-Wim "/MountDir:$mountDir" /Discard 2>&1 | Out-File $log -Append -Encoding utf8 }
    }
    $report.per_index += $row
}

$report.output = [ordered]@{
    path = $outWim; size = (Get-Item -LiteralPath $outWim).Length; sha256 = (Sha $outWim)
    indexes = @(WimIndexes $outWim)
}
Log "output indexes=$($report.output.indexes -join ',') size=$($report.output.size) sha=$($report.output.sha256)"

# verify each index read-only
foreach ($idx in $report.output.indexes) {
    & dism /English /Mount-Wim "/WimFile:$outWim" "/Index:$idx" "/MountDir:$mountDir" /ReadOnly 2>&1 | Out-File $log -Append -Encoding utf8
    if ($LASTEXITCODE -ne 0) { $allOk = $false; Log "verify index $idx mount failed"; continue }
    foreach ($p in $payload) {
        $leaf = Split-Path $p -Leaf
        $dst = Join-Path $mountDir "Windows\System32\$leaf"
        $ex = Test-Path -LiteralPath $dst
        $m = ($ex -and ((Sha $dst) -eq (Sha $p)))
        if (-not $m) { $allOk = $false }
        Log "verify index $idx $leaf : exists=$ex hash_match=$m"
    }
    & dism /English /Unmount-Wim "/MountDir:$mountDir" /Discard 2>&1 | Out-File $log -Append -Encoding utf8
}
$report.verified = ($allOk -and $report.output.indexes.Count -ge 2 -and $report.output.size -gt 500MB)
$report.finished_at = (Get-Date).ToString('s')
[IO.File]::WriteAllText($rep, ($report | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
Log "report -> $rep verified=$($report.verified)"
Log "=== done verified=$($report.verified) ==="
if ($report.verified) { exit 0 } else { exit 3 }