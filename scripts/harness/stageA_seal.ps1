# stageA_seal.ps1 - seal an overlay tree into work\install.wim (DISM mount -> copy -> hash-verify -> commit).
# Elevated. Idempotent-ish: files identical to the target are reported, not rewritten.
# Writes work\harness\stageA_seal.json (before/after WIM hash+size, per-file old/new hashes, file deltas).
#
# Usage (elevated, normally launched by scripts\harness\seal_and_verify.ps1):
#   powershell -File scripts\harness\stageA_seal.ps1 [-OverlayRoot work\overlay\stageA] [-WimPath work\install.wim]
[CmdletBinding()]
param(
    [string]$WimPath,
    [int]$WimIndex = 1,
    [string]$OverlayRoot,
    [string]$BackupPath,
    [string]$MountDir,
    [bool]$MakeBackup = $true
)
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Resolve-Full([string]$p, [string]$def) {
    if ([string]::IsNullOrWhiteSpace($p)) { $p = $def }
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $root $p }
    return [IO.Path]::GetFullPath($p)
}
$WimPath = Resolve-Full $WimPath 'work\install.wim'
$OverlayRoot = Resolve-Full $OverlayRoot 'work\overlay\stageA'
$BackupPath = Resolve-Full $BackupPath 'work\install_preStageA.wim'
$MountDir = Resolve-Full $MountDir 'work\mount_seal'

$outDir = Join-Path $root 'work\harness'
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$logPath = Join-Path $outDir 'stageA_seal.log'
$reportPath = Join-Path $outDir 'stageA_seal.json'
function Log($m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 }
function Sha([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
function Sz([string]$p) { if (Test-Path -LiteralPath $p) { (Get-Item -LiteralPath $p).Length } else { 0 } }
function Write-Json([string]$p, $o) { [IO.File]::WriteAllText($p, ($o | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false))) }

$report = [ordered]@{
    started_at = (Get-Date).ToString('s'); wim = $null; overlay_root = $OverlayRoot; backup = $null
    files = @(); skipped_identical = @(); errors = @(); counts = $null; delta = $null; committed = $false
}
Log "=== stageA seal $(Get-Date -Format s) ==="
Log 'step:A header written'
Log "wim=$WimPath overlay=$OverlayRoot mount=$MountDir"
Log 'step:B paths resolved'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
Log "elevated=$admin"
if (-not $admin) { Log 'FATAL not elevated'; Write-Json $reportPath $report; exit 2 }
if (-not (Test-Path -LiteralPath $WimPath)) { Log "FATAL wim missing"; Write-Json $reportPath $report; exit 2 }
if (-not (Test-Path -LiteralPath $OverlayRoot)) { Log "FATAL overlay missing"; Write-Json $reportPath $report; exit 2 }
Log 'step:C preconditions ok'

# mapping identical to cycle.ps1 -OverlayFrom
function Map-Path([string]$rel) {
    if ($rel -match '^System32\\drivers\\(.+)$') { return "Windows\System32\drivers\$($Matches[1])" }
    if ($rel -match '^System32\\CodeIntegrity\\(.+)$') { return "Windows\System32\CodeIntegrity\$($Matches[1])" }
    if ($rel -match '^System32\\(.+)$') { return "Windows\System32\$($Matches[1])" }
    if ($rel -match '^INF\\([^\\]+\.inf)$') { return "Windows\INF\$($Matches[1])" }
    if ($rel -match '^CatRoot\\([^\\]+\.cat)$') { return "Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}\$($Matches[1])" }
    if ($rel -match '^Windows\\(.+)$') { return $rel }
    return $null
}

$wimBefore = [ordered]@{ path = $WimPath; size = (Sz $WimPath); sha256 = (Sha $WimPath) }
Log 'step:D wim hashed'
$report.wim = [ordered]@{ before = $wimBefore }
Log "wim before: size=$($wimBefore.size) sha256=$($wimBefore.sha256)"

# ---------------- backup
if ($MakeBackup) {
    if (Test-Path -LiteralPath $BackupPath) {
        Log "backup already exists: $BackupPath (kept)"
    } else {
        Log "copying WIM backup -> $BackupPath"
        Copy-Item -LiteralPath $WimPath -Destination $BackupPath -Force -ErrorAction Stop
        Log "backup size=$(Sz $BackupPath) sha256=$(Sha $BackupPath)"
    }
    $report.backup = [ordered]@{ path = $BackupPath; exists = (Test-Path -LiteralPath $BackupPath); size = (Sz $BackupPath); sha256 = (Sha $BackupPath) }
}

# ---------------- clear stale mount state
$mounted = & dism /English /Get-MountedWimInfo 2>&1
foreach ($l in $mounted) { if ($l -match 'Mount Dir') { Log "existing mount info: $l" } }
if (Test-Path -LiteralPath $MountDir) {
    $probe = Join-Path $MountDir 'Windows'
    if (Test-Path -LiteralPath $probe) {
        Log "mount dir looks mounted -> discarding stale mount"
        & dism /English /Unmount-Image "/MountDir:$MountDir" /Discard 2>&1 | Out-File $logPath -Append -Encoding utf8
        Start-Sleep -Seconds 2
    }
} else { New-Item -ItemType Directory -Path $MountDir -Force | Out-Null }

$exitOk = $false
try {
    Log "DISM /Mount-Image /Index:$WimIndex -> $MountDir (RW)"
    $m = & dism /English /Mount-Image "/ImageFile:$WimPath" "/Index:$WimIndex" "/MountDir:$MountDir" 2>&1
    foreach ($l in $m) { Log "  dism| $l" }
    if ($LASTEXITCODE -ne 0) { throw "mount failed exit=$LASTEXITCODE" }

    # ---------------- before counts
    $filesBefore = @(Get-ChildItem -LiteralPath $MountDir -Recurse -File -Force -ErrorAction SilentlyContinue)
    $dirsBefore = @(Get-ChildItem -LiteralPath $MountDir -Recurse -Directory -Force -ErrorAction SilentlyContinue)
    $bytesBefore = ($filesBefore | Measure-Object -Property Length -Sum).Sum
    Log "image before: files=$($filesBefore.Count) dirs=$($dirsBefore.Count) bytes=$bytesBefore"

    # ---------------- copy + verify
    $srcRoot = (Resolve-Path -LiteralPath $OverlayRoot).Path.TrimEnd('\')
    foreach ($sf in @(Get-ChildItem -LiteralPath $srcRoot -Recurse -File -Force)) {
        $rel = $sf.FullName.Substring($srcRoot.Length).TrimStart('\')
        $mapped = Map-Path $rel
        $entry = [ordered]@{ source = $rel; target = $mapped; size = $sf.Length; src_sha256 = (Sha $sf.FullName); old_sha256 = $null; new_sha256 = $null; identical = $false; ok = $false; error = $null }
        if (-not $mapped) { $entry.error = 'unmapped'; $report.errors += $rel; Log "SKIP unmapped: $rel"; $report.files += $entry; continue }
        $dst = Join-Path $MountDir $mapped
        if (Test-Path -LiteralPath $dst) { $entry.old_sha256 = Sha $dst }
        if ($entry.old_sha256 -and $entry.old_sha256 -eq $entry.src_sha256) {
            $entry.identical = $true; $entry.ok = $true
            $report.skipped_identical += $mapped
            Log "IDENTICAL (already present, not rewritten): $mapped"
            $report.files += $entry
            continue
        }
        try {
            $dstDir = Split-Path $dst -Parent
            if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
            if (Test-Path -LiteralPath $dst) {
                $it = Get-Item -LiteralPath $dst -Force
                if ($it.IsReadOnly) { $it.IsReadOnly = $false }
            }
            [IO.File]::Copy($sf.FullName, $dst, $true)
            $entry.new_sha256 = Sha $dst
            if ($entry.new_sha256 -ne $entry.src_sha256) { $entry.error = 'readback_hash_mismatch' } else { $entry.ok = $true }
        } catch { $entry.error = $_.Exception.Message }
        if (-not $entry.ok) { $report.errors += $mapped; Log "ERR $mapped : $($entry.error)" } else { Log "OK  $mapped old=$(if($entry.old_sha256){$entry.old_sha256.Substring(0,12)}else{'(new)'}) new=$($entry.new_sha256.Substring(0,12))" }
        $report.files += $entry
    }

    # ---------------- after counts
    $filesAfter = @(Get-ChildItem -LiteralPath $MountDir -Recurse -File -Force -ErrorAction SilentlyContinue)
    $dirsAfter = @(Get-ChildItem -LiteralPath $MountDir -Recurse -Directory -Force -ErrorAction SilentlyContinue)
    $bytesAfter = ($filesAfter | Measure-Object -Property Length -Sum).Sum
    $report.counts = [ordered]@{
        files_before = $filesBefore.Count; files_after = $filesAfter.Count; files_delta = ($filesAfter.Count - $filesBefore.Count)
        dirs_before = $dirsBefore.Count; dirs_after = $dirsAfter.Count; dirs_delta = ($dirsAfter.Count - $dirsBefore.Count)
        bytes_before = $bytesBefore; bytes_after = $bytesAfter; bytes_delta = ($bytesAfter - $bytesBefore)
    }
    Log "image after: files=$($filesAfter.Count) dirs=$($dirsAfter.Count) bytes_delta=$($bytesAfter - $bytesBefore)"

    if ($report.errors.Count -gt 0) { throw "overlay had $($report.errors.Count) error(s); refusing to commit" }

    Log '--- Unmount-Image /Commit ---'
    $u = & dism /English /Unmount-Image "/MountDir:$MountDir" /Commit 2>&1
    foreach ($l in $u) { Log "  dism| $l" }
    if ($LASTEXITCODE -ne 0) { throw "commit failed exit=$LASTEXITCODE" }
    $report.committed = $true
    $exitOk = $true
} catch {
    Log "FATAL: $($_.Exception.Message)"
    if (Test-Path -LiteralPath (Join-Path $MountDir 'Windows')) {
        Log 'discarding mount (no commit)'
        & dism /English /Unmount-Image "/MountDir:$MountDir" /Discard 2>&1 | Out-File $logPath -Append -Encoding utf8
    }
    $report.committed = $false
}

$wimAfter = [ordered]@{ path = $WimPath; size = (Sz $WimPath); sha256 = (Sha $WimPath) }
$report.wim.after = $wimAfter
$report.delta = [ordered]@{ wim_size_delta = ($wimAfter.size - $wimBefore.size); wim_sha_changed = ($wimAfter.sha256 -ne $wimBefore.sha256) }
$report.finished_at = (Get-Date).ToString('s')
Write-Json $reportPath $report
Log "report -> $reportPath"
Log "wim after: size=$($wimAfter.size) delta=$($report.delta.wim_size_delta) sha256=$($wimAfter.sha256)"
Log "=== stageA seal done committed=$($report.committed) errors=$($report.errors.Count) identical_skipped=$($report.skipped_identical.Count) ==="
if ($exitOk) { exit 0 } else { exit 3 }