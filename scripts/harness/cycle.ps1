<#
.SYNOPSIS
    cycle.ps1 - IsoMaker one-command experiment cycle: fix VM/paths -> deploy (or patch) ->
    boot to desktop -> capture screen -> offline forensics -> verdict JSON.

.DESCRIPTION
    ELEVATED ONLY. Run through scripts\harness\run_cycle.ps1 (which elevates via
    scripts\run_elevated.py). Every run writes its own directory:

        <OutJson dir>\cycle.log        full narrative log
        <OutJson dir>\screen.png       last captured guest screen
        <OutJson dir>\samples\*.png    every polled frame
        <OutJson dir>\verdict.json     machine-readable verdict

    Modes:
      deploy (default)          format the VHDX NTFS volume, DISM /Apply-Image the WIM,
                                bcdboot /f BIOS, enable bootlog, optionally patch, boot.
      -PatchedVhd <path>        skip deployment; optionally re-point the VM at that disk,
                                apply the patch manifest to the mounted volume, boot.

    Invariants inherited from the project's hard-won pitfalls:
      * automatic checkpoints disabled + no snapshots before any format (else NTFS dies)
      * VM must reach Off before Mount-VHD; stale mounts are cleared first
      * the test VM's DVD drive keeps no media (a bootable ISO -> WinPE setup -> fake symptoms)
      * every file replaced/patch byte is read back and hash-checked
      * rollback facts are written before any mutation

.EXAMPLE
    # baseline: fresh deploy of the current WIM, expect desktop + cdrom OK + VMBUS children 0
    .\run_cycle.ps1 -OutJson work\harness\baseline\verdict.json

.EXAMPLE
    # candidate patch on an existing disk
    .\run_cycle.ps1 -PatchedVhd work\harness\disks\Win10LiteCycle.vhdx `
                    -PatchManifest work\harness\manifests\cand01.json
#>
[CmdletBinding()]
param(
    [string]$WimPath,
    [int]$WimIndex = 1,
    [string]$TestVhd,
    [string]$VmName = 'Win10LiteCycle',
    [string]$PatchedVhd,
    [string]$PatchManifest,
    [string]$OverlayFrom,
    [bool]$OverlayAllowBootFiles = $false,
    [int]$BootTimeoutSec = 300,
    [bool]$CaptureScreen = $true,
    [string]$OutJson,
    [bool]$NoBoot = $false,
    [bool]$Rebuild = $false,
    [bool]$ForcePatch = $false,
    [bool]$EnableBootlog = $true,
    [bool]$ResetNtbtlog = $true,
    [int]$PollSec = 10,
    [int]$DesktopMinColors = 40,
    [double]$DesktopMinStd = 20.0,
    [double]$DesktopMinNonBlack = 0.10,
    [int]$DesktopStableFrames = 2,
    [int]$ScreenW = 800,
    [int]$ScreenH = 600
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
Import-Module Hyper-V -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- paths / identity
$Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)   # scripts\harness -> scripts -> root
$HarnessDir = Join-Path $Root 'work\harness'
$ThumbPy = Join-Path $PSScriptRoot 'rgb565_to_png.py'
$WmiNs = 'root\virtualization\v2'
$HiveName = 'ISHARNESS_SYS'
$HiveKey = "HKLM\$HiveName"
$script:HiveLoaded = $false
$script:MountedVhd = $null

function Resolve-PathDefault([string]$p, [string]$def) {
    if ([string]::IsNullOrWhiteSpace($p)) { $p = $def }
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $Root $p }
    return [IO.Path]::GetFullPath($p)
}

$WimPath = Resolve-PathDefault $WimPath 'work\install.wim'
if ($PatchedVhd) { $PatchedVhd = Resolve-PathDefault $PatchedVhd $null }
if ($TestVhd) { $TestVhd = Resolve-PathDefault $TestVhd $null } else { $TestVhd = Join-Path $HarnessDir "disks\$VmName.vhdx" }
if ($OutJson) { $OutJson = Resolve-PathDefault $OutJson $null } else { $OutJson = Join-Path $HarnessDir "runs\$(Get-Date -Format 'yyyyMMdd-HHmmss')-manual\verdict.json" }
if ($PatchManifest) { $PatchManifest = Resolve-PathDefault $PatchManifest $null }
if ($OverlayFrom) { $OverlayFrom = Resolve-PathDefault $OverlayFrom $null }

$RunDir = Split-Path -Parent $OutJson
$SamplesDir = Join-Path $RunDir 'samples'
New-Item -ItemType Directory -Path $RunDir -Force | Out-Null
New-Item -ItemType Directory -Path $SamplesDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $HarnessDir 'disks') -Force | Out-Null

$CycleId = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), (Get-Random -Minimum 4096 -Maximum 65535).ToString('x4')
$LogPath = Join-Path $RunDir 'cycle.log'
$script:StartedAt = Get-Date
$script:Timer = [Diagnostics.Stopwatch]::StartNew()

function Log([string]$m) {
    # file-only: Write-Host can block when the elevated console is not being serviced
    # (observed twice: a wedged elevated process sitting at 0% CPU right after its first line).
    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
}
function LogStep([string]$m) { Log ''; Log ('=== ' + $m + ' ===') }
function Get-FileSha256([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } catch { return $null }
}
function Get-FileSize([string]$p) {
    if (Test-Path -LiteralPath $p) { return (Get-Item -LiteralPath $p).Length } else { return 0 }
}
function Write-JsonFile([string]$path, $obj) {
    $json = $obj | ConvertTo-Json -Depth 12
    [IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

$script:Rollback = [ordered]@{
    vm_name              = $VmName
    vm_existed           = $null
    vm_created_by_cycle  = $false
    prev_hd_paths        = @()
    prev_dvd_path        = $null
    prev_startup_order   = $null
    prev_autocheckpoints = $null
    vhd_created_by_cycle = $false
    vhd_path             = $null
    patched_files        = @()
    note                 = 'Repair actions: Set-VMHardDiskDrive -VMName <name> -Path <prev_hd_paths[0]>; Remove-VM <name> if vm_created_by_cycle.'
}

$script:Timings = [ordered]@{}
function Time-It([string]$name, [scriptblock]$body) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try { & $body } finally {
        $sw.Stop()
        $script:Timings[$name] = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        Log ("timing {0} = {1}s" -f $name, $script:Timings[$name])
    }
}

# ---------------------------------------------------------------- pointers for the wrapper
$lastRun = Join-Path $HarnessDir 'last_run.json'
Write-JsonFile $lastRun ([ordered]@{
    cycle_id = $CycleId; status = 'running'; started_at = $script:StartedAt.ToString('s')
    out_json = $OutJson; log = $LogPath; run_dir = $RunDir; vm_name = $VmName
})

Log "cycle_id=$CycleId root=$Root"
Log "vm=$VmName test_vhd=$TestVhd"
Log "wim=$WimPath patched_vhd='$PatchedVhd' manifest='$PatchManifest'"
Log "mode=$(if ($PatchedVhd) { 'patch' } else { 'deploy' }) out_json=$OutJson"
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
Log "elevated=$admin"
if (-not $admin) {
    Log 'FATAL not elevated: Hyper-V/DISM/reg load all require admin'
    Write-JsonFile $OutJson ([ordered]@{ cycle_id = $CycleId; harness_error = 'not_elevated'; verdict = [ordered]@{ status = 'FAIL'; reason_codes = @('HARNESS_NOT_ELEVATED') } })
    exit 2
}

$Mode = if ($PatchedVhd) { 'patch' } else { 'deploy' }
$ActiveVhd = if ($PatchedVhd) { $PatchedVhd } else { $TestVhd }

# ---------------------------------------------------------------- VM / disk helpers
function Wait-VmOff([int]$timeoutSec = 180) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
        $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
        if (-not $vm) { return $true }
        if ($vm.State -eq 'Off') { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}
function Ensure-VmOff([string]$why) {
    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if (-not $vm) { return $true }
    if ($vm.State -ne 'Off') {
        Log "stopping VM ($why): state=$($vm.State)"
        Stop-VM -Name $VmName -Force -ErrorAction SilentlyContinue
        if (-not (Wait-VmOff 180)) { Log 'FATAL VM did not reach Off'; return $false }
    }
    Log "VM state=Off ($why)"
    return $true
}

function Clear-StaleMounts {
    # A previous crashed run may have left the disk mounted; Mount-VHD then fails with
    # "already attached/ in use". Dismount whatever claims our paths.
    foreach ($p in @($ActiveVhd, $TestVhd) | Select-Object -Unique) {
        if (-not $p) { continue }
        try {
            $v = Get-VHD -Path $p -ErrorAction Stop
            if ($v.Attached) {
                Log "stale mount detected on $p -> Dismount-VHD"
                Dismount-VHD -Path $p -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 2
            }
        } catch { }
    }
    foreach ($h in @($HiveName)) {
        $ex = & reg query "HKLM\$h" 2>$null
        if ($LASTEXITCODE -eq 0) { Log "stale hive HKLM\$h -> unloading"; & reg unload "HKLM\$h" 2>$null | Out-Null }
    }
}

function Ensure-DiskFile {
    if (Test-Path -LiteralPath $ActiveVhd) { return $true }
    if ($Mode -eq 'patch') {
        Log "FATAL -PatchedVhd does not exist: $ActiveVhd"
        return $false
    }
    Log "creating dynamic 40GB VHDX: $ActiveVhd"
    New-VHD -Path $ActiveVhd -Dynamic -SizeBytes 40GB -ErrorAction Stop | Out-Null
    $script:Rollback.vhd_created_by_cycle = $true
    return $true
}

function Ensure-Vm {
    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if ($vm) {
        $script:Rollback.vm_existed = $true
        $script:Rollback.prev_autocheckpoints = $vm.AutomaticCheckpointsEnabled
        Log "VM exists: gen=$($vm.Generation) version=$($vm.Version) state=$($vm.State)"
        return $true
    }
    Log "VM '$VmName' not found -> creating Gen1 test VM"
    $cfgRoot = 'C:\ProgramData\Microsoft\Windows\Hyper-V'
    New-VM -Name $VmName -Generation 1 -MemoryStartupBytes 2GB -VHDPath $ActiveVhd `
        -Path $cfgRoot -BootDevice IDE -ErrorAction Stop | Out-Null
    $script:Rollback.vm_created_by_cycle = $true
    Set-VM -Name $VmName -AutomaticCheckpointsEnabled $false -AutomaticStartAction Nothing `
        -AutomaticStopAction ShutDown -ErrorAction SilentlyContinue
    Set-VMProcessor -VMName $VmName -Count 1 -ErrorAction SilentlyContinue
    Log 'VM created'
    return $true
}

function Repair-VmPaths {
    # The project directory was renamed; every stored absolute path may still point at the
    # dead root D:\Programs\IsoMaker. Re-point the boot disk, then neutralise the DVD.
    $hd = @(Get-VMHardDiskDrive -VMName $VmName)
    $script:Rollback.prev_hd_paths = @($hd | ForEach-Object { $_.Path })
    if ($hd.Count -eq 0) {
        Add-VMHardDiskDrive -VMName $VmName -ControllerType IDE -ControllerNumber 0 -ControllerLocation 0 -Path $ActiveVhd -ErrorAction Stop
        Log "attached boot disk (was missing) -> $ActiveVhd"
    } else {
        foreach ($d in $hd) {
            if ($d.Path -eq $ActiveVhd) { Log "boot disk OK: $($d.Path)"; continue }
            $exists = if ($d.Path) { Test-Path -LiteralPath $d.Path } else { $false }
            Log "boot disk re-point: '$($d.Path)' (exists=$exists) -> '$ActiveVhd'"
            Set-VMHardDiskDrive -VMName $VmName -ControllerType $d.ControllerType -ControllerNumber $d.ControllerNumber `
                -ControllerLocation $d.ControllerLocation -Path $ActiveVhd -ErrorAction Stop
        }
        if ($hd.Count -gt 1) { Log "WARN $($hd.Count) hard disks attached; only the first was re-pointed" }
    }

    # DVD: keep the drive, remove media (bootable ISO => WinPE setup => false symptoms)
    $dvd = @(Get-VMDvdDrive -VMName $VmName)
    if ($dvd.Count -eq 0) {
        Add-VMDvdDrive -VMName $VmName -ControllerNumber 1 -ControllerLocation 0 -ErrorAction SilentlyContinue
        Log 'DVD drive added'
        $dvd = @(Get-VMDvdDrive -VMName $VmName)
    }
    foreach ($d in $dvd) {
        if ($d.Path) {
            $script:Rollback.prev_dvd_path = $d.Path
            Log "DVD media attached ($($d.Path)) -> detaching (WinPE false-symptom guard)"
            Set-VMDvdDrive -VMName $VmName -ControllerNumber $d.ControllerNumber -ControllerLocation $d.ControllerLocation -Path $null -ErrorAction SilentlyContinue
        }
    }

    try {
        $script:Rollback.prev_startup_order = @(Get-VMBios -VMName $VmName).StartupOrder
        Set-VMBios -VMName $VmName -StartupOrder @('IDE', 'CD', 'LegacyNetworkAdapter', 'Floppy') -ErrorAction Stop
        Log "BIOS startup order -> $((@(Get-VMBios -VMName $VmName).StartupOrder) -join ',')"
    } catch { Log "WARN bios order: $($_.Exception.Message)" }

    Set-VM -Name $VmName -AutomaticCheckpointsEnabled $false -ErrorAction SilentlyContinue
    Log "autocheckpoints=$((Get-VM -Name $VmName).AutomaticCheckpointsEnabled)"
    return $true
}

function Clear-Snapshots {
    $snaps = @(Get-VMSnapshot -VMName $VmName -ErrorAction SilentlyContinue)
    if ($snaps.Count -eq 0) { Log 'no snapshots'; return $true }
    foreach ($s in $snaps) {
        Log "removing snapshot '$($s.Name)'"
        Remove-VMSnapshot -VMName $VmName -Name $s.Name -ErrorAction SilentlyContinue | Out-Null
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt 300) {
        Start-Sleep -Seconds 3
        if ((@(Get-VMSnapshot -VMName $VmName -ErrorAction SilentlyContinue)).Count -eq 0) { Log 'snapshots cleared'; return $true }
    }
    Log 'WARN snapshots still present after 300s'
    return $false
}

function Mount-Guest([switch]$ReadOnly, [int]$retries = 8) {
    Clear-StaleMounts
    for ($i = 1; $i -le $retries; $i++) {
        try {
            if ($ReadOnly) { $v = Mount-VHD -Path $ActiveVhd -ReadOnly -Passthru -ErrorAction Stop }
            else { $v = Mount-VHD -Path $ActiveVhd -Passthru -ErrorAction Stop }
            $script:MountedVhd = $ActiveVhd
            Log "mounted $ActiveVhd (readonly=$($ReadOnly.IsPresent))"
            return $v
        } catch {
            Log "mount attempt $i failed: $($_.Exception.Message)"
            Start-Sleep -Seconds 4
        }
    }
    return $null
}
function Dismount-Guest {
    if (-not $script:MountedVhd) { return }
    try {
        Dismount-VHD -Path $script:MountedVhd -ErrorAction Stop
        Log "dismounted $script:MountedVhd"
    } catch { Log "WARN dismount: $($_.Exception.Message)" }
    $script:MountedVhd = $null
}
function Get-FreeLetters { @('T', 'S', 'R', 'Q', 'P', 'O', 'N', 'M') }
function Get-VolumeLetter($disk, [switch]$Assign) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt 60) {
        $parts = @($disk | Get-Partition -ErrorAction SilentlyContinue)
        # A RAW disk has no partitions: do not burn the full wait budget on it.
        if ($parts.Count -eq 0) { return $null }
        $p = $parts | Where-Object { $_.DriveLetter } | Select-Object -First 1
        if ($p) { return $p.DriveLetter }
        if ($Assign -and $parts.Count -gt 0) {
            foreach ($L in (Get-FreeLetters)) {
                if (-not (Get-PSDrive -Name $L -ErrorAction SilentlyContinue) -and -not (Test-Path "$($L):\")) {
                    try {
                        Set-Partition -DiskNumber $disk.Number -PartitionNumber $parts[0].PartitionNumber -NewDriveLetter $L -ErrorAction Stop
                        Log "assigned drive letter ${L}:"
                        Start-Sleep -Seconds 2
                        return $L
                    } catch { Log "letter $L failed: $($_.Exception.Message)" }
                }
            }
        }
        Start-Sleep -Seconds 2
    }
    return $null
}

# ---------------------------------------------------------------- patch manifest
function Apply-PatchManifest([string]$volRoot, [string]$manifestPath) {
    $res = [ordered]@{ applied = $false; byte_patches = @(); file_replaces = @(); errors = @() }
    if (-not $manifestPath) { return $res }
    if (-not (Test-Path -LiteralPath $manifestPath)) { $res.errors += "manifest_missing:$manifestPath"; return $res }
    try { $m = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json }
    catch { $res.errors += "manifest_parse:$($_.Exception.Message)"; return $res }
    Log "manifest: $manifestPath"

    foreach ($bp in @($m.byte_patches)) {
        if ($null -eq $bp) { continue }
        $rel = ($bp.path -replace '/', '\').TrimStart('\')
        $target = Join-Path $volRoot $rel
        $entry = [ordered]@{ path = $rel; offset = $bp.offset; old_sha256 = $null; new_sha256 = $null; ok = $false; error = $null }
        if (-not (Test-Path -LiteralPath $target)) { $entry.error = 'target_missing'; $res.errors += "target_missing:$rel"; $res.byte_patches += $entry; continue }
        $entry.old_sha256 = Get-FileSha256 $target
        $orig = Convert-HexBytes $bp.orig_hex
        $new = Convert-HexBytes $bp.new_hex
        if ($null -eq $new -or $new.Count -eq 0) { $entry.error = 'new_hex_invalid'; $res.errors += "new_hex_invalid:$rel"; $res.byte_patches += $entry; continue }
        $off = [int]$bp.offset
        try {
            $fs = [IO.File]::Open($target, 'Open', 'ReadWrite', 'ReadWrite')
            try {
                if ($orig -and $orig.Count -gt 0) {
                    $buf = New-Object byte[] $orig.Count
                    $fs.Position = $off
                    [void]$fs.Read($buf, 0, $buf.Count)
                    $same = $true
                    for ($i = 0; $i -lt $buf.Count; $i++) { if ($buf[$i] -ne $orig[$i]) { $same = $false; break } }
                    if (-not $same) {
                        $entry.error = 'precondition_mismatch'
                        if (-not $ForcePatch) {
                            $res.errors += "precondition_mismatch:${rel}@0x$('{0:X}' -f $off)"
                            Log "PATCH REJECTED $rel @0x$('{0:X}' -f $off): original bytes differ; pass -ForcePatch to override"
                            $res.byte_patches += $entry
                            continue
                        }
                        Log "WARN precondition mismatch on $rel @0x$('{0:X}' -f $off) ignored (-ForcePatch)"
                    }
                }
                $fs.Position = $off
                $fs.Write($new, 0, $new.Count)
                $fs.Flush()
                $fs.Position = $off
                $back = New-Object byte[] $new.Count
                [void]$fs.Read($back, 0, $back.Count)
                $ok = $true
                for ($i = 0; $i -lt $back.Count; $i++) { if ($back[$i] -ne $new[$i]) { $ok = $false; break } }
                if (-not $ok) { $entry.error = 'verify_readback_mismatch'; $res.errors += "verify_readback_mismatch:$rel" }
                else { $entry.ok = $true }
            } finally { $fs.Close() }
        } catch { $entry.error = $_.Exception.Message; $res.errors += "patch_io:${rel}:$($entry.error)" }
        $entry.new_sha256 = Get-FileSha256 $target
        Log ("patch {0} @0x{1:X} {2} hex={3}->{4}" -f $rel, $off, $entry.error, ($bp.orig_hex), ($bp.new_hex))
        $res.byte_patches += $entry
        if ($entry.ok) { $script:Rollback.patched_files += $rel }
    }

    foreach ($fr in @($m.file_replaces)) {
        if ($null -eq $fr) { continue }
        $rel = ($fr.path -replace '/', '\').TrimStart('\')
        $target = Join-Path $volRoot $rel
        $src = $fr.src
        if (-not [IO.Path]::IsPathRooted($src)) { $src = Join-Path $Root $src }
        $entry = [ordered]@{ path = $rel; src = $src; old_sha256 = $null; new_sha256 = $null; ok = $false; error = $null }
        if (-not (Test-Path -LiteralPath $src)) { $entry.error = 'source_missing'; $res.errors += "source_missing:$src"; $res.file_replaces += $entry; continue }
        $entry.old_sha256 = Get-FileSha256 $target
        try {
            Copy-Item -LiteralPath $src -Destination $target -Force -ErrorAction Stop
            $entry.new_sha256 = Get-FileSha256 $target
            $srcHash = Get-FileSha256 $src
            if ($entry.new_sha256 -ne $srcHash) { $entry.error = 'copy_hash_mismatch'; $res.errors += "copy_hash_mismatch:$rel" }
            elseif ($fr.sha256 -and $fr.sha256.ToLower() -ne $srcHash) { $entry.error = 'manifest_hash_mismatch'; $res.errors += "manifest_hash_mismatch:$rel" }
            else { $entry.ok = $true }
        } catch { $entry.error = $_.Exception.Message; $res.errors += "copy_io:${rel}:$($entry.error)" }
        Log ("replace {0} from {1} -> {2} ({3})" -f $rel, $src, $entry.new_sha256, $entry.error)
        $res.file_replaces += $entry
        if ($entry.ok) { $script:Rollback.patched_files += $rel }
    }

    $res.applied = (($res.byte_patches | Where-Object { $_.ok }).Count + ($res.file_replaces | Where-Object { $_.ok }).Count) -gt 0
    Log "manifest result: applied=$($res.applied) errors=$($res.errors.Count)"
    return $res
}
function Convert-HexBytes([string]$hex) {
    if ([string]::IsNullOrWhiteSpace($hex)) { return $null }
    $clean = $hex -replace '[^0-9A-Fa-f]', ''
    if ($clean.Length -eq 0 -or ($clean.Length % 2) -ne 0) { return $null }
    $out = New-Object byte[] ($clean.Length / 2)
    for ($i = 0; $i -lt $out.Length; $i++) { $out[$i] = [Convert]::ToByte($clean.Substring($i * 2, 2), 16) }
    return $out
}

function Clear-StaleNtbtlog([string]$volRoot) {
    # ntbtlog.txt ACCUMULATES across boots. Left alone, a pre-fix boot's "NOT_LOADED
    # \SystemRoot\SysWow64\drivers\vmbus.sys" lines survive into the next boot and read as a
    # fresh failure. Delete it while the volume is still mounted so each verdict means exactly
    # one boot. (Measured: virgin deploy = 0 NOT_LOADED lines; second boot on an old disk = 8
    # stale ones plus the new LOADED lines.)
    if (-not $ResetNtbtlog) { Log 'ntbtlog reset disabled by -ResetNtbtlog:$false'; return }
    $ntb = Join-Path "${volRoot}:\" 'Windows\ntbtlog.txt'
    if (Test-Path -LiteralPath $ntb) {
        try {
            $sz = (Get-Item -LiteralPath $ntb -Force).Length
            $it = Get-Item -LiteralPath $ntb -Force
            if ($it.IsReadOnly) { $it.IsReadOnly = $false }
            Remove-Item -LiteralPath $ntb -Force -ErrorAction Stop
            Log "cleared stale Windows\ntbtlog.txt ($sz bytes) so the next boot's log is unambiguous"
        } catch { Log "WARN could not clear ntbtlog.txt: $($_.Exception.Message)" }
    } else { Log 'no pre-existing ntbtlog.txt' }
}

# ---------------------------------------------------------------- overlay (-OverlayFrom)
function Map-OverlayPath([string]$rel) {
    # Mapping contract for an overlay tree (relative to the overlay root):
    #   System32\drivers\*        -> Windows\System32\drivers\*
    #   System32\*.dll|*.exe      -> Windows\System32\*
    #   INF\*.inf                 -> Windows\INF\*
    #   CatRoot\*.cat             -> Windows\System32\CatRoot\{F750E6C3-...}\*
    #   Windows\...               -> verbatim (volume-relative passthrough)
    # Anything else is reported as unsupported instead of being guessed at.
    if ($rel -match '^System32\\drivers\\(.+)$') { return @{ target = "Windows\System32\drivers\$($Matches[1])"; rule = 'system32_drivers' } }
    if ($rel -match '^System32\\CodeIntegrity\\(.+)$') { return @{ target = "Windows\System32\CodeIntegrity\$($Matches[1])"; rule = 'system32_codeintegrity' } }
    # catch-all for the rest of the System32 subtree (lang MUI dirs, etc.)
    if ($rel -match '^System32\\(.+)$') { return @{ target = "Windows\System32\$($Matches[1])"; rule = 'system32_subtree' } }
    if ($rel -match '^System32\\([^\\]+\.(dll|exe|sys))$') { return @{ target = "Windows\System32\$($Matches[1])"; rule = 'system32_binary' } }
    if ($rel -match '^INF\\([^\\]+\.inf)$') { return @{ target = "Windows\INF\$($Matches[1])"; rule = 'inf' } }
    if ($rel -match '^CatRoot\\([^\\]+\.cat)$') { return @{ target = "Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}\$($Matches[1])"; rule = 'catroot' } }
    if ($rel -match '^Windows\\(.+)$') { return @{ target = $rel; rule = 'verbatim' } }
    if ($rel -match '^(bootmgr|bootmgr\.efi)$') { return @{ target = $Matches[1]; rule = 'volume_root' } }
    return $null
}

function Write-OverlayFile([string]$src, [string]$dst) {
    # Overwriting a system binary hits two independent guards: the read-only attribute and a
    # restrictive ACL (TrustedInstaller/SYSTEM). The project's documented fix is takeown+icacls;
    # the original SDDL is saved here and restored afterwards on a best-effort basis.
    $res = [ordered]@{ ok = $false; acl_unlocked = $false; acl_restored = $false; error = $null; sddl = $null }
    if (Test-Path -LiteralPath $dst) {
        try { $res.sddl = (Get-Acl -LiteralPath $dst).Sddl } catch { }
        try {
            $it = Get-Item -LiteralPath $dst -Force
            if ($it.IsReadOnly) { $it.IsReadOnly = $false }
        } catch { }
    }
    try {
        [IO.File]::Copy($src, $dst, $true)
        $res.ok = $true
        return $res
    } catch { $first = $_.Exception.Message }
    if (Test-Path -LiteralPath $dst) {
        Log "overlay: write blocked on $dst ($first) -> takeown/icacls then retry"
        & takeown /f "$dst" 2>$null | Out-Null
        & icacls "$dst" /grant '*S-1-5-32-544:F' 2>$null | Out-Null
        try {
            $it = Get-Item -LiteralPath $dst -Force
            if ($it.IsReadOnly) { $it.IsReadOnly = $false }
        } catch { }
        try {
            [IO.File]::Copy($src, $dst, $true)
            $res.ok = $true
            $res.acl_unlocked = $true
            if ($res.sddl) {
                try {
                    $fs = New-Object System.Security.AccessControl.FileSecurity
                    $fs.SetSecurityDescriptorSddlForm($res.sddl)
                    Set-Acl -LiteralPath $dst -AclObject $fs
                    $res.acl_restored = $true
                } catch { Log "overlay: WARN could not restore ACL on $dst" }
            }
        } catch { $res.error = $_.Exception.Message }
    } else { $res.error = $first }
    return $res
}

function Apply-OverlaySet([string]$volRoot, [string]$overlayRoot, [bool]$allowBootFiles) {
    $res = [ordered]@{
        root = $overlayRoot; allow_boot_files = $allowBootFiles; source_files = 0
        applied = 0; errors = 0; skipped = 0; identical = 0; files = @(); skipped_files = @(); backup_dir = (Join-Path $RunDir '_backup')
    }
    if (-not (Test-Path -LiteralPath $overlayRoot)) { $res.errors = 1; $res.files += [ordered]@{ error = 'overlay_root_missing' }; return $res }
    $backupRoot = $res.backup_dir
    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null

    # Boot-manager guard: the project proved a cross-build winload/bootmgr swap ends in
    # 0xc000a004. Same-branch is still an uncontrolled variable in the first round, so these
    # are refused unless explicitly allowed.
    $bootGuard = @('bootmgr', 'bootmgr.efi', 'winload.exe', 'winload.efi')

    $rootFull = (Resolve-Path -LiteralPath $overlayRoot).Path.TrimEnd('\')
    $srcFiles = @(Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force -ErrorAction SilentlyContinue)
    $res.source_files = $srcFiles.Count
    Log "overlay: $($srcFiles.Count) source files under $rootFull"

    foreach ($sf in $srcFiles) {
        $rel = $sf.FullName.Substring($rootFull.Length).TrimStart('\')
        # Boot-manager guard runs on the SOURCE leaf name, before path mapping: a top-level
        # bootmgr must be refused with a clear reason, not filed as "unmapped".
        $leafName = (Split-Path $rel -Leaf).ToLower()
        if (-not $allowBootFiles -and ($bootGuard -contains $leafName)) {
            $res.skipped++
            $res.skipped_files += [ordered]@{ source = $rel; reason = 'boot_file_guard' }
            Log "overlay WARN boot-manager file skipped: $rel (0xc000a004 risk; -OverlayAllowBootFiles overrides)"
            continue
        }
        $map = Map-OverlayPath $rel
        if (-not $map) {
            $res.skipped++
            $res.skipped_files += [ordered]@{ source = $rel; reason = 'unsupported_path' }
            Log "overlay SKIP (unmapped): $rel"
            continue
        }
        $dst = Join-Path "${volRoot}:\" $map.target
        $entry = [ordered]@{
            source = $rel; target = $map.target; rule = $map.rule; size = $sf.Length
            old_sha256 = $null; new_sha256 = $null; backup = $null; acl_unlocked = $false; acl_restored = $false
            ok = $false; error = $null
        }
        $srcHash = Get-FileSha256 $sf.FullName
        if (Test-Path -LiteralPath $dst) {
            $cur = Get-FileSha256 $dst
            if ($cur -and $cur -eq $srcHash) {
                # Already identical: rewriting adds a variable for nothing (and a needless ACL
                # unlock on a protected system file), so record it and move on.
                $res.identical++
                $entry.old_sha256 = $cur
                $entry.new_sha256 = $cur
                $entry.ok = $true
                $res.files += $entry
                Log "overlay SAME $rel (target already identical) -> skipped"
                continue
            }
            $entry.old_sha256 = $cur
        }
        try {
            $dstDir = Split-Path $dst -Parent
            if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
            if (Test-Path -LiteralPath $dst) {
                $bak = Join-Path $backupRoot $map.target
                $bakDir = Split-Path $bak -Parent
                if (-not (Test-Path -LiteralPath $bakDir)) { New-Item -ItemType Directory -Path $bakDir -Force | Out-Null }
                try { [IO.File]::Copy($dst, $bak, $true) } catch { Log "overlay: WARN backup failed for $($map.target): $($_.Exception.Message)" }
                $entry.backup = $bak
            }
            # IO.File.Copy (not Copy-Item) plus an explicit hash read-back: the project's
            # documented pitfall is Copy-Item silently failing on protected system files.
            $wr = Write-OverlayFile $sf.FullName $dst
            $entry.acl_unlocked = $wr.acl_unlocked
            $entry.acl_restored = $wr.acl_restored
            if (-not $wr.ok) { throw $wr.error }
            $dstHash = Get-FileSha256 $dst
            $entry.new_sha256 = $dstHash
            if ($dstHash -ne $srcHash) { $entry.error = 'readback_hash_mismatch' }
            else { $entry.ok = $true }
        } catch {
            $entry.error = $_.Exception.Message
        }
        if ($entry.ok) {
            $res.applied++
            $script:Rollback.patched_files += $map.target
            Log "overlay OK  $rel -> $($map.target) ($($entry.new_sha256.Substring(0,12)))"
        } else {
            $res.errors++
            Log "overlay ERR $rel -> $($map.target): $($entry.error)"
        }
        $res.files += $entry
    }
    [IO.File]::WriteAllText((Join-Path $RunDir 'overlay_report.json'), ($res | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    Log "overlay done: applied=$($res.applied) errors=$($res.errors) skipped=$($res.skipped) report=$(Join-Path $RunDir 'overlay_report.json')"
    return $res
}

# ---------------------------------------------------------------- deploy
function Invoke-Deploy([string]$volRoot) {
    $out = [ordered]@{ deployed = $false; apply_exit = $null; bcdboot_exit = $null; bootlog = $null; partition_active = $null; errors = @() }
    Log "formatting ${volRoot} : NTFS System"
    try {
        Format-Volume -DriveLetter $volRoot -FileSystem NTFS -NewFileSystemLabel 'System' -Confirm:$false -Force -ErrorAction Stop | Out-Null
    } catch { $out.errors += "format:$($_.Exception.Message)"; Log "FATAL format: $($_.Exception.Message)"; return $out }

    Log "DISM /Apply-Image $WimPath index=$WimIndex -> ${volRoot}:\"
    $apply = & dism /English /Apply-Image "/ImageFile:$WimPath" "/Index:$WimIndex" "/ApplyDir:${volRoot}:\" 2>&1
    $out.apply_exit = $LASTEXITCODE
    foreach ($l in $apply) { Log "  dism| $l" }
    if ($out.apply_exit -ne 0) { $out.errors += "apply_image_exit_$($out.apply_exit)"; Log "FATAL apply exit=$($out.apply_exit)"; return $out }

    Log "bcdboot ${volRoot}:\Windows /s ${volRoot}: /f BIOS"
    $b = & bcdboot "${volRoot}:\Windows" /s "${volRoot}:" /f BIOS 2>&1
    $out.bcdboot_exit = $LASTEXITCODE
    foreach ($l in $b) { Log "  bcdboot| $l" }
    if ($out.bcdboot_exit -ne 0) { $out.errors += "bcdboot_exit_$($out.bcdboot_exit)" }

    try {
        $disk = Get-Disk -Number ((Get-Partition -DriveLetter $volRoot).DiskNumber)
        $part = Get-Partition -DriveLetter $volRoot
        if (-not $part.IsActive) {
            Set-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber -IsActive $true -ErrorAction Stop
            Log 'partition marked active (MBR boot requirement)'
        }
        $out.partition_active = (Get-Partition -DriveLetter $volRoot).IsActive
    } catch { Log "WARN active partition: $($_.Exception.Message)"; $out.errors += "active:$($_.Exception.Message)" }

    if ($EnableBootlog) {
        $bcd = "${volRoot}:\Boot\BCD"
        if (Test-Path -LiteralPath $bcd) {
            $r = & bcdedit /store $bcd /set '{default}' bootlog on 2>&1
            $out.bootlog = if ($LASTEXITCODE -eq 0) { 'on' } else { "failed:$($r -join ' ')" }
            Log "bcdedit bootlog -> $($out.bootlog)"
        } else { $out.bootlog = 'no_bcd'; Log 'WARN no \Boot\BCD' }
    } else { $out.bootlog = 'skipped' }

    $out.deployed = ($out.apply_exit -eq 0)
    return $out
}

# ---------------------------------------------------------------- screen
$script:PythonExe = if (Test-Path 'D:\Software\Python\python.exe') { 'D:\Software\Python\python.exe' } else { 'python' }

function Capture-VmScreen([int]$index) {
    $res = [ordered]@{ ok = $false; return_value = $null; raw_bytes = 0; stats = $null; png = $null; error = $null }
    try {
        $vm = Get-CimInstance -Namespace $WmiNs -ClassName Msvm_ComputerSystem -Filter "ElementName='$VmName'" -ErrorAction Stop
        if (-not $vm) { $res.error = 'vm_not_in_cim'; return $res }
        $svc = Get-CimInstance -Namespace $WmiNs -ClassName Msvm_VirtualSystemManagementService -ErrorAction Stop
        $r = Invoke-CimMethod -InputObject $svc -MethodName GetVirtualSystemThumbnailImage -Arguments @{
            TargetSystem = $vm; WidthPixels = [uint16]$ScreenW; HeightPixels = [uint16]$ScreenH
        }
        $res.return_value = [int]$r.ReturnValue
        if ($r.ReturnValue -ne 0) { $res.error = "wmi_return_$($r.ReturnValue)"; return $res }
        $bytes = [byte[]]$r.ImageData
        if (-not $bytes -or $bytes.Length -eq 0) { $res.error = 'empty_image'; return $res }
        $res.raw_bytes = $bytes.Length
        $rawPath = Join-Path $SamplesDir ("frame_{0:D2}.raw" -f $index)
        $pngPath = Join-Path $SamplesDir ("frame_{0:D2}.png" -f $index)
        [IO.File]::WriteAllBytes($rawPath, $bytes)
        $errFile = Join-Path $SamplesDir 'py_err.txt'
        $jsonLine = & $script:PythonExe $ThumbPy --raw $rawPath --w $ScreenW --h $ScreenH --out $pngPath `
            --desktop-min-colors $DesktopMinColors --desktop-min-std $DesktopMinStd `
            --desktop-min-nonblack $DesktopMinNonBlack 2>$errFile | Select-Object -Last 1
        if (-not $jsonLine) {
            $res.error = 'png_convert_failed:' + ((Get-Content $errFile -Raw -ErrorAction SilentlyContinue) -replace '\s+', ' ')
            return $res
        }
        $st = $jsonLine | ConvertFrom-Json
        $res.stats = $st
        $res.png = $pngPath
        $res.ok = [bool]$st.ok
    } catch { $res.error = $_.Exception.Message }
    return $res
}

function Get-DesktopVerdict($stats) {
    if (-not $stats) { return 'unknown' }
    return [string]$stats.screen_class
}

# ---------------------------------------------------------------- offline forensics
function Get-HiveSubKey([string]$sub) {
    try { return [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("$HiveName\$sub", $false) } catch { return $null }
}
function Get-SubKeyNames([string]$sub) {
    $k = Get-HiveSubKey $sub
    if ($k) { try { return @($k.GetSubKeyNames()) } finally { $k.Close() } }
    $lines = @(& reg query "$HiveKey\$sub" 2>$null | Where-Object { $_ -match '^HKEY_' })
    if ($lines.Count -le 1) { return @() }
    return @($lines[1..($lines.Count - 1)] | ForEach-Object { ($_ -split '\\')[-1] })
}
function Get-Val([string]$sub, [string]$name) {
    $k = Get-HiveSubKey $sub
    if ($k) {
        try {
            $v = $k.GetValue($name, $null)
            $kind = if ($null -ne $v) { $k.GetValueKind($name).ToString() } else { $null }
            return [ordered]@{ value = $v; kind = $kind; source = 'api' }
        } catch { } finally { $k.Close() }
    }
    $o = & reg query "$HiveKey\$sub" /v $name 2>$null
    if ($LASTEXITCODE -eq 0) {
        foreach ($l in $o) {
            if ($l -match "^\s+$([regex]::Escape($name))\s+(REG_\w+)\s+(.*)$") {
                return [ordered]@{ value = $Matches[2]; kind = $Matches[1]; source = 'reg_exe' }
            }
        }
    }
    return [ordered]@{ value = $null; kind = $null; source = $null }
}

function Collect-Forensics([string]$volRoot) {
    $f = [ordered]@{}
    $sysDir = "${volRoot}:\Windows"
    $f.windows_present = Test-Path -LiteralPath $sysDir
    $drvDir = Join-Path $sysDir 'System32\drivers'

    # --- registry
    $hivePath = Join-Path $sysDir 'System32\config\SYSTEM'
    $f.hive_present = Test-Path -LiteralPath $hivePath
    $f.hive_loaded = $false
    if ($f.hive_present) {
        & reg unload $HiveKey 2>$null | Out-Null
        $ld = & reg load $HiveKey $hivePath 2>&1
        $f.hive_loaded = ($LASTEXITCODE -eq 0)
        Log "reg load $HiveKey <- $hivePath : exit=$LASTEXITCODE $($ld -join ' | ')"
        $script:HiveLoaded = $f.hive_loaded
    }
    $ccs = 'ControlSet001'
    if ($f.hive_loaded) {
        $sel = Get-Val 'Select' 'Current'
        if ($sel.value -ne $null) { $ccs = 'ControlSet{0:D3}' -f [int]$sel.value }
    }
    $f.controlset = $ccs

    if ($f.hive_loaded) {
        $kids = @(Get-SubKeyNames "$ccs\Enum\VMBUS")
        $f.vmbus_children = $kids.Count
        $f.vmbus_child_names = @($kids | Select-Object -First 50)
        $childDetail = @()
        foreach ($k in ($kids | Select-Object -First 20)) {
            $childDetail += [ordered]@{
                id     = $k
                service = (Get-Val "$ccs\Enum\VMBUS\$k" 'Service').value
                desc   = (Get-Val "$ccs\Enum\VMBUS\$k" 'DeviceDesc').value
                class  = (Get-Val "$ccs\Enum\VMBUS\$k" 'ClassGUID').value
            }
        }
        $f.vmbus_child_detail = $childDetail

        $acpiKids = @(Get-SubKeyNames "$ccs\Enum\ACPI\VMBus")
        $f.acpi_vmbus = [ordered]@{
            key_present = (@(& reg query "$HiveKey\$ccs\Enum\ACPI\VMBus" 2>$null).Count -gt 0)
            children    = $acpiKids.Count
            child_names = @($acpiKids | Select-Object -First 20)
            problem     = (Get-Val "$ccs\Enum\ACPI\VMBus" 'ProblemCode').value
            service     = (Get-Val "$ccs\Enum\ACPI\VMBus" 'Service').value
            desc        = (Get-Val "$ccs\Enum\ACPI\VMBus" 'DeviceDesc').value
        }

        # --- PnP device tree: which devices actually ATTACHED (synthetic HID / mouse / keyboard).
        # Offline hard evidence for "the synthetic input stack is live": mouse/keyboard class
        # instances, Enum\HID children, and the Service that owns each VMBus child device.
        function Get-EnumInstances([string]$sub) {
            $rows = @()
            foreach ($id in @(Get-SubKeyNames $sub)) {
                $insts = @(Get-SubKeyNames "$sub\$id")
                if ($insts.Count -eq 0) { continue }
                foreach ($inst in $insts) {
                    $rows += [ordered]@{
                        device_id  = $id
                        instance   = $inst
                        service    = (Get-Val "$sub\$id\$inst" 'Service').value
                        driver     = (Get-Val "$sub\$id\$inst" 'Driver').value
                        desc       = (Get-Val "$sub\$id\$inst" 'DeviceDesc').value
                        class_guid = (Get-Val "$sub\$id\$inst" 'ClassGUID').value
                    }
                }
            }
            return $rows
        }
        function Get-ClassInstances([string]$guidKey) {
            $rows = @()
            foreach ($i in @(Get-SubKeyNames $guidKey)) {
                if ($i -notmatch '^\d{4}$') { continue }
                $rows += [ordered]@{
                    index   = $i
                    service = (Get-Val "$guidKey\$i" 'Service').value
                    driver  = (Get-Val "$guidKey\$i" 'Driver').value
                    desc    = (Get-Val "$guidKey\$i" 'DriverDesc').value
                    inf     = (Get-Val "$guidKey\$i" 'InfPath').value
                }
            }
            return $rows
        }
        $hidNodes = @(Get-EnumInstances "$ccs\Enum\HID")
        $mouseGuid = '{4d36e96f-e325-11ce-bfc1-08002be10318}'
        $kbdGuid = '{4d36e96b-e325-11ce-bfc1-08002be10318}'
        $hidClassGuid = '{745a17a0-74d3-11d0-b6fe-00a0c90f57da}'
        $mouseInst = @(Get-ClassInstances "$ccs\Control\Class\$mouseGuid")
        $kbdInst = @(Get-ClassInstances "$ccs\Control\Class\$kbdGuid")
        $hidClassInst = @(Get-ClassInstances "$ccs\Control\Class\$hidClassGuid")
        $f.pnp = [ordered]@{
            enum_hid = [ordered]@{
                key_present  = (@(& reg query "$HiveKey\$ccs\Enum\HID" 2>$null).Count -gt 0)
                device_count = (@(Get-SubKeyNames "$ccs\Enum\HID")).Count
                instances    = @($hidNodes | Select-Object -First 20)
            }
            vmbus_instances = @((Get-EnumInstances "$ccs\Enum\VMBUS") | Select-Object -First 30)
            mouse_class     = [ordered]@{ guid = $mouseGuid; count = $mouseInst.Count; instances = $mouseInst }
            keyboard_class  = [ordered]@{ guid = $kbdGuid; count = $kbdInst.Count; instances = $kbdInst }
            hidclass_class  = [ordered]@{ guid = $hidClassGuid; count = $hidClassInst.Count; instances = $hidClassInst }
        }
        $f.counts = [ordered]@{
            vmbus_children = $kids.Count
            vmbus_instances = @($f.pnp.vmbus_instances).Count
            hid_instances = $hidNodes.Count
            mouse_instances = $mouseInst.Count
            keyboard_instances = $kbdInst.Count
            hidclass_instances = $hidClassInst.Count
        }

        $svcNames = @(
            @{ n = 'vmbus'; req = $true }, @{ n = 'storvsc'; req = $true },
            @{ n = 'vmgid'; req = $true }, @{ n = 'hyperkbd'; req = $true },
            @{ n = 'vmbushid'; req = $false }, @{ n = 'cdrom'; req = $false }
        )
        $allSvcKeys = @(Get-SubKeyNames "$ccs\Services")
        $perSvc = @()
        foreach ($s in $svcNames) {
            $sub = "$ccs\Services\$($s.n)"
            $present = $allSvcKeys -contains $s.n
            $row = [ordered]@{
                name        = $s.n
                required    = $s.req
                present     = $present
                start       = (Get-Val $sub 'Start').value
                start_kind  = (Get-Val $sub 'Start').kind
                type        = (Get-Val $sub 'Type').value
                image_path  = (Get-Val $sub 'ImagePath').value
                group       = (Get-Val $sub 'Group').value
                display_name = (Get-Val $sub 'DisplayName').value
                error_control = (Get-Val $sub 'ErrorControl').value
            }
            $perSvc += $row
        }
        $f.per_service = $perSvc
    } else {
        $f.vmbus_children = $null
        $f.per_service = @()
    }

    # --- driver files (required=true drives the DRIVER_FILES_MISSING reason code)
    $filesToHash = @(
        @{ rel = 'Windows\System32\drivers\vmbus.sys'; req = $true },
        @{ rel = 'Windows\System32\drivers\storvsc.sys'; req = $true },
        @{ rel = 'Windows\System32\drivers\vmgid.sys'; req = $true },
        @{ rel = 'Windows\System32\drivers\hyperkbd.sys'; req = $true },
        @{ rel = 'Windows\System32\drivers\VMBusHID.sys'; req = $true },
        @{ rel = 'Windows\System32\drivers\cdrom.sys'; req = $true },
        @{ rel = 'Windows\System32\vmbuspipe.dll'; req = $true },
        @{ rel = 'Windows\System32\drivers\vmstorfl.sys'; req = $false },
        @{ rel = 'Windows\System32\drivers\mshidkmdf.sys'; req = $false }
    )
    $df = @()
    foreach ($e in $filesToHash) {
        $rel = $e.rel
        $p = Join-Path "${volRoot}:\" $rel
        $ex = Test-Path -LiteralPath $p
        $df += [ordered]@{
            path     = $rel
            required = $e.req
            exists   = $ex
            size     = if ($ex) { (Get-Item -LiteralPath $p).Length } else { 0 }
            sha256   = if ($ex) { Get-FileSha256 $p } else { $null }
            version  = if ($ex) { try { (Get-Item -LiteralPath $p).VersionInfo.FileVersion } catch { $null } } else { $null }
        }
    }
    $f.driver_files = $df
    $f.cdrom_ok = (@($df | Where-Object { $_.path -like '*cdrom.sys' -and $_.exists }).Count -gt 0)

    # --- kernel / driver version identity: the overlay hypothesis is judged on these
    function Get-PeInfo([string]$p) {
        $ex = Test-Path -LiteralPath $p
        $o = [ordered]@{ path = $p; exists = $ex; size = 0; file_version = $null; product_version = $null; sha256 = $null }
        if ($ex) {
            $o.size = (Get-Item -LiteralPath $p).Length
            try {
                $vi = (Get-Item -LiteralPath $p).VersionInfo
                $o.file_version = $vi.FileVersion
                $o.product_version = $vi.ProductVersion
            } catch { }
            $o.sha256 = Get-FileSha256 $p
        }
        return $o
    }
    $f.kernel_versions = [ordered]@{
        ntoskrnl_exe = Get-PeInfo "$sysDir\System32\ntoskrnl.exe"
        hal_dll      = Get-PeInfo "$sysDir\System32\hal.dll"
        win32k_sys   = Get-PeInfo "$sysDir\System32\win32k.sys"
        win32kbase   = Get-PeInfo "$sysDir\System32\win32kbase.sys"
        win32kfull   = Get-PeInfo "$sysDir\System32\win32kfull.sys"
        ci_dll       = Get-PeInfo "$sysDir\System32\ci.dll"
        winload_exe  = Get-PeInfo "$sysDir\System32\winload.exe"
    }
    $f.driver_versions = [ordered]@{
        vmbus        = Get-PeInfo (Join-Path $drvDir 'vmbus.sys')
        storvsc      = Get-PeInfo (Join-Path $drvDir 'storvsc.sys')
        VMBusHID     = Get-PeInfo (Join-Path $drvDir 'VMBusHID.sys')
        hyperkbd     = Get-PeInfo (Join-Path $drvDir 'hyperkbd.sys')
        vmgid        = Get-PeInfo (Join-Path $drvDir 'vmgid.sys')
        vmbuspipe    = Get-PeInfo "$sysDir\System32\vmbuspipe.dll"
    }

    # --- ntbtlog
    $ntb = Join-Path $sysDir 'ntbtlog.txt'
    $ntbObj = [ordered]@{ present = (Test-Path -LiteralPath $ntb); path = $ntb; line_count = 0; hits = @(); driver_hits = @() }
    if ($ntbObj.present) {
        $lines = @(Get-Content -LiteralPath $ntb -ErrorAction SilentlyContinue)
        $ntbObj.line_count = $lines.Count
        $pattern = '(?i)(vmbus|storvsc|vmgid|hyperkbd|cdrom|vmstorfl)'
        # Localised (zh-CN) keywords are rebuilt from code points on purpose: this file is kept
        # pure ASCII because PowerShell 5.1 decodes a BOM-less .ps1 with the ANSI code page and
        # would corrupt literal non-ASCII text (observed: regex "not enough )'s").
        $kwNotZh = [string]([char]0x672A) + [char]0x52A0 + [char]0x8F7D                        # not loaded
        $kwCannotZh = [string]([char]0x65E0) + [char]0x6CD5 + [char]0x52A0 + [char]0x8F7D      # cannot load
        $kwFailZh = [string]([char]0x5931) + [char]0x8D25                                      # failed
        $kwLoadedZh = [string]([char]0x5DF2) + [char]0x52A0 + [char]0x8F7D                    # loaded
        foreach ($l in $lines) {
            if ($l -match $pattern) {
                # BOOTLOG_NOT_LOADED contains the substring "loaded", so the negative test must
                # win. This exact line shape is the project's primary failure evidence:
                #   BOOTLOG_NOT_LOADED \SystemRoot\SysWow64\drivers\vmbus.sys
                $isNot = ($l -match '(?i)(BOOTLOG_NOT_LOADED|did not load|not loaded|failed)') -or
                         $l.Contains($kwNotZh) -or $l.Contains($kwCannotZh) -or $l.Contains($kwFailZh)
                $isLoad = (-not $isNot) -and (($l -match '(?i)(BOOTLOG_LOADED|loaded)') -or $l.Contains($kwLoadedZh))
                $row = [ordered]@{
                    raw    = $l.Trim()
                    status = if ($isNot) { 'NOT_LOADED' } elseif ($isLoad) { 'LOADED' } else { 'UNKNOWN' }
                    driver = if ($l -match '([^\\\s]+\.sys)') { $Matches[1] } else { $null }
                }
                $ntbObj.hits += $row
            }
        }
        # distinct load targets: which path the kernel actually tried, per status
        $targets = @{}
        foreach ($h in $ntbObj.hits) {
            $p = $h.raw
            if ($p -match '^(?i:BOOTLOG_(?i:NOT_)?LOADED)\s+(.+)$') { $p = $Matches[1] }
            $key = ('{0}|{1}' -f $h.status, $p)
            if ($targets.ContainsKey($key)) { $targets[$key]++ } else { $targets[$key] = 1 }
        }
        $ntbObj.load_targets = @($targets.GetEnumerator() | ForEach-Object {
            $sp = $_.Key -split '\|', 2
            [ordered]@{ status = $sp[0]; path = $sp[1]; count = $_.Value }
        } | Sort-Object status, path)
        $ntbObj.driver_hits = @($ntbObj.hits | Select-Object -First 100)
        try {
            Copy-Item -LiteralPath $ntb -Destination (Join-Path $RunDir 'guest_ntbtlog.txt') -Force -ErrorAction SilentlyContinue
        } catch { }
    }
    $f.ntbtlog = $ntbObj

    # --- evidence copies
    foreach ($ev in @('INF\setupapi.dev.log', 'INF\setupapi.app.log')) {
        $p = Join-Path $sysDir $ev
        if (Test-Path -LiteralPath $p) {
            try { Copy-Item -LiteralPath $p -Destination (Join-Path $RunDir ('guest_' + (Split-Path $ev -Leaf))) -Force -ErrorAction SilentlyContinue } catch { }
        }
    }
    return $f
}

# ---------------------------------------------------------------- watchdog
$script:Head = $null
try {

    # ---------------- 0. preconditions
    LogStep '0 preconditions'
    if ($Mode -eq 'deploy' -and -not (Test-Path -LiteralPath $WimPath)) {
        throw "WIM not found: $WimPath"
    }
    if ($Mode -eq 'patch' -and -not (Test-Path -LiteralPath $PatchedVhd)) {
        throw "PatchedVhd not found: $PatchedVhd"
    }
    if ($PatchManifest -and -not (Test-Path -LiteralPath $PatchManifest)) {
        throw "PatchManifest not found: $PatchManifest"
    }
    if ($OverlayFrom -and -not (Test-Path -LiteralPath $OverlayFrom)) {
        throw "OverlayFrom not found: $OverlayFrom"
    }
    $protected = @(
        (Join-Path $Root 'images\Win10Lite.esd'),
        (Join-Path $Root 'work\install.wim'),
        (Join-Path $Root 'work\Win10LiteTest.vhdx'),
        (Join-Path $Root 'work\DonorCtrl.vhdx')
    )
    if ((@($protected | Where-Object { $_ -eq $ActiveVhd })).Count -gt 0) {
        throw "refusing to deploy onto protected artifact: $ActiveVhd"
    }
    $head = [ordered]@{
        wim      = [ordered]@{ path = $WimPath; exists = (Test-Path -LiteralPath $WimPath); size = (Get-FileSize $WimPath); sha256 = $null }
        vhd      = [ordered]@{ path = $ActiveVhd; exists = (Test-Path -LiteralPath $ActiveVhd); size = (Get-FileSize $ActiveVhd); sha256_before = $null; sha256_after = $null; created = $false }
    }
    if ($Mode -eq 'deploy') {
        Log 'hashing WIM (sha256)...'
        $head.wim.sha256 = Get-FileSha256 $WimPath
        Log "wim sha256=$($head.wim.sha256)"
    }
    $script:Head = $head

    # ---------------- 1. VM + disk identity
    LogStep '1 VM config / path validity'
    if (-not (Ensure-DiskFile)) { throw "disk unavailable: $ActiveVhd" }
    $script:Head.vhd.created = $script:Rollback.vhd_created_by_cycle
    $script:Head.vhd.exists = (Test-Path -LiteralPath $ActiveVhd)
    $script:Head.vhd.size = (Get-FileSize $ActiveVhd)
    Log "vhd now: exists=$($script:Head.vhd.exists) size=$($script:Head.vhd.size)"
    if (-not (Ensure-VmOff 'pre-flight')) { throw 'VM will not stop' }
    if (-not (Ensure-Vm)) { throw "VM $VmName unavailable" }
    if (-not (Clear-Snapshots)) { throw 'snapshots could not be cleared (format would corrupt NTFS)' }
    if (-not (Repair-VmPaths)) { throw 'VM path repair failed' }
    Write-JsonFile (Join-Path $RunDir 'rollback.txt.json') $script:Rollback
    Log "rollback facts -> $(Join-Path $RunDir 'rollback.txt.json')"

    $vhdInfo = Get-VHD -Path $ActiveVhd -ErrorAction SilentlyContinue
    if ($vhdInfo) {
        Log "vhd: type=$($vhdInfo.VhdType) size=$([math]::Round($vhdInfo.Size/1GB,1))GB file=$([math]::Round((Get-FileSize $ActiveVhd)/1GB,2))GB parent='$($vhdInfo.ParentPath)'"
        if ($vhdInfo.ParentPath) { Log 'WARN differencing disk: parent chain present' }
        $script:Head.vhd.type = $vhdInfo.VhdType.ToString()
        $script:Head.vhd.size_bytes = $vhdInfo.Size
    }
    Log 'hashing VHDX before (sha256)...'
    $script:Head.vhd.sha256_before = Get-FileSha256 $ActiveVhd
    Log "vhd sha256_before=$($script:Head.vhd.sha256_before)"

    # ---------------- 2. deploy / patch
    $deployRes = $null
    $patchRes = $null
    $overlayRes = $null
    if ($Mode -eq 'deploy') {
        LogStep '2 clean deploy'
        $vhd = Mount-Guest
        if (-not $vhd) { throw "cannot mount $ActiveVhd" }
        try {
            $disk = $vhd | Get-Disk
            Log "disk=$($disk.Number) size=$([math]::Round($disk.Size/1GB,1))GB partitionStyle=$($disk.PartitionStyle)"
            if ($disk.PartitionStyle -eq 'RAW') {
                Log 'disk is RAW -> initialising MBR + single NTFS partition'
                Initialize-Disk -Number $disk.Number -PartitionStyle MBR -ErrorAction Stop | Out-Null
                $part = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter -ErrorAction Stop
                Start-Sleep -Seconds 2
                $letter = $part.DriveLetter
                if (-not $letter) { $letter = Get-VolumeLetter $disk -Assign }
            } else {
                $letter = Get-VolumeLetter $disk -Assign
            }
            if (-not $letter) { throw 'no drive letter could be assigned' }
            Log "guest volume = ${letter}:"
            Time-It 'deploy' { $script:DeployResult = Invoke-Deploy $letter }
            $deployRes = $script:DeployResult
            if ($PatchManifest) {
                LogStep '2b patch manifest on deployed volume'
                Time-It 'patch' { $script:PatchResult = Apply-PatchManifest "${letter}:" $PatchManifest }
                $patchRes = $script:PatchResult
            }
            if ($OverlayFrom) {
                LogStep "2c overlay from $OverlayFrom"
                Time-It 'overlay' { $script:OverlayResult = Apply-OverlaySet $letter $OverlayFrom $OverlayAllowBootFiles }
                $overlayRes = $script:OverlayResult
            }
            Clear-StaleNtbtlog $letter
        } finally { Dismount-Guest }
    } else {
        LogStep '2 patch existing disk (-PatchedVhd)'
        $vhd = Mount-Guest
        if (-not $vhd) { throw "cannot mount $PatchedVhd" }
        try {
            $disk = $vhd | Get-Disk
            $letter = Get-VolumeLetter $disk
            if (-not $letter) { throw 'no drive letter on patched disk' }
            Log "guest volume = ${letter}:"
            if (-not (Test-Path "${letter}:\Windows")) { throw "no \Windows on $PatchedVhd" }
            if ($EnableBootlog) {
                $bcd = "${letter}:\Boot\BCD"
                if (Test-Path -LiteralPath $bcd) {
                    $r = & bcdedit /store $bcd /set '{default}' bootlog on 2>&1
                    Log "bcdedit bootlog exit=$LASTEXITCODE"
                }
            }
            Time-It 'patch' { $script:PatchResult = Apply-PatchManifest "${letter}:" $PatchManifest }
            $patchRes = $script:PatchResult
            if ($OverlayFrom) {
                LogStep "2c overlay from $OverlayFrom"
                Time-It 'overlay' { $script:OverlayResult = Apply-OverlaySet $letter $OverlayFrom $OverlayAllowBootFiles }
                $overlayRes = $script:OverlayResult
            }
            Clear-StaleNtbtlog $letter
        } finally { Dismount-Guest }
    }
    if ($Mode -eq 'deploy' -and -not ($deployRes -and $deployRes.deployed)) { throw 'deploy failed' }
    if ($patchRes -and $patchRes.errors.Count -gt 0 -and -not $patchRes.applied) {
        Log 'patch manifest produced no applied change and reported errors'
    }

    # ---------------- 3. boot
    $boot = [ordered]@{
        attempted = $false; desktop_reached = $false; seconds_to_desktop = $null
        seconds_to_first_desktop = $null; boot_ok = $false
        screen_class_last = $null; screen_png = $null; samples = @(); heartbeat = $null; uptime_sec = $null
        uptime_note = 'informational only; without a working guest heartbeat Hyper-V uptime can lag a reboot'
        stable_frames = $DesktopStableFrames; timeout_sec = $BootTimeoutSec
    }
    if (-not $NoBoot) {
        LogStep '3 boot'
        $boot.attempted = $true
        if (-not (Ensure-VmOff 'before boot')) { throw 'VM will not stop before boot' }
        $bootSw = [Diagnostics.Stopwatch]::StartNew()
        Start-VM -Name $VmName -ErrorAction Stop
        Log "Start-VM issued; polling every ${PollSec}s up to ${BootTimeoutSec}s (desktop heuristic: colors>=$DesktopMinColors std>=$DesktopMinStd nonblack>=$DesktopMinNonBlack x$DesktopStableFrames frames)"
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $idx = 0
        $consecutive = 0
        while ($sw.Elapsed.TotalSeconds -lt $BootTimeoutSec) {
            Start-Sleep -Seconds $PollSec
            $idx++
            $cap = $null
            if ($CaptureScreen) { $cap = Capture-VmScreen $idx }
            $cls = if ($cap) { Get-DesktopVerdict $cap.stats } else { 'capture_failed' }
            $t = [math]::Round($sw.Elapsed.TotalSeconds, 0)
            $row = [ordered]@{ t_sec = $t; screen_class = $cls; capture = $cap }
            $boot.samples += $row
            if ($cls -eq 'desktop') { $consecutive++ } else { $consecutive = 0 }
            if ($cls -eq 'desktop' -and $null -eq $boot.seconds_to_first_desktop) {
                # First sighting is informational: the image is known to flap (desktop -> spinner ->
                # desktop) while first-logon work finishes, so boot_ok still needs stable frames.
                $boot.seconds_to_first_desktop = $t
                Log "first desktop-classified frame at ${t}s"
            }
            Log ("sample {0} t={1}s class={2}{3}" -f $idx, $t, $cls, $(if ($cap -and $cap.stats) { " colors=$($cap.stats.colors) std=$($cap.stats.std_lum) nonblack=$($cap.stats.nonblack_ratio)" } else { " err=$($cap.error)" }))
            if ($consecutive -ge $DesktopStableFrames) {
                $boot.desktop_reached = $true
                $boot.seconds_to_desktop = $t
                $boot.screen_class_last = 'desktop'
                if ($cap -and $cap.png) {
                    $finalPng = Join-Path $RunDir 'screen.png'
                    Copy-Item -LiteralPath $cap.png -Destination $finalPng -Force
                    $boot.screen_png = $finalPng
                }
                Log "desktop reached at ${t}s"
                break
            }
            $vmState = (Get-VM -Name $VmName).State
            if ($vmState -eq 'Off') { Log "WARN VM powered off during boot at ${t}s"; break }
        }
        if (-not $boot.desktop_reached) {
            $last = $boot.samples | Select-Object -Last 1
            if ($last) {
                $boot.screen_class_last = $last.screen_class
                if ($last.capture -and $last.capture.png) {
                    $finalPng = Join-Path $RunDir 'screen.png'
                    Copy-Item -LiteralPath $last.capture.png -Destination $finalPng -Force
                    $boot.screen_png = $finalPng
                }
            }
            Log "desktop NOT reached within ${BootTimeoutSec}s (last class=$($boot.screen_class_last))"
        }
        try {
            $is = Get-VMIntegrationService -VMName $VmName -Name 'Heartbeat' -ErrorAction SilentlyContinue
            $boot.heartbeat = if ($is) { [ordered]@{ enabled = $is.Enabled; status = $is.PrimaryStatusDescription } } else { $null }
        } catch { }
        try {
            $boot.uptime_sec = [math]::Round(((Get-VM -Name $VmName).Uptime).TotalSeconds, 0)
        } catch { }
        $boot.boot_ok = [bool]$boot.desktop_reached
        Log "heartbeat=$($boot.heartbeat.status) uptime=$($boot.uptime_sec)s"

        LogStep '4 stop VM'
        Stop-VM -Name $VmName -Force -ErrorAction SilentlyContinue
        if (-not (Wait-VmOff 180)) { throw 'VM did not reach Off after stop' }
        $bootSw.Stop()
        $script:Timings['boot'] = [math]::Round($bootSw.Elapsed.TotalSeconds, 1)
        Log "timing boot = $($script:Timings['boot'])s"
        Start-Sleep -Seconds 3
    } else {
        LogStep '3-4 boot skipped (-NoBoot)'
    }

    # ---------------- 5. offline forensics
    LogStep '5 offline forensics'
    $forensics = $null
    $vhd2 = Mount-Guest -ReadOnly
    if (-not $vhd2) {
        Log 'read-only mount failed; retrying writable'
        $vhd2 = Mount-Guest
    }
    if (-not $vhd2) { throw 'cannot mount disk for forensics' }
    try {
        $disk = $vhd2 | Get-Disk
        $letter = Get-VolumeLetter $disk -Assign
        if (-not $letter) { throw 'no drive letter for forensics' }
        Log "guest volume = ${letter}:"
        Time-It 'forensics' { $script:ForensicResult = Collect-Forensics $letter }
        $forensics = $script:ForensicResult
    } finally {
        if ($script:HiveLoaded) { & reg unload $HiveKey 2>$null | Out-Null; Log "reg unload $HiveKey" ; $script:HiveLoaded = $false }
        Dismount-Guest
    }

    $script:Head.vhd.sha256_after = Get-FileSha256 $ActiveVhd
    $script:Head.vhd.size = (Get-FileSize $ActiveVhd)
    $script:Head.vhd.exists = (Test-Path -LiteralPath $ActiveVhd)
    Log "vhd sha256_after=$($script:Head.vhd.sha256_after) size=$($script:Head.vhd.size)"

    # ---------------- 6. verdict
    LogStep '6 verdict'
    $reasons = @()
    $bootOk = [bool]$boot.boot_ok
    if ($boot.attempted -and -not $bootOk) {
        $reasons += 'BOOT_NO_DESKTOP'
        if ($boot.screen_class_last -eq 'flat') { $reasons += 'BOOT_FLAT_SCREEN' }
        if ($boot.screen_class_last -eq 'black') { $reasons += 'BOOT_BLACK_SCREEN' }
    }
    $children = $forensics.vmbus_children
    if ($null -eq $children) { $reasons += 'HIVE_UNREADABLE' }
    elseif ($children -eq 0) { $reasons += 'VMBUS_NO_CHILDREN' }
    else { $reasons += 'VMBUS_CHILDREN_PRESENT' }

    $svcMissing = @($forensics.per_service | Where-Object { $_.required -and -not $_.present } | ForEach-Object { $_.name })
    if ($svcMissing.Count -gt 0) { $reasons += 'SERVICES_MISSING' }
    $svcNoImage = @($forensics.per_service | Where-Object { $_.required -and $_.present -and -not $_.image_path } | ForEach-Object { $_.name })
    if ($svcNoImage.Count -gt 0) { $reasons += 'SERVICE_IMAGEPATH_MISSING' }
    $dfMissing = @($forensics.driver_files | Where-Object { $_.required -and -not $_.exists } | ForEach-Object { $_.path })
    if ($dfMissing.Count -gt 0) { $reasons += 'DRIVER_FILES_MISSING' }
    if ($forensics.cdrom_ok) { $reasons += 'CDROM_OK' } else { $reasons += 'CDROM_MISSING' }
    $notLoaded = @($forensics.ntbtlog.hits | Where-Object { $_.status -eq 'NOT_LOADED' })
    # A driver that failed early and then loaded from the right path is NOT a failure: the Lite
    # image logs 32-bit SysWow64 attempts for vmbus.sys before the 64-bit load succeeds. Judge
    # resolution per required driver instead of "any NOT_LOADED line exists".
    $loadedHits = @($forensics.ntbtlog.hits | Where-Object { $_.status -eq 'LOADED' })
    $reqDriverNames = @('vmbus.sys', 'storvsc.sys', 'vmgid.sys', 'hyperkbd.sys')
    $unresolved = @($reqDriverNames | Where-Object {
        $d = $_
        (@($loadedHits | Where-Object { $_.driver -eq $d })).Count -eq 0 -and
        (@($notLoaded | Where-Object { $_.driver -eq $d })).Count -gt 0
    })
    $resolvedAfterRetry = @($reqDriverNames | Where-Object {
        $d = $_
        (@($loadedHits | Where-Object { $_.driver -eq $d })).Count -gt 0 -and
        (@($notLoaded | Where-Object { $_.driver -eq $d })).Count -gt 0
    })
    if ($unresolved.Count -gt 0) { $reasons += 'NTTBLOG_NOT_LOADED' }
    if ($resolvedAfterRetry.Count -gt 0) { $reasons += 'NTTBLOG_RESOLVED_AFTER_RETRY' }
    if ($forensics.ntbtlog.present -and $forensics.ntbtlog.hits.Count -gt 0) { $reasons += 'NTTBLOG_PRESENT' }
    if (-not $forensics.ntbtlog.present) { $reasons += 'NTTBLOG_ABSENT' }
    if ($patchRes -and $patchRes.errors.Count -gt 0) { $reasons += 'PATCH_ERRORS' }
    if ($patchRes -and $patchRes.applied) { $reasons += 'PATCH_APPLIED' }
    if ($overlayRes) {
        if ($overlayRes.errors -gt 0) { $reasons += 'OVERLAY_ERRORS' }
        if ($overlayRes.applied -gt 0) { $reasons += 'OVERLAY_APPLIED' }
        if ($overlayRes.identical -gt 0) { $reasons += 'OVERLAY_IDENTICAL_SKIPPED' }
        if ((@($overlayRes.skipped_files | Where-Object { $_.reason -eq 'boot_file_guard' })).Count -gt 0) {
            $reasons += 'OVERLAY_BOOT_FILES_SKIPPED'
        }
    }

    # Build coherence: the overlay hypothesis is "kernel replaced, Hyper-V guest drivers same build".
    # Compare only the build number (x.y.BUILD.rev) because revision drift inside one build is normal.
    function Get-BuildNum([string]$fv) {
        if ($fv -and $fv -match '(\d+)\.(\d+)\.(\d+)\.(\d+)') { return [int]$Matches[3] }
        return $null
    }
    $coherence = [ordered]@{
        kernel_build   = (Get-BuildNum $forensics.kernel_versions.ntoskrnl_exe.file_version)
        hal_build      = (Get-BuildNum $forensics.kernel_versions.hal_dll.file_version)
        vmbus_build    = (Get-BuildNum $forensics.driver_versions.vmbus.file_version)
        storvsc_build  = (Get-BuildNum $forensics.driver_versions.storvsc.file_version)
        vmbushid_build = (Get-BuildNum $forensics.driver_versions.VMBusHID.file_version)
        hyperkbd_build = (Get-BuildNum $forensics.driver_versions.hyperkbd.file_version)
        matches        = $false
    }
    $coherence.matches = [bool]($coherence.kernel_build -and $coherence.vmbus_build -and
                                $coherence.kernel_build -eq $coherence.vmbus_build)
    if ($coherence.matches) { $reasons += 'BUILD_COHERENT' }
    elseif ($coherence.kernel_build -and $coherence.vmbus_build) { $reasons += 'BUILD_MISMATCH' }

    # synthetic input stack evidence
    if ($forensics.counts) {
        if ($forensics.counts.hid_instances -gt 0) { $reasons += 'HID_ENUMERATED' }
        if ($forensics.counts.mouse_instances -gt 0) { $reasons += 'MOUSE_DEVICE_PRESENT' }
        if ($forensics.counts.keyboard_instances -gt 0) { $reasons += 'KEYBOARD_DEVICE_PRESENT' }
    }

    $status = 'FAIL'
    if ($bootOk -and $children -gt 0 -and $svcMissing.Count -eq 0 -and $unresolved.Count -eq 0) { $status = 'PASS' }
    $baselineMatch = ($bootOk -and $children -eq 0 -and $forensics.cdrom_ok)
    if ($baselineMatch) { $reasons += 'MATCHES_KNOWN_BASELINE' }

    $summary = switch ($status) {
        'PASS' { 'desktop reached, VMBus enumerated, drivers loaded' }
        default {
            if (-not $bootOk) { 'no desktop within timeout' }
            elseif ($children -eq 0) { 'desktop reached but VMBus enumerated no child devices (known Lite baseline)' }
            else { 'VMBus enumerated but services/drivers incomplete' }
        }
    }
    Log "verdict=$status reasons=$($reasons -join ',')"

    $verdictObj = [ordered]@{
        cycle_id         = $CycleId
        started_at       = $script:StartedAt.ToString('s')
        finished_at      = (Get-Date).ToString('s')
        elapsed_sec_total = [math]::Round($script:Timer.Elapsed.TotalSeconds, 1)
        mode             = $Mode
        vm_name          = $VmName
        wim              = $script:Head.wim
        vhd              = $script:Head.vhd
        patch            = $patchRes
        overlay          = $overlayRes
        deploy           = $deployRes
        kernel_versions  = $forensics.kernel_versions
        driver_versions  = $forensics.driver_versions
        build_coherence  = $coherence
        boot_ok          = $bootOk
        screen_png       = $boot.screen_png
        vmbus_children   = $children
        boot             = $boot
        offline          = $forensics
        per_service      = $forensics.per_service
        ntbtlog_hits     = $forensics.ntbtlog.hits
        verdict          = [ordered]@{
            status         = $status
            reason_codes   = $reasons
            summary        = $summary
            baseline_match = $baselineMatch
        }
        timings          = $script:Timings
        artifacts        = [ordered]@{
            run_dir   = $RunDir
            cycle_log = $LogPath
            out_json  = $OutJson
            samples   = $SamplesDir
            rollback  = (Join-Path $RunDir 'rollback.txt.json')
        }
        rollback         = $script:Rollback
    }
    Write-JsonFile $OutJson $verdictObj
    Log "wrote $OutJson"

    # human one-liner + history
    $human = @(
        "cycle      : $CycleId ($Mode) vm=$VmName"
        ('boot       : ok={0} desktop_at={1}s first_desktop={2}s screen={3} png={4}' -f $bootOk, $boot.seconds_to_desktop, $boot.seconds_to_first_desktop, $boot.screen_class_last, $boot.screen_png)
        "vmbus      : children=$children names=$(if ($forensics.vmbus_child_names) { $forensics.vmbus_child_names -join ',' } else { '-' })"
        "services   : $(($forensics.per_service | ForEach-Object { "$($_.name)=$(if ($_.present) { "S$($_.start)" } else { 'absent' })" }) -join ' ')"
        "drivers    : missing=$(if ($dfMissing.Count) { $dfMissing -join ',' } else { 'none' }) cdrom_ok=$($forensics.cdrom_ok)"
        "versions   : ntoskrnl=$($forensics.kernel_versions.ntoskrnl_exe.file_version) vmbus=$($forensics.driver_versions.vmbus.file_version) storvsc=$($forensics.driver_versions.storvsc.file_version)"
        "coherence  : kernel_build=$($coherence.kernel_build) vmbus_build=$($coherence.vmbus_build) matches=$($coherence.matches)"
        "ntbtlog    : present=$($forensics.ntbtlog.present) hits=$($forensics.ntbtlog.hits.Count) not_loaded=$($notLoaded.Count) unresolved=$(if ($unresolved.Count) { $unresolved -join ',' } else { 'none' })"
        "ntbtlog tgt: $((@($forensics.ntbtlog.load_targets) | ForEach-Object { "$($_.status):$($_.path)" }) -join ' | ')"
        "overlay    : $(if ($overlayRes) { "applied=$($overlayRes.applied) identical=$($overlayRes.identical) errors=$($overlayRes.errors) skipped=$($overlayRes.skipped) root=$($overlayRes.root)" } else { 'none' })"
        "pnp        : hid=$($forensics.counts.hid_instances) mouse=$($forensics.counts.mouse_instances) kbd=$($forensics.counts.keyboard_instances) hidclass=$($forensics.counts.hidclass_instances) vmbus_inst=$($forensics.counts.vmbus_instances)"
        "verdict    : $status [$($reasons -join ',')]"
        "elapsed    : $([math]::Round($script:Timer.Elapsed.TotalSeconds,1))s timings=$(($script:Timings.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)s" }) -join ' ')"
    )
    $summaryPath = Join-Path $RunDir 'summary.txt'
    [IO.File]::WriteAllText($summaryPath, ($human -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    foreach ($l in $human) { Log $l }
    Add-Content -LiteralPath (Join-Path $HarnessDir 'history.log') -Encoding UTF8 -Value (
        '{0} cycle={1} mode={2} vm={3} boot_ok={4} children={5} verdict={6} elapsed={7}s out={8}' -f
        (Get-Date -Format s), $CycleId, $Mode, $VmName, $bootOk, $children, $status, [math]::Round($script:Timer.Elapsed.TotalSeconds, 1), $OutJson)

    Write-JsonFile $lastRun ([ordered]@{
        cycle_id = $CycleId; status = 'done'; verdict = $status; boot_ok = $bootOk; vmbus_children = $children
        finished_at = (Get-Date).ToString('s'); out_json = $OutJson; log = $LogPath; run_dir = $RunDir; vm_name = $VmName
        elapsed_sec = [math]::Round($script:Timer.Elapsed.TotalSeconds, 1)
    })

    if ($boot.screen_png) { Log "screen: $($boot.screen_png)" }
    exit 0

} catch {
    $msg = $_.Exception.Message
    Log "FATAL: $msg"
    Log ($_.ScriptStackTrace)
    try {
        if ($script:HiveLoaded) { & reg unload $HiveKey 2>$null | Out-Null }
    } catch { }
    try { Dismount-Guest } catch { }
    try {
        Write-JsonFile $OutJson ([ordered]@{
            cycle_id      = $CycleId
            started_at    = $script:StartedAt.ToString('s')
            finished_at   = (Get-Date).ToString('s')
            mode          = $Mode
            vm_name       = $VmName
            harness_error = $msg
            wim           = if ($script:Head) { $script:Head.wim } else { $null }
            vhd           = if ($script:Head) { $script:Head.vhd } else { $null }
            verdict       = [ordered]@{ status = 'FAIL'; reason_codes = @('HARNESS_ERROR'); summary = $msg }
            timings       = $script:Timings
            artifacts     = [ordered]@{ run_dir = $RunDir; cycle_log = $LogPath; out_json = $OutJson; rollback = (Join-Path $RunDir 'rollback.txt.json') }
            rollback      = $script:Rollback
        })
    } catch { }
    Write-JsonFile $lastRun ([ordered]@{
        cycle_id = $CycleId; status = 'error'; error = $msg; out_json = $OutJson; log = $LogPath; run_dir = $RunDir
        finished_at = (Get-Date).ToString('s')
    })
    exit 3
}