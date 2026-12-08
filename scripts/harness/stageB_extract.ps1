# stageB_extract.ps1 - extract the Stage B payload from the 1909 donor WIM into an overlay-shaped
# tree that BOTH scripts\stageb\apply_stageb.ps1 (-PayloadDir) and cycle.ps1 (-OverlayFrom) accept.
#
# Layout produced:
#   work\assets\stageB\payload\Windows\System32\icsvc.dll
#   work\assets\stageB\payload\Windows\System32\vmictimeprovider.dll
#   work\assets\stageB\payload\Windows\System32\zh-CN\vmictimeprovider.dll.mui   (if present)
#   work\assets\stageB\payload\Windows\System32\vmbuspipe.dll                    (only if hash differs)
#   work\assets\stageB\payload\Windows\System32\CatRoot\{F750E6C3-...}\*.cat     (covering catalogs)
#   work\assets\stageB\manifest.json
#
# 'Windows\...' paths map verbatim in cycle.ps1's overlay, so no second copy is needed.
[CmdletBinding()]
param(
    [string]$DonorWim,
    [int]$DonorIndex = 2,
    [string]$LiteWim,
    [int]$LiteIndex = 1,
    [string]$DestDir,
    [string]$DonorMount,
    [string]$LiteMount
)
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
function ResolveP([string]$p, [string]$def) {
    if ([string]::IsNullOrWhiteSpace($p)) { $p = $def }
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $root $p }
    return [IO.Path]::GetFullPath($p)
}
$DonorWim = ResolveP $DonorWim 'work\donor_install.wim'
$LiteWim = ResolveP $LiteWim 'work\install.wim'
$DestDir = ResolveP $DestDir 'work\assets\stageB\payload'
$DonorMount = ResolveP $DonorMount 'work\mount_donor_sb'
$LiteMount = ResolveP $LiteMount 'work\mount_lite_sb'
$outDir = Join-Path $root 'work\harness'
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$logPath = Join-Path $outDir 'stageB_extract.log'
$manifestPath = Join-Path $root 'work\assets\stageB\manifest.json'
$catJson = Join-Path $root 'work\assets\stageB\cat_match.json'
$matcher = Join-Path $PSScriptRoot 'cat_matcher.py'
$python = 'D:\Software\Python\python.exe'
function Log($m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 }
function Sha([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
function Sz([string]$p) { if (Test-Path -LiteralPath $p) { (Get-Item -LiteralPath $p).Length } else { 0 } }
"=== stageB extract $(Get-Date -Format s) ===" | Out-File $logPath -Encoding UTF8
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
Log "elevated=$admin donor=$DonorWim dest=$DestDir"
if (-not $admin) { Log 'FATAL not elevated'; exit 2 }

$manifest = [ordered]@{
    created_at = (Get-Date).ToString('s')
    donor = [ordered]@{ wim = $DonorWim; index = $DonorIndex; sha256 = (Sha $DonorWim) }
    lite = [ordered]@{ wim = $LiteWim; index = $LiteIndex; sha256 = (Sha $LiteWim) }
    files = @(); cats = @(); inf = $null; vmbuspipe = $null; notes = @()
}
$ok = $false
try {
    # clean stale mounts
    foreach ($m in @($DonorMount, $LiteMount)) {
        if (Test-Path -LiteralPath (Join-Path $m 'Windows')) {
            Log "discarding stale mount $m"
            & dism /English /Unmount-Image "/MountDir:$m" /Discard 2>&1 | Out-File $logPath -Append -Encoding utf8
        }
        if (-not (Test-Path -LiteralPath $m)) { New-Item -ItemType Directory -Path $m -Force | Out-Null }
    }
    & dism /English /Mount-Image "/ImageFile:$DonorWim" "/Index:$DonorIndex" "/MountDir:$DonorMount" /ReadOnly 2>&1 | Out-File $logPath -Append -Encoding utf8
    if ($LASTEXITCODE -ne 0) { throw "donor mount failed exit=$LASTEXITCODE" }
    Log 'donor mounted read-only'
    & dism /English /Mount-Image "/ImageFile:$LiteWim" "/Index:$LiteIndex" "/MountDir:$LiteMount" /ReadOnly 2>&1 | Out-File $logPath -Append -Encoding utf8
    $liteMounted = ($LASTEXITCODE -eq 0)
    Log "lite mounted read-only=$liteMounted"

    $donorWin = Join-Path $DonorMount 'Windows'
    $liteWin = Join-Path $LiteMount 'Windows'
    $destWin = Join-Path $DestDir 'Windows'
    $catGuid = '{F750E6C3-38EE-11D1-85E5-00C04FC295EE}'

    # ---- 1. user-mode DLLs
    foreach ($rel in @('System32\icsvc.dll', 'System32\vmictimeprovider.dll', 'System32\zh-CN\vmictimeprovider.dll.mui')) {
        $src = Join-Path $donorWin $rel
        $entry = [ordered]@{ target = "Windows\$rel"; source = "donor:$rel"; exists = (Test-Path -LiteralPath $src); size = 0; sha256 = $null; copied = $false; lite_sha256 = $null; lite_present = $false }
        if ($entry.exists) {
            $entry.size = Sz $src
            $entry.sha256 = Sha $src
            $dst = Join-Path $destWin $rel
            $dstDir = Split-Path $dst -Parent
            if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
            [IO.File]::Copy($src, $dst, $true)
            $entry.copied = ((Sha $dst) -eq $entry.sha256)
            if ($liteMounted) {
                $lp = Join-Path $liteWin $rel
                $entry.lite_present = (Test-Path -LiteralPath $lp)
                if ($entry.lite_present) { $entry.lite_sha256 = Sha $lp }
            }
            Log ("{0}: size={1} sha={2} copied={3} lite_present={4} lite_same={5}" -f $rel, $entry.size, $entry.sha256.Substring(0, 12), $entry.copied, $entry.lite_present, ($entry.lite_sha256 -eq $entry.sha256))
        } else { Log "$rel : SOURCE MISSING" }
        $manifest.files += $entry
    }

    # ---- 2. vmbuspipe.dll: only when the hash really differs from the Lite copy
    $vpRel = 'System32\vmbuspipe.dll'
    $vpDonor = Join-Path $donorWin $vpRel
    $vpLite = Join-Path $liteWin $vpRel
    $dHash = Sha $vpDonor
    $lHash = Sha $vpLite
    $vpEntry = [ordered]@{ target = "Windows\$vpRel"; donor_sha256 = $dHash; lite_sha256 = $lHash; differs = ($dHash -ne $lHash); copied = $false; size = (Sz $vpDonor) }
    if ($vpEntry.differs -and $dHash) {
        $dst = Join-Path $destWin $vpRel
        if (-not (Test-Path -LiteralPath (Split-Path $dst -Parent))) { New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null }
        [IO.File]::Copy($vpDonor, $dst, $true)
        $vpEntry.copied = ((Sha $dst) -eq $dHash)
        Log "vmbuspipe.dll differs -> copied=$($vpEntry.copied)"
    } else {
        Log "vmbuspipe.dll identical (or donor missing) -> not copied (donor=$dHash lite=$lHash)"
    }
    $manifest.vmbuspipe = $vpEntry

    # ---- 3. INF inventory (device INFs are already in Lite per the project's phase-0 notes)
    $donorInf = @(Get-ChildItem (Join-Path $donorWin 'INF') -Filter 'wvmic*.inf' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    $liteInf = @(Get-ChildItem (Join-Path $liteWin 'INF') -Filter 'wvmic*.inf' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    $manifest.inf = [ordered]@{
        donor = $donorInf
        lite = $liteInf
        lite_missing = @($donorInf | Where-Object { $liteInf -notcontains $_ })
    }
    Log "INF: donor=$($donorInf.Count) lite=$($liteInf.Count) lite_missing=$($manifest.inf.lite_missing.Count)"

    # ---- 4. catalogs covering the DLLs (Authenticode digest search over donor CatRoot)
    $dlls = @('System32\icsvc.dll', 'System32\vmictimeprovider.dll')
    $filesArg = ($dlls -join ',')
    Log "catalog scan: $($matcher) over $donorWin"
    $catOut = & $python $matcher --windows $donorWin --out $catJson --files $filesArg 2>&1
    foreach ($l in $catOut) { Log "  cat_match| $l" }
    $catRes = $null
    if (Test-Path -LiteralPath $catJson) { $catRes = Get-Content -LiteralPath $catJson -Raw | ConvertFrom-Json }
    $catNames = @()
    if ($catRes) {
        foreach ($e in $catRes.files) { foreach ($c in $e.cats) { if ($catNames -notcontains $c) { $catNames += $c } } }
    }
    Log "covering catalogs: $($catNames.Count) -> $($catNames -join ',')"
    $catSrcDir = Join-Path $donorWin "System32\CatRoot\$catGuid"
    $catDstDir = Join-Path $destWin "System32\CatRoot\$catGuid"
    if (-not (Test-Path -LiteralPath $catDstDir)) { New-Item -ItemType Directory -Path $catDstDir -Force | Out-Null }
    foreach ($c in $catNames) {
        $src = Join-Path $catSrcDir $c
        if (-not (Test-Path -LiteralPath $src)) { Log "WARN catalog not found: $c"; continue }
        $dst = Join-Path $catDstDir $c
        [IO.File]::Copy($src, $dst, $true)
        $h = Sha $dst
        $same = ($h -eq (Sha $src))
        $manifest.cats += [ordered]@{ name = $c; size = (Sz $dst); sha256 = $h; copied = $same; target = "Windows\System32\CatRoot\$catGuid\$c" }
        Log "cat $c size=$(Sz $dst) copied=$same"
    }

    $manifest.notes += "apply_stageb.ps1 -PayloadDir <this dir> expects the Windows\ prefixed layout produced here"
    $manifest.notes += "cycle.ps1 -OverlayFrom <this dir> maps Windows\... verbatim, so the same tree works for both"
    $ok = $true
} catch {
    Log "FATAL: $($_.Exception.Message)"
} finally {
    foreach ($m in @($DonorMount, $LiteMount)) {
        if (Test-Path -LiteralPath (Join-Path $m 'Windows')) {
            & dism /English /Unmount-Image "/MountDir:$m" /Discard 2>&1 | Out-File $logPath -Append -Encoding utf8
            Log "unmounted $m exit=$LASTEXITCODE"
        }
    }
}
[IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
Log "manifest -> $manifestPath"
Log "=== stageB extract done ok=$ok ==="
if ($ok) { exit 0 } else { exit 3 }