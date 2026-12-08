# Phase 0: export Lite ESD -> WIM, copy donor install.wim, mount both.
# Idempotent: skips steps whose outputs already exist. Log: work\phase0_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase0_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase0 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

# --- 0. stale mount check (informational) ---
Log '--- Get-MountedWimInfo ---'
dism /English /Get-MountedWimInfo | Out-File $log -Append -Encoding utf8

# --- 1. export Lite ESD index 1 -> work\install.wim ---
$wim = "$root\work\install.wim"
if (Test-Path $wim) {
    Log "SKIP export: $wim already exists"
} else {
    Log '--- Export-Image Lite ESD -> WIM (Compress:fast) ---'
    dism /English /Export-Image /SourceImageFile:"$root\images\Win10Lite.esd" /SourceIndex:1 /DestinationImageFile:"$wim" /Compress:fast | Out-File $log -Append -Encoding utf8
    Log "export exit=$LASTEXITCODE"
}
if (-not (Test-Path $wim)) { Log 'FATAL: lite WIM missing, abort'; exit 1 }
Log "lite wim size=$((Get-Item $wim).Length)"

# --- 2. copy donor install.wim from ISO (avoids RO-media mount issues) ---
$donorWim = "$root\work\donor_install.wim"
if (Test-Path $donorWim) {
    Log "SKIP donor copy: $donorWim already exists"
} else {
    $iso = "$root\images\cn_windows_10_business_editions_version_1909_x64_dvd_0ca83907.iso"
    $di = Mount-DiskImage -ImagePath $iso -PassThru
    Start-Sleep -Milliseconds 800
    $dl = ($di | Get-Volume).DriveLetter
    Log "donor ISO drive=$dl"
    Copy-Item "${dl}:\sources\install.wim" $donorWim
    Dismount-DiskImage -ImagePath $iso | Out-Null
    Log "donor copy size=$((Get-Item $donorWim).Length)"
}

# --- 3. mount Lite RW / donor RO (skip if already mounted) ---
$ml = "$root\work\mount_lite"
$md = "$root\work\mount_donor"
New-Item -ItemType Directory -Force -Path $ml, $md | Out-Null

if (Test-Path "$ml\Windows\System32\config") {
    Log 'SKIP mount lite: already mounted'
} else {
    Log '--- Mount-Image Lite RW ---'
    dism /English /Mount-Image /ImageFile:"$wim" /Index:1 /MountDir:"$ml" | Out-File $log -Append -Encoding utf8
    Log "mount lite exit=$LASTEXITCODE"
}
if (Test-Path "$md\Windows\System32\config") {
    Log 'SKIP mount donor: already mounted'
} else {
    Log '--- Mount-Image donor Index 2 RO ---'
    dism /English /Mount-Image /ImageFile:"$donorWim" /Index:2 /MountDir:"$md" /ReadOnly | Out-File $log -Append -Encoding utf8
    Log "mount donor exit=$LASTEXITCODE"
}

Log "=== Phase0 done $(Get-Date -Format s) ==="
