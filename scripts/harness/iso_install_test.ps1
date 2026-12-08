# iso_install_test.ps1 - end-to-end acceptance for work\out\Win10Lite-HyperV-x64.iso on Gen1.
#
# Phases:
#   1 fresh Gen1 VM + empty 40GB VHDX + DVD -> ISO (boot order CD first, nothing else attached)
#   2 unattended install; poll screens; on first guest reboot DETACH the DVD so the next boot
#     comes from the disk, not the ISO
#   3 pure-disk boot (DVD empty, IDE first) and desktop confirmation
#   4 offline forensics on the installed disk (VMBUS children, mouse/HID, drivers, ntbtlog)
#
# Output: <OutDir>\verdict.json, summary.txt, cycle.log, screens\*.png, guest_panther\*
[CmdletBinding()]
param(
    [string]$IsoPath,
    [string]$VmName = 'Win10LiteIso',
    [string]$VhdPath,
    [string]$OutDir,
    [int]$InstallTimeoutSec = 2400,
    [int]$BootTimeoutSec = 360,
    [int]$PollSec = 20,
    [bool]$RecreateDisk = $true,
    [double]$DesktopMinColors = 40,
    [double]$DesktopMinStd = 20,
    [double]$DesktopMinNonBlack = 0.10
)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
Import-Module Hyper-V -ErrorAction SilentlyContinue

$Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
function ResolveP([string]$p, [string]$def) {
    if ([string]::IsNullOrWhiteSpace($p)) { $p = $def }
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $Root $p }
    return [IO.Path]::GetFullPath($p)
}
$IsoPath = ResolveP $IsoPath 'work\out\Win10Lite-HyperV-x64.iso'
$VhdPath = ResolveP $VhdPath 'work\harness\disks\Win10LiteIso.vhdx'
$OutDir = ResolveP $OutDir 'work\harness\runs\iso_install'
$ScreensDir = Join-Path $OutDir 'screens'
$PyPath = Join-Path $PSScriptRoot 'rgb565_to_png.py'
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
New-Item -ItemType Directory -Path $ScreensDir -Force | Out-Null

$LogPath = Join-Path $OutDir 'cycle.log'
$script:StartedAt = Get-Date
$script:Sw = [Diagnostics.Stopwatch]::StartNew()
$HiveName = 'ISOINST_SYS'
function Log($m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 }
function Sha([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
function Sz([string]$p) { if (Test-Path -LiteralPath $p) { (Get-Item -LiteralPath $p).Length } else { 0 } }
function WJ([string]$p, $o) { [IO.File]::WriteAllText($p, ($o | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false))) }

"=== iso install test $(Get-Date -Format s) ===" | Out-File $LogPath -Encoding UTF8
Log "iso=$IsoPath vm=$VmName vhd=$VhdPath out=$OutDir"
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
Log "elevated=$admin"
if (-not $admin) { Log 'FATAL not elevated'; exit 2 }
if (-not (Test-Path -LiteralPath $IsoPath)) { Log 'FATAL iso missing'; exit 2 }

$report = [ordered]@{
    started_at = (Get-Date).ToString('s'); iso = $null; vm = $VmName; vhd = $VhdPath
    phase = 'init'; install = $null; disk_boot = $null; offline = $null
    verdict = [ordered]@{ status = 'FAIL'; reason_codes = @(); summary = '' }
    screens = @(); timings = [ordered]@{}
}

# ---------------- 0. ISO identity
$isoHash = Sha $IsoPath
$report.iso = [ordered]@{ path = $IsoPath; size = (Sz $IsoPath); sha256 = $isoHash }
Log "iso size=$($report.iso.size) sha256=$isoHash"

function Wait-Off([int]$t = 180) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $t) {
        $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
        if (-not $vm) { return $true }
        if ($vm.State -eq 'Off') { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}
function Ensure-Off([string]$why) {
    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if (-not $vm) { return $true }
    if ($vm.State -ne 'Off') { Log "stopping VM ($why)"; Stop-VM -Name $VmName -Force -ErrorAction SilentlyContinue; return (Wait-Off 180) }
    return $true
}
function Capture([string]$tag, [int]$idx) {
    $res = [ordered]@{ ok = $false; stats = $null; png = $null; error = $null }
    try {
        $cimVm = Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_ComputerSystem -Filter "ElementName='$VmName'" -ErrorAction Stop
        if (-not $cimVm) { $res.error = 'vm_not_in_cim'; return $res }
        $svc = Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_VirtualSystemManagementService -ErrorAction Stop
        $r = Invoke-CimMethod -InputObject $svc -MethodName GetVirtualSystemThumbnailImage -Arguments @{ TargetSystem = $cimVm; WidthPixels = [uint16]800; HeightPixels = [uint16]600 }
        if ($r.ReturnValue -ne 0) { $res.error = "wmi_$($r.ReturnValue)"; return $res }
        $raw = Join-Path $ScreensDir ("{0}_{1:D2}.raw" -f $tag, $idx)
        $png = Join-Path $ScreensDir ("{0}_{1:D2}.png" -f $tag, $idx)
        [IO.File]::WriteAllBytes($raw, [byte[]]$r.ImageData)
        $json = & 'D:\Software\Python\python.exe' $PyPath --raw $raw --w 800 --h 600 --out $png `
            --desktop-min-colors $DesktopMinColors --desktop-min-std $DesktopMinStd --desktop-min-nonblack $DesktopMinNonBlack 2>$null | Select-Object -Last 1
        if (-not $json) { $res.error = 'png_fail'; return $res }
        $st = $json | ConvertFrom-Json
        $res.stats = $st; $res.png = $png; $res.ok = $true
        Remove-Item -LiteralPath $raw -Force -ErrorAction SilentlyContinue
    } catch { $res.error = $_.Exception.Message }
    return $res
}
function Set-Dvd([string]$path) {
    $d = @(Get-VMDvdDrive -VMName $VmName)
    if ($d.Count -eq 0) { Add-VMDvdDrive -VMName $VmName -ControllerNumber 1 -ControllerLocation 0 -ErrorAction SilentlyContinue; $d = @(Get-VMDvdDrive -VMName $VmName) }
    foreach ($x in $d) {
        Set-VMDvdDrive -VMName $VmName -ControllerNumber $x.ControllerNumber -ControllerLocation $x.ControllerLocation -Path $path -ErrorAction SilentlyContinue
    }
    Log "DVD media -> '$(($(Get-VMDvdDrive -VMName $VmName) | ForEach-Object { $_.Path }) -join ',')'"
}

try {
    # ---------------- 1. fresh VM + empty disk
    Log '=== phase 1: fresh Gen1 VM + empty 40GB VHDX + ISO in DVD ==='
    if (-not (Ensure-Off 'pre-install')) { throw 'VM will not stop' }
    if ($RecreateDisk -and (Test-Path -LiteralPath $VhdPath)) { Remove-Item -LiteralPath $VhdPath -Force -ErrorAction Stop; Log "removed old disk $VhdPath" }
    if (-not (Test-Path -LiteralPath $VhdPath)) {
        New-VHD -Path $VhdPath -Dynamic -SizeBytes 40GB -ErrorAction Stop | Out-Null
        Log "created empty dynamic 40GB VHDX: $VhdPath"
    }
    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if (-not $vm) {
        New-VM -Name $VmName -Generation 1 -MemoryStartupBytes 2GB -VHDPath $VhdPath -Path 'C:\ProgramData\Microsoft\Windows\Hyper-V' -ErrorAction Stop | Out-Null
        Log 'VM created (Gen1, 2GB, 1 vCPU)'
    } else {
        $hd = @(Get-VMHardDiskDrive -VMName $VmName)
        if ($hd.Count -eq 0) { Add-VMHardDiskDrive -VMName $VmName -ControllerType IDE -ControllerNumber 0 -ControllerLocation 0 -Path $VhdPath }
        else { foreach ($x in $hd) { Set-VMHardDiskDrive -VMName $VmName -ControllerType $x.ControllerType -ControllerNumber $x.ControllerNumber -ControllerLocation $x.ControllerLocation -Path $VhdPath } }
        Log "VM reused, boot disk -> $VhdPath"
    }
    Set-VM -Name $VmName -AutomaticCheckpointsEnabled $false -AutomaticStartAction Nothing -AutomaticStopAction ShutDown -ErrorAction SilentlyContinue
    Set-VMProcessor -VMName $VmName -Count 1 -ErrorAction SilentlyContinue
    foreach ($snap in @(Get-VMSnapshot -VMName $VmName -ErrorAction SilentlyContinue)) { Remove-VMSnapshot -VMName $VmName -Name $snap.Name -ErrorAction SilentlyContinue }
    Set-Dvd $IsoPath
    Set-VMBios -VMName $VmName -StartupOrder @('CD', 'IDE', 'LegacyNetworkAdapter', 'Floppy') -ErrorAction SilentlyContinue
    Log "startup order -> $((@(Get-VMBios -VMName $VmName).StartupOrder) -join ',')"
    Log "autocheckpoints=$((Get-VM -Name $VmName).AutomaticCheckpointsEnabled) snapshots=$((@(Get-VMSnapshot -VMName $VmName -ErrorAction SilentlyContinue)).Count)"

    # ---------------- 2. unattended install
    Log '=== phase 2: boot ISO / unattended install ==='
    $report.phase = 'install'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Start-VM -Name $VmName -ErrorAction Stop
    $idx = 0
    $lastUptime = 0
    $rebootSeen = $false
    $desktopStreak = 0
    $installOk = $false
    while ($sw.Elapsed.TotalSeconds -lt $InstallTimeoutSec) {
        Start-Sleep -Seconds $PollSec
        $idx++
        $vmNow = Get-VM -Name $VmName -ErrorAction SilentlyContinue
        if (-not $vmNow) { Log 'VM disappeared'; break }
        $up = [math]::Round($vmNow.Uptime.TotalSeconds, 0)
        $cap = Capture 'install' $idx
        $cls = if ($cap.ok) { [string]$cap.stats.screen_class } else { "capfail:$($cap.error)" }
        $vsz = [math]::Round((Sz $VhdPath) / 1MB, 0)
        Log ("t={0}s class={1} uptime={2}s vhdx={3}MB reboot_seen={4}" -f [math]::Round($sw.Elapsed.TotalSeconds, 0), $cls, $up, $vsz, $rebootSeen)
        if ($cap.ok -and $cap.png) { $report.screens += [ordered]@{ phase = 'install'; t_sec = [math]::Round($sw.Elapsed.TotalSeconds, 0); png = $cap.png; screen_class = $cls } }

        # guest reboot => setup finished applying, next boot must come from the disk
        if ($up -lt ($lastUptime - 20)) {
            $rebootSeen = $true
            Log "guest reboot detected (uptime $lastUptime -> $up) -> DETACHING DVD and setting IDE first"
            Set-Dvd $null
            Set-VMBios -VMName $VmName -StartupOrder @('IDE', 'CD', 'LegacyNetworkAdapter', 'Floppy') -ErrorAction SilentlyContinue
        }
        $lastUptime = $up

        if ($rebootSeen -and $cls -eq 'desktop') { $desktopStreak++ } else { $desktopStreak = 0 }
        if ($desktopStreak -ge 2) { $installOk = $true; Log "desktop reached after install at $([math]::Round($sw.Elapsed.TotalSeconds,0))s"; break }
        if ($vmNow.State -eq 'Off') { Log 'VM powered off during install phase'; break }
    }
    $report.install = [ordered]@{
        attempted = $true; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 0); desktop_reached = $installOk
        reboot_seen = $rebootSeen; vhdx_bytes = (Sz $VhdPath); dvd = (@(Get-VMDvdDrive -VMName $VmName) | ForEach-Object { $_.Path }) -join ','
    }
    Log "install phase done: desktop=$installOk reboot_seen=$rebootSeen vhdx=$([math]::Round((Sz $VhdPath)/1GB,2))GB"

    # always detach the ISO before judging the disk
    if (Ensure-Off 'after install') { Set-Dvd $null; Set-VMBios -VMName $VmName -StartupOrder @('IDE', 'CD', 'LegacyNetworkAdapter', 'Floppy') -ErrorAction SilentlyContinue }

    # ---------------- 3. pure disk boot
    Log '=== phase 3: pure disk boot (DVD empty, IDE first) ==='
    $report.phase = 'disk_boot'
    $diskBootOk = $false
    if (Ensure-Off 'before disk boot') {
        Start-Sleep -Seconds 3
        Start-VM -Name $VmName -ErrorAction Stop
        $sw2 = [Diagnostics.Stopwatch]::StartNew()
        $j = 0
        $streak = 0
        while ($sw2.Elapsed.TotalSeconds -lt $BootTimeoutSec) {
            Start-Sleep -Seconds $PollSec
            $j++
            $cap = Capture 'disk_boot' $j
            $cls = if ($cap.ok) { [string]$cap.stats.screen_class } else { "capfail:$($cap.error)" }
            Log ("disk_boot t={0}s class={1}" -f [math]::Round($sw2.Elapsed.TotalSeconds, 0), $cls)
            if ($cap.ok -and $cap.png) { $report.screens += [ordered]@{ phase = 'disk_boot'; t_sec = [math]::Round($sw2.Elapsed.TotalSeconds, 0); png = $cap.png; screen_class = $cls } }
            if ($cls -eq 'desktop') { $streak++ } else { $streak = 0 }
            if ($streak -ge 2) { $diskBootOk = $true; break }
            if ((Get-VM -Name $VmName).State -eq 'Off') { Log 'VM powered off during disk boot'; break }
        }
        $report.disk_boot = [ordered]@{ attempted = $true; seconds = [math]::Round($sw2.Elapsed.TotalSeconds, 0); desktop_reached = $diskBootOk }
        Log "disk boot desktop=$diskBootOk"
        Stop-VM -Name $VmName -Force -ErrorAction SilentlyContinue
        if (-not (Wait-Off 180)) { throw 'VM did not reach Off after disk boot' }
        Start-Sleep -Seconds 3
    }

    # ---------------- 4. offline forensics
    Log '=== phase 4: offline forensics on installed disk ==='
    $report.phase = 'forensics'
    $f = [ordered]@{}
    $vhd = $null
    for ($i = 1; $i -le 8; $i++) {
        try { $vhd = Mount-VHD -Path $VhdPath -ReadOnly -Passthru -ErrorAction Stop; break } catch { Log "mount try $i failed: $($_.Exception.Message)"; Start-Sleep -Seconds 4 }
    }
    if (-not $vhd) { throw 'cannot mount installed disk read-only' }
    try {
        $disk = $vhd | Get-Disk
        $letter = $null
        $swl = [Diagnostics.Stopwatch]::StartNew()
        while ($swl.Elapsed.TotalSeconds -lt 60) {
            $parts = @($disk | Get-Partition -ErrorAction SilentlyContinue)
            $p = $parts | Where-Object { $_.DriveLetter } | Select-Object -First 1
            if ($p) { $letter = $p.DriveLetter; break }
            Start-Sleep -Seconds 2
        }
        if (-not $letter) { throw 'no drive letter on installed disk' }
        Log "installed volume = ${letter}:"
        $win = "${letter}:\Windows"
        $f.windows_present = Test-Path -LiteralPath $win
        $f.partitions = @($disk | Get-Partition -ErrorAction SilentlyContinue | ForEach-Object { [ordered]@{ num = $_.PartitionNumber; size_gb = [math]::Round($_.Size / 1GB, 2); letter = "$($_.DriveLetter)"; type = "$($_.Type)"; active = $_.IsActive } })
        $f.users = @(Get-ChildItem "${letter}:\Users" -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        $f.volume_root_entries = @(Get-ChildItem "${letter}:\" -Force -ErrorAction SilentlyContinue | Select-Object -First 25 | ForEach-Object { $_.Name })

        # Panther / setup logs survive on the installed system disk
        $panther = Join-Path $OutDir 'guest_panther'
        New-Item -ItemType Directory -Path $panther -Force | Out-Null
        foreach ($cand in @("$win\Panther", "${letter}:\`$WINDOWS.~BT\Sources\Panther", "${letter}:\`$Windows.~LS`$\Windows\Panther")) {
            if (Test-Path -LiteralPath $cand) {
                try { Copy-Item -LiteralPath $cand -Destination $panther -Recurse -Force -ErrorAction SilentlyContinue; Log "copied setup logs from $cand" } catch { Log "WARN copy $cand : $($_.Exception.Message)" }
            }
        }

        # drivers
        $drv = @('winhv.sys', 'vmbkmcl.sys', 'hvsocket.sys', 'vmbus.sys', 'storvsc.sys', 'vmgid.sys', 'hyperkbd.sys', 'VMBusHID.sys', 'cdrom.sys')
        $f.drivers = @()
        foreach ($n in $drv) {
            $p = Join-Path "$win\System32\drivers" $n
            $ex = Test-Path -LiteralPath $p
            $f.drivers += [ordered]@{ name = $n; exists = $ex; size = if ($ex) { (Get-Item -LiteralPath $p).Length } else { 0 }; version = if ($ex) { (Get-Item -LiteralPath $p).VersionInfo.FileVersion } else { $null } }
        }
        $icsvc = "$win\System32\icsvc.dll"
        $f.icsvc = [ordered]@{ exists = (Test-Path -LiteralPath $icsvc); size = (Sz $icsvc); version = if (Test-Path -LiteralPath $icsvc) { (Get-Item -LiteralPath $icsvc).VersionInfo.FileVersion } else { $null } }

        # registry
        & reg unload "HKLM\$HiveName" 2>$null | Out-Null
        $ld = & reg load "HKLM\$HiveName" "$win\System32\config\SYSTEM" 2>&1
        $f.hive_loaded = ($LASTEXITCODE -eq 0)
        Log "reg load exit=$LASTEXITCODE"
        if ($f.hive_loaded) {
            $hk = "HKLM\$HiveName"
            $ccs = 'ControlSet001'
            $sel = & reg query "$hk\Select" /v Current 2>$null
            if ($sel -match '0x([0-9a-fA-F]+)') { $ccs = 'ControlSet{0:D3}' -f [Convert]::ToInt32($Matches[1], 16) }
            $f.controlset = $ccs
            $enum = & reg query "$hk\$ccs\Enum\VMBUS" 2>$null
            $kids = @($enum | Where-Object { $_ -match '^HKEY_' })
            $f.vmbus_children = [Math]::Max(0, $kids.Count - 1)
            $f.vmbus_child_names = @($kids | Select-Object -Skip 1 | ForEach-Object { ($_ -split '\\')[-1] })
            $f.acpi_vmbus_children = [Math]::Max(0, (@(& reg query "$hk\$ccs\Enum\ACPI\VMBus" 2>$null | Where-Object { $_ -match '^HKEY_' })).Count - 1)
            $f.enum_hid = [Math]::Max(0, (@(& reg query "$hk\$ccs\Enum\HID" 2>$null | Where-Object { $_ -match '^HKEY_' })).Count - 1)

            function ClassInst([string]$guid) {
                $rows = @()
                $base = "$hk\$ccs\Control\Class\$guid"
                $subs = @(& reg query $base 2>$null | Where-Object { $_ -match '^HKEY_' })
                foreach ($s in ($subs | Select-Object -Skip 1)) {
                    if ($s -notmatch '\\(\d{4})$') { continue }
                    $idxN = $Matches[1]
                    $svc = (& reg query "$base\$idxN" /v Service 2>$null | Where-Object { $_ -match 'Service\s+REG_\w+\s+(.+)$' })
                    $drvV = (& reg query "$base\$idxN" /v Driver 2>$null | Where-Object { $_ -match 'Driver\s+REG_\w+\s+(.+)$' })
                    $rows += [ordered]@{ index = $idxN; service = if ($svc -match 'REG_\w+\s+(.+)$') { $Matches[1].Trim() } else { $null }; driver = if ($drvV -match 'REG_\w+\s+(.+)$') { $Matches[1].Trim() } else { $null } }
                }
                return $rows
            }
            $f.mouse_class = ClassInst '{4d36e96f-e325-11ce-bfc1-08002be10318}'
            $f.keyboard_class = ClassInst '{4d36e96b-e325-11ce-bfc1-08002be10318}'
            $f.hidclass_class = ClassInst '{745a17a0-74d3-11d0-b6fe-00a0c90f57da}'

            $svcNames = @('vmbus', 'storvsc', 'vmgid', 'hyperkbd', 'vmbushid', 'cdrom', 'vmicheartbeat', 'vmicshutdown', 'vmictimesync', 'vmicguestinterface', 'vmickvpexchange')
            $f.services = @()
            foreach ($s in $svcNames) {
                $key = "$hk\$ccs\Services\$s"
                $q = & reg query $key 2>$null
                $present = $LASTEXITCODE -eq 0
                $start = & reg query $key /v Start 2>$null
                $img = & reg query $key /v ImagePath 2>$null
                $dll = & reg query "$key\Parameters" /v ServiceDll 2>$null
                $winsock = (& reg query "$key\Parameters\Winsock" 2>$null); $winsockPresent = $LASTEXITCODE -eq 0
                $f.services += [ordered]@{
                    name = $s; present = $present
                    start = if ($start -match '0x([0-9a-fA-F]+)') { [Convert]::ToInt32($Matches[1], 16) } else { $null }
                    image_path = if ($img -match 'REG_\w+\s+(.+)$') { $Matches[1].Trim() } else { $null }
                    service_dll = if ($dll -match 'REG_\w+\s+(.+)$') { $Matches[1].Trim() } else { $null }
                    winsock_subtree = $winsockPresent
                }
            }
            & reg unload "HKLM\$HiveName" 2>$null | Out-Null
        }

        # ntbtlog
        $ntb = "$win\ntbtlog.txt"
        $f.ntbtlog_present = Test-Path -LiteralPath $ntb
        $f.ntbtlog_targets = @()
        if ($f.ntbtlog_present) {
            $pat = '(?i)(vmbus|storvsc|vmgid|hyperkbd|VMBusHID|cdrom|winhv|vmbkmcl|hvsocket)'
            $agg = @{}
            foreach ($l in @(Get-Content -LiteralPath $ntb -ErrorAction SilentlyContinue)) {
                if ($l -notmatch $pat) { continue }
                $st = if ($l -match '(?i)BOOTLOG_NOT_LOADED') { 'NOT_LOADED' } elseif ($l -match '(?i)BOOTLOG_LOADED') { 'LOADED' } else { 'UNKNOWN' }
                $pth = if ($l -match '(?i)BOOTLOG_(?:NOT_)?LOADED\s+(.+)$') { $Matches[1].Trim() } else { $l.Trim() }
                $k = "$st|$pth"
                if ($agg.ContainsKey($k)) { $agg[$k]++ } else { $agg[$k] = 1 }
            }
            $f.ntbtlog_targets = @($agg.GetEnumerator() | ForEach-Object { $sp = $_.Key -split '\|', 2; [ordered]@{ status = $sp[0]; path = $sp[1]; count = $_.Value } } | Sort-Object status, path)
            Copy-Item -LiteralPath $ntb -Destination (Join-Path $OutDir 'guest_ntbtlog.txt') -Force -ErrorAction SilentlyContinue
        }
    } finally {
        & reg unload "HKLM\$HiveName" 2>$null | Out-Null
        try { Dismount-VHD -Path $VhdPath -ErrorAction Stop } catch { Log "WARN dismount: $($_.Exception.Message)" }
    }
    $report.offline = $f

    # ---------------- 5. verdict
    $reasons = @()
    if ($installOk) { $reasons += 'INSTALL_DESKTOP_REACHED' } else { $reasons += 'INSTALL_NO_DESKTOP' }
    if ($diskBootOk) { $reasons += 'DISK_BOOT_OK' } else { $reasons += 'DISK_BOOT_FAILED' }
    if ($f.vmbus_children -gt 0) { $reasons += 'VMBUS_CHILDREN_PRESENT' } else { $reasons += 'VMBUS_NO_CHILDREN' }
    if (@($f.mouse_class).Count -gt 0) { $reasons += 'MOUSE_DEVICE_PRESENT' } else { $reasons += 'MOUSE_MISSING' }
    if ($f.enum_hid -gt 0) { $reasons += 'HID_ENUMERATED' }
    $missing = @($f.drivers | Where-Object { -not $_.exists } | ForEach-Object { $_.name })
    if ($missing.Count) { $reasons += 'DRIVERS_MISSING' }
    $nlVmbus = @($f.ntbtlog_targets | Where-Object { $_.status -eq 'NOT_LOADED' -and $_.path -match 'System32\\drivers\\(vmbus|storvsc|VMBusHID|hyperkbd)' })
    if ($nlVmbus.Count) { $reasons += 'NTTBLOG_NOT_LOADED_GLUE' }
    $vmic = @($f.services | Where-Object { $_.name -like 'vmic*' -and $_.present })
    if ($vmic.Count) { $reasons += 'VMIC_SERVICES_PRESENT' } else { $reasons += 'VMIC_ABSENT_STAGE_A_ONLY' }

    $pass = $installOk -and $diskBootOk -and ($f.vmbus_children -gt 0) -and (@($f.mouse_class).Count -gt 0) -and ($missing.Count -eq 0) -and ($nlVmbus.Count -eq 0)
    $report.verdict.status = if ($pass) { 'PASS' } else { 'FAIL' }
    $report.verdict.reason_codes = $reasons
    $report.verdict.summary = if ($pass) { 'ISO installed unattended on Gen1, pure-disk boot OK, VMBus enumerated, synthetic mouse attached' } else { 'ISO acceptance incomplete - see reason codes' }
    $report.finished_at = (Get-Date).ToString('s')
    $report.elapsed_sec = [math]::Round($script:Sw.Elapsed.TotalSeconds, 1)
    WJ (Join-Path $OutDir 'verdict.json') $report

    $summary = @(
        "ISO          : $IsoPath"
        "iso sha256   : $isoHash"
        "install      : desktop=$installOk seconds=$($report.install.seconds) reboot_seen=$rebootSeen"
        "disk boot    : desktop=$diskBootOk"
        "vmbus        : children=$($f.vmbus_children)"
        "mouse/kbd    : mouse=$(@($f.mouse_class).Count) kbd=$(@($f.keyboard_class).Count) hidclass=$(@($f.hidclass_class).Count) enum_hid=$($f.enum_hid)"
        "drivers miss : $(if ($missing.Count) { $missing -join ',' } else { 'none' })"
        "icsvc.dll    : exists=$($f.icsvc.exists) ver=$($f.icsvc.version)"
        "vmic svcs    : $($vmic.Count) present"
        "ntbtlog      : present=$($f.ntbtlog_present) targets=$(($f.ntbtlog_targets | ForEach-Object { "$($_.status):$(Split-Path $_.path -Leaf)" }) -join ' ')"
        "users        : $($f.users -join ',')"
        "verdict      : $($report.verdict.status) [$($reasons -join ',')]"
        "elapsed      : $($report.elapsed_sec)s"
    )
    [IO.File]::WriteAllText((Join-Path $OutDir 'summary.txt'), ($summary -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    foreach ($l in $summary) { Log $l }
    if ($pass) { exit 0 } else { exit 4 }

} catch {
    Log "FATAL: $($_.Exception.Message)"
    Log $_.ScriptStackTrace
    $report.verdict.status = 'FAIL'
    $report.verdict.reason_codes = @('HARNESS_ERROR') + $report.verdict.reason_codes
    $report.verdict.summary = $_.Exception.Message
    $report.finished_at = (Get-Date).ToString('s')
    WJ (Join-Path $OutDir 'verdict.json') $report
    try { & reg unload "HKLM\$HiveName" 2>$null | Out-Null } catch { }
    try { Dismount-VHD -Path $VhdPath -ErrorAction SilentlyContinue } catch { }
    exit 3
}