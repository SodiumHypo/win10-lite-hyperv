# prepare_payload.ps1 -- copy the Stage B binaries out of a mounted donor image into the
# overlay-shaped payload tree that apply_stageb.ps1 expects, then optionally pin their
# hashes into the manifest.
#
# This script does NOT mount anything: it reads a directory that the deploy agent already
# has mounted (DISM mount dir, mounted VHDX volume, or an extracted donor tree).  The
# layout it writes is the same contract scripts\harness\cycle.ps1 -OverlayFrom uses, so the
# payload dir can double as an overlay source:
#
#   payload\Windows\System32\icsvc.dll
#   payload\Windows\System32\vmictimeprovider.dll
#   payload\Windows\System32\zh-CN\vmictimeprovider.dll.mui
#   payload\CatRoot\<covering catalogs, optional>
#
# Exit codes: 0 = payload complete, 2 = a required donor file is missing, 3 = bad input.

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$DonorMount,
    [string]$PayloadDir,
    [string]$Manifest,
    [switch]$PinManifest,
    [switch]$SkipMui
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'stageb_common.ps1')

$RepoRoot = Get-RepoRoot -ScriptRoot $PSScriptRoot
if (-not $Manifest) { $Manifest = Join-Path $RepoRoot 'work\assets\stageB\manifest.pending.json' }
if (-not $PayloadDir) { $PayloadDir = Join-Path $RepoRoot 'work\assets\stageB\payload' }

Write-Host ''
Write-Host ('=== prepare_payload  donor={0}' -f $DonorMount)

$donor = $DonorMount.TrimEnd('\')
if (-not (Test-Path -LiteralPath $donor)) {
    Write-Host ("FATAL: donor mount not readable: {0}" -f $donor)
    exit 3
}
if (-not (Test-Path -LiteralPath (Join-VolumePath $donor 'Windows\System32'))) {
    Write-Host ("FATAL: no Windows\System32 under {0} (is the donor image mounted?)" -f $donor)
    exit 3
}
if (-not (Test-Path -LiteralPath $Manifest)) {
    Write-Host ("FATAL: manifest missing: {0}" -f $Manifest)
    exit 3
}

$mf = Get-Content -LiteralPath $Manifest -Raw -Encoding UTF8 | ConvertFrom-Json
$rows = New-Object System.Collections.Generic.List[object]
$missingRequired = 0
$manifestChanged = $false

foreach ($f in @($mf.files)) {
    if (-not $f -or -not $f.rel) { continue }
    if ($f.id -eq 'B3' -and $SkipMui) { Write-Host '  [SKIP] B3 mui (-SkipMui)'; continue }
    if ($f.skip) { Write-Host ('  [SKIP] {0} out of scope' -f $f.rel); continue }
    $payloadRel = [string]$f.payload_rel
    if (-not $payloadRel) { $payloadRel = [string]$f.rel }
    $src = Join-VolumePath $donor $payloadRel
    $dst = Join-VolumePath $PayloadDir $payloadRel
    $row = [ordered]@{ id = $f.id; rel = $f.rel; src = $src; dst = $dst; required = [bool]$f.required; state = $null; sha256 = $null; size = $null; version = $null }

    $id = Get-FileIdentity $src
    if (-not $id.exists) {
        $row.state = 'donor_missing'
        if ($f.required) { $missingRequired++; Write-Host ('  [FAIL] {0} missing in donor: {1}' -f $f.rel, $src) }
        else { Write-Host ('  [WARN] {0} missing in donor (optional)' -f $f.rel) }
        $rows.Add($row) | Out-Null
        continue
    }

    $dir = Split-Path -Parent $dst
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::Copy($src, $dst, $true)
    $copyId = Get-FileIdentity $dst
    $row.sha256 = $copyId.sha256; $row.size = $copyId.size; $row.version = $copyId.file_version
    if ($copyId.sha256 -ne $id.sha256) {
        $row.state = 'copy_hash_mismatch'
        Write-Host ('  [FAIL] {0}: read-back hash differs from donor' -f $f.rel)
        $missingRequired++
        $rows.Add($row) | Out-Null
        continue
    }
    $row.state = 'copied'
    Write-Host ('  [OK]   {0}  {1} bytes  {2}' -f $f.rel, $copyId.size, $copyId.file_version)

    if ($PinManifest) {
        $f.sha256 = $copyId.sha256
        $f.size = $copyId.size
        $f.version = $copyId.file_version
        $f | Add-Member -NotePropertyName pinned_at -NotePropertyValue ((Get-Date).ToString('o')) -Force
        $manifestChanged = $true
    }
    $rows.Add($row) | Out-Null
}

# Optional: bring the donor's covering catalogs along, so apply_stageb.ps1 can find them
# without a second donor path.
$donorCatRoot = Join-VolumePath $donor 'Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}'
if (Test-Path -LiteralPath $donorCatRoot) {
    $need = @()
    foreach ($f in @($mf.files)) {
        if (-not $f -or -not $f.required -or $f.skip) { continue }
        $p = Join-VolumePath $PayloadDir ([string]($(if ($f.payload_rel) { $f.payload_rel } else { $f.rel })))
        if (Test-Path -LiteralPath $p) { $need += $p }
    }
    $donorCats = @(Get-ChildItem -LiteralPath $donorCatRoot -Filter *.cat -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    $found = @{}
    foreach ($p in $need) {
        $digest = $null
        try { $digest = Get-AuthenticodeSha256 -Path $p } catch { }
        if (-not $digest) { continue }
        $cover = Find-CoveringCat -DigestHex $digest -CatPaths $donorCats
        if ($cover) { $found[(Split-Path $cover -Leaf)] = $cover; Write-Host ('  [CAT]  {0} <- {1}' -f (Split-Path $p -Leaf), (Split-Path $cover -Leaf)) }
        else { Write-Host ('  [CAT]  no covering catalog found for {0} (user-mode DLL, not fatal)' -f (Split-Path $p -Leaf)) }
    }
    if ($found.Count -gt 0) {
        $catOut = Join-Path $PayloadDir 'CatRoot'
        if (-not (Test-Path -LiteralPath $catOut)) { New-Item -ItemType Directory -Path $catOut -Force | Out-Null }
        foreach ($k in $found.Keys) { [IO.File]::Copy($found[$k], (Join-Path $catOut $k), $true) }
        Write-Host ('  [CAT]  copied {0} catalog(s) into payload\CatRoot' -f $found.Count)
    }
}

if ($PinManifest -and $manifestChanged) {
    $mf | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $Manifest -Encoding UTF8
    Write-Host ('  [OK]   manifest pinned: {0}' -f $Manifest)
}

Write-Host ''
Write-Host ('payload dir: {0}' -f $PayloadDir)
if ($missingRequired -gt 0) {
    Write-Host ('=== INCOMPLETE ({0} required item(s) failed)' -f $missingRequired)
    exit 2
}
Write-Host '=== READY'
Write-Host 'next: apply_stageb.ps1 -MountDir <image mount> [-PayloadDir <that dir>] -DryRun'
exit 0
