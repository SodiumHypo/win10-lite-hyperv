# iso_pe_install_test.ps1 - acceptance for the WinPE+DISM install ISO (no setup.exe).
#
# Flow (differs from the setup.exe path):
#   1 fresh Gen1 VM + empty 40GB VHDX + DVD -> ISO, DVD first, checkpoints off
#   2 boot -> WinPE runs isomaker_install.cmd itself (diskpart -> dism apply -> bcdboot ->
#     wpeutil shutdown) -> the VM powers itself Off
#   3 detach the DVD, boot again from the DISK -> desktop expected
#   4 offline forensics incl. C:\isomaker_install.log (proof dism returned 0)
[CmdletBinding()]
param(
    [string]$IsoPath,
    [string]$VmName = 'Win10LiteIso',
    [string]$VhdPath,
    [string]$OutDir,
    [int]$PeTimeoutSec = 1800,
    [int]$BootTimeoutSec = 360,
    [int]$PollSec = 15,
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
$OutDir = ResolveP $OutDir 'work\harness\runs\iso_install_pe'
$ScreensDir = Join-Path $OutDir 'screens'
$PyPath = Join-Path $PSScriptRoot 'rgb565_to_png.py'
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
New-Item -ItemType Directory -Path $ScreensDir -Force | Out-Null
$LogPath = Join-Path $OutDir 'cycle.log'
$script:Sw = [Diagnostics.Stopwatch]::StartNew()
$HiveName = 'ISOPE_SYS'
function Log($m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 }
function Sha([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
function Sz([string]$p) { if (Test-Path -LiteralPath $p) { (Get-Item -LiteralPath $p).Length } else { 0 } }
function WJ([string]$p, $o) { [IO.File]::WriteAllText($p, ($o | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false))) }

"=== iso PE install test $(Get-Date -Format s) ===" | Out-File $LogPath -Encoding UTF8
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
Log "iso=$IsoPath vm=$VmName vhd=$VhdPath out=$OutDir elevated=$admin"
if (-not $admin) { Log 'FATAL not elevated'; exit 2 }
# the ISO may be mid-rebuild by another agent (delete-pending shows as "missing"): retry briefly
$isoOk = $false
for ($wait = 0; $wait -lt 20; $wait++) {
    if (Test-Path -LiteralPath $IsoPath) { $isoOk = $true; break }
    if ($wait -eq 0) { Log "iso not resolvable yet: '$IsoPath' (file_exists=$([IO.File]::Exists($IsoPath))) - retrying up to 40s" }
    Start-Sleep -Seconds 2
}
if (-not $isoOk) { Log "FATAL iso missing: '$IsoPath' len=$($IsoPath.Length) file_exists=$([IO.File]::Exists($IsoPath))"; exit 2 }

$report = [ordered]@{
    started_at = (Get-Date).ToString('s'); vm = $VmName; vhd = $VhdPath
    iso = [ordered]@{ path = $IsoPath; size = (Sz $IsoPath); sha256 = (Sha $IsoPath) }
    pe_phase = $null; disk_boot = $null; offline = $null; screens = @()
    verdict = [ordered]@{ status = 'FAIL'; reason_codes = @(); summary = '' }
}
Log "iso size=$($report.iso.size) sha256=$($report.iso.sha256)"

function Wait-Off([int]$t = 240) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $t) {
        $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
        if (-not $vm) { return $true }
        if ($vm.State -eq 'Off') { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}
function Capture([string]$tag, [int]$i) {
    $r = [ordered]@{ ok = $false; cls = $null; png = $null; error = $null }
    try {
        $cimVm = Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_ComputerSystem -Filter "ElementName='$VmName'" -ErrorAction Stop
        if (-not $cimVm) { $r.error = 'no_cim_vm'; return $r }
        $svc = Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_VirtualSystemManagementService -ErrorAction Stop
        $res = Invoke-CimMethod -InputObject $svc -MethodName GetVirtualSystemThumbnailImage -Arguments @{ TargetSystem = $cimVm; WidthPixels = [uint16]800; HeightPixels = [uint16]600 }
        if ($res.ReturnValue -ne 0) { $r.error = "wmi_$($res.ReturnValue)"; return $r }
        $raw = Join-Path $ScreensDir ("{0}_{1:D2}.raw" -f $tag, $i)
        $png = Join-Path $ScreensDir ("{0}_{1:D2}.png" -f $tag, $i)
        [IO.File]::WriteAllBytes($raw, [byte[]]$res.ImageData)
        $json = & 'D:\Software\Python\python.exe' $PyPath --raw $raw --w 800 --h 600 --out $png `
            --desktop-min-colors $DesktopMinColors --desktop-min-std $DesktopMinStd --desktop-min-nonblack $DesktopMinNonBlack 2>$null | Select-Object -Last 1
        if (-not $json) { $r.error = 'png_fail'; return $r }
        $st = $json | ConvertFrom-Json
        $r.cls = [string]$st.screen_class; $r.png = $png; $r.ok = $true
        Remove-Item -LiteralPath $raw -Force -ErrorAction SilentlyContinue
    } catch { $r.error = $_.Exception.Message }
    return $r
}
function SetDvd([string]$path) {
    foreach ($d in @(Get-VMDvdDrive -VMName $VmName)) {
        Set-VMDvdDrive -VMName $VmName -ControllerNumber $d.ControllerNumber -ControllerLocation $d.ControllerLocation -Path $path -ErrorAction SilentlyContinue
    }
    Log "DVD media='$((@(Get-VMDvdDrive -VMName $VmName) | ForEach-Object { $_.Path }) -join ',')'"
}

try {
    # ---------- phase 1: fresh VM/disk/media
    Log '=== phase 1: fresh Gen1 VM + empty disk + ISO ==='
    if (-not (Wait-Off 60)) { Stop-VM -Name $VmName -Force -ErrorAction SilentlyContinue; [void](Wait-Off 120) }
    if ($RecreateDisk -and (Test-Path -LiteralPath $VhdPath)) { Remove-Item -LiteralPath $VhdPath -Force -ErrorAction Stop; Log 'old disk removed' }
    if (-not (Test-Path -LiteralPath $VhdPath)) { New-VHD -Path $VhdPath -Dynamic -SizeBytes 40GB -ErrorAction Stop | Out-Null; Log 'empty 40GB VHDX created' }
    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if (-not $vm) {
        New-VM -Name $VmName -Generation 1 -MemoryStartupBytes 2GB -VHDPath $VhdPath -Path 'C:\ProgramData\Microsoft\Windows\Hyper-V' -ErrorAction Stop | Out-Null
        Log 'VM created'
    } else {
        $hds = @(Get-VMHardDiskDrive -VMName $VmName)
        if ($hds.Count -eq 0) { Add-VMHardDiskDrive -VMName $VmName -ControllerType IDE -ControllerNumber 0 -ControllerLocation 0 -Path $VhdPath }
        else { foreach ($h in $hds) { Set-VMHardDiskDrive -VMName $VmName -ControllerType $h.ControllerType -ControllerNumber $h.ControllerNumber -ControllerLocation $h.ControllerLocation -Path $VhdPath } }
        Log 'VM reused, disk re-pointed'
    }
    Set-VM -Name $VmName -AutomaticCheckpointsEnabled $false -AutomaticStartAction Nothing -AutomaticStopAction ShutDown -ErrorAction SilentlyContinue
    Set-VMProcessor -VMName $VmName -Count 1 -ErrorAction SilentlyContinue
    foreach ($s in @(Get-VMSnapshot -VMName $VmName -ErrorAction SilentlyContinue)) { Remove-VMSnapshot -VMName $VmName -Name $s.Name -ErrorAction SilentlyContinue }
    SetDvd $IsoPath
    Set-VMBios -VMName $VmName -StartupOrder @('CD', 'IDE', 'LegacyNetworkAdapter', 'Floppy') -ErrorAction SilentlyContinue
    Log "startup=$((@(Get-VMBios -VMName $VmName).StartupOrder) -join ',') autockpt=$((Get-VM -Name $VmName).AutomaticCheckpointsEnabled)"

    # ---------- phase 2: PE self-install
    Log '=== phase 2: boot ISO -> WinPE auto-install (expect self shutdown) ==='
    Start-VM -Name $VmName -ErrorAction Stop
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $i = 0; $offSeen = $false; $lastCls = ''
    while ($sw.Elapsed.TotalSeconds -lt $PeTimeoutSec) {
        Start-Sleep -Seconds $PollSec
        $i++
        $vmNow = Get-VM -Name $VmName -ErrorAction SilentlyContinue
        $state = if ($vmNow) { $vmNow.State } else { 'Gone' }
        $cap = Capture 'pe' $i
        $cls = if ($cap.ok) { $cap.cls } else { "capfail" }
        $vsz = [math]::Round((Sz $VhdPath) / 1MB, 0)
        Log ("pe t={0}s state={1} class={2} vhdx={3}MB" -f [math]::Round($sw.Elapsed.TotalSeconds, 0), $state, $cls, $vsz)
        if ($cap.ok -and $cap.png) { $report.screens += [ordered]@{ phase = 'pe'; t_sec = [math]::Round($sw.Elapsed.TotalSeconds, 0); png = $cap.png; screen_class = $cls } }
        $lastCls = $cls
        if ($state -eq 'Off') { $offSeen = $true; Log "VM powered off by PE at $([math]::Round($sw.Elapsed.TotalSeconds,0))s"; break }
    }
    $report.pe_phase = [ordered]@{
        attempted = $true; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 0); vm_powered_off = $offSeen
        last_screen_class = $lastCls; vhdx_bytes = (Sz $VhdPath)
    }
    Log "PE phase: off=$offSeen vhdx=$([math]::Round((Sz $VhdPath)/1GB,2))GB"

    # ---------- phase 3: pure disk boot
    Log '=== phase 3: detach DVD, boot from disk ==='
    if (-not (Wait-Off 120)) { Stop-VM -Name $VmName -Force -ErrorAction SilentlyContinue; [void](Wait-Off 120) }
    SetDvd $null
    Set-VMBios -VMName $VmName -StartupOrder @('IDE', 'CD', 'LegacyNetworkAdapter', 'Floppy') -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
    Start-VM -Name $VmName -ErrorAction Stop
    $sw2 = [Diagnostics.Stopwatch]::StartNew()
    $j = 0; $streak = 0; $diskOk = $false
    while ($sw2.Elapsed.TotalSeconds -lt $BootTimeoutSec) {
        Start-Sleep -Seconds $PollSec
        $j++
        $cap = Capture 'disk' $j
        $cls = if ($cap.ok) { $cap.cls } else { 'capfail' }
        Log ("disk t={0}s class={1}" -f [math]::Round($sw2.Elapsed.TotalSeconds, 0), $cls)
        if ($cap.ok -and $cap.png) { $report.screens += [ordered]@{ phase = 'disk'; t_sec = [math]::Round($sw2.Elapsed.TotalSeconds, 0); png = $cap.png; screen_class = $cls } }
        if ($cls -eq 'desktop') { $streak++ } else { $streak = 0 }
        if ($streak -ge 2) { $diskOk = $true; break }
        $st2 = (Get-VM -Name $VmName -ErrorAction SilentlyContinue).State
        if ($st2 -eq 'Off') { Log 'VM powered off during disk boot'; break }
    }
    $report.disk_boot = [ordered]@{ attempted = $true; seconds = [math]::Round($sw2.Elapsed.TotalSeconds, 0); desktop_reached = $diskOk }
    Log "disk boot desktop=$diskOk"
    Stop-VM -Name $VmName -Force -ErrorAction SilentlyContinue
    if (-not (Wait-Off 180)) { throw 'VM did not stop after disk boot' }
    Start-Sleep -Seconds 3

    # ---------- phase 4: offline forensics
    Log '=== phase 4: offline forensics ==='
    $f = [ordered]@{}
    $vhd = $null
    for ($k = 1; $k -le 8; $k++) {
        try { $vhd = Mount-VHD -Path $VhdPath -ReadOnly -Passthru -ErrorAction Stop; break } catch { Log "mount try ${k}: $($_.Exception.Message)"; Start-Sleep -Seconds 4 }
    }
    if (-not $vhd) { throw 'cannot mount installed disk' }
    try {
        $disk = $vhd | Get-Disk
        $parts = @($disk | Get-Partition -ErrorAction SilentlyContinue)
        $f.partitions = @($parts | ForEach-Object { [ordered]@{ num = $_.PartitionNumber; size_gb = [math]::Round($_.Size / 1GB, 2); letter = "$($_.DriveLetter)"; type = "$($_.Type)"; active = $_.IsActive } })
        $letter = $null
        foreach ($p in $parts) { if ($p.DriveLetter -and (Test-Path "$($p.DriveLetter):\Windows\explorer.exe")) { $letter = $p.DriveLetter; break } }
        if (-not $letter) { foreach ($p in $parts) { if ($p.DriveLetter -and (Test-Path "$($p.DriveLetter):\Windows")) { $letter = $p.DriveLetter; break } } }
        Log "Windows volume letter=$letter"
        $win = "${letter}:\Windows"
        $f.windows_present = Test-Path -LiteralPath $win
        $f.winload_present = Test-Path -LiteralPath "$win\System32\winload.exe"
        $f.users = @(Get-ChildItem "${letter}:\Users" -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })

        # the PE installer's own log - the definitive proof of the dism apply result
        $peLog = "${letter}:\isomaker_install.log"
        $f.pe_log = [ordered]@{ path = $peLog; present = (Test-Path -LiteralPath $peLog); lines = @() }
        if ($f.pe_log.present) {
            $f.pe_log.lines = @(Get-Content -LiteralPath $peLog -ErrorAction SilentlyContinue)
            Copy-Item -LiteralPath $peLog -Destination (Join-Path $OutDir 'isomaker_install.log') -Force -ErrorAction SilentlyContinue
            Log "PE installer log copied ($($f.pe_log.lines.Count) lines)"
        } else { Log 'PE installer log ABSENT on disk (apply may have failed before the copy)' }

        $drv = @('winhv.sys', 'vmbkmcl.sys', 'hvsocket.sys', 'vmbus.sys', 'storvsc.sys', 'vmgid.sys', 'hyperkbd.sys', 'VMBusHID.sys', 'cdrom.sys')
        $f.drivers = @()
        foreach ($n in $drv) {
            $p = "$win\System32\drivers\$n"
            $ex = Test-Path -LiteralPath $p
            $f.drivers += [ordered]@{ name = $n; exists = $ex; size = if ($ex) { (Get-Item -LiteralPath $p).Length } else { 0 }; version = if ($ex) { (Get-Item -LiteralPath $p).VersionInfo.FileVersion } else { $null } }
        }

        & reg unload "HKLM\$HiveName" 2>$null | Out-Null
        $ld = & reg load "HKLM\$HiveName" "$win\System32\config\SYSTEM" 2>&1
        $f.hive_loaded = ($LASTEXITCODE -eq 0)
        Log "reg load exit=$LASTEXITCODE"
        if ($f.hive_loaded) {
            $hk = "HKLM\$HiveName"
            $ccs = 'ControlSet001'
            $sel = (& reg query "$hk\Select" /v Current 2>$null | Out-String)
            if ($sel -match '0x([0-9a-fA-F]+)') { $ccs = 'ControlSet{0:D3}' -f [Convert]::ToInt32($Matches[1], 16) }
            $f.controlset = $ccs
            $kids = @(& reg query "$hk\$ccs\Enum\VMBUS" 2>$null | Where-Object { $_ -match '^HKEY_' })
            $f.vmbus_children = [Math]::Max(0, $kids.Count - 1)
            $f.vmbus_child_names = @($kids | Select-Object -Skip 1 | ForEach-Object { ($_ -split '\\')[-1] })
            $f.enum_hid = [Math]::Max(0, (@(& reg query "$hk\$ccs\Enum\HID" 2>$null | Where-Object { $_ -match '^HKEY_' })).Count - 1)

            function ClsInst([string]$guid) {
                $rows = @()
                $base = "$hk\$ccs\Control\Class\$guid"
                foreach ($s in @(& reg query $base 2>$null | Where-Object { $_ -match '^HKEY_' } | Select-Object -Skip 1)) {
                    if ($s -notmatch '\\(\d{4})$') { continue }
                    $n = $Matches[1]
                    $sv = (& reg query "$base\$n" /v Service 2>$null | Out-String)
                    $dr = (& reg query "$base\$n" /v Driver 2>$null | Out-String)
                    $rows += [ordered]@{
                        index = $n
                        service = if ($sv -match 'REG_\w+\s+(.+)$') { $Matches[1].Trim() } else { $null }
                        driver = if ($dr -match 'REG_\w+\s+(.+)$') { $Matches[1].Trim() } else { $null }
                    }
                }
                return $rows
            }
            $f.mouse_class = ClsInst '{4d36e96f-e325-11ce-bfc1-08002be10318}'
            $f.keyboard_class = ClsInst '{4d36e96b-e325-11ce-bfc1-08002be10318}'
            $f.hidclass_class = ClsInst '{745a17a0-74d3-11d0-b6fe-00a0c90f57da}'

            $f.services = @()
            foreach ($s in @('vmbus', 'storvsc', 'vmgid', 'hyperkbd', 'vmbushid', 'cdrom', 'vmicheartbeat', 'vmicshutdown', 'vmictimesync', 'vmicguestinterface', 'vmickvpexchange')) {
                $key = "$hk\$ccs\Services\$s"
                $q = & reg query $key 2>$null
                $present = $LASTEXITCODE -eq 0
                $start = (& reg query $key /v Start 2>$null | Out-String)
                $img = (& reg query $key /v ImagePath 2>$null | Out-String)
                $dll = (& reg query "$key\Parameters" /v ServiceDll 2>$null | Out-String)
                $ws = & reg query "$key\Parameters\Winsock" 2>$null; $wsPresent = $LASTEXITCODE -eq 0
                $f.services += [ordered]@{
                    name = $s; present = $present
                    start = if ($start -match '0x([0-9a-fA-F]+)') { [Convert]::ToInt32($Matches[1], 16) } else { $null }
                    image_path = if ($img -match 'REG_\w+\s+(.+)$') { $Matches[1].Trim() } else { $null }
                    service_dll = if ($dll -match 'REG_\w+\s+(.+)$') { $Matches[1].Trim() } else { $null }
                    winsock_subtree = $wsPresent
                }
            }
            & reg unload "HKLM\$HiveName" 2>$null | Out-Null
        }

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
                $k = "$st|$pth"; if ($agg.ContainsKey($k)) { $agg[$k]++ } else { $agg[$k] = 1 }
            }
            $f.ntbtlog_targets = @($agg.GetEnumerator() | ForEach-Object { $sp = $_.Key -split '\|', 2; [ordered]@{ status = $sp[0]; path = $sp[1]; count = $_.Value } } | Sort-Object status, path)
            Copy-Item -LiteralPath $ntb -Destination (Join-Path $OutDir 'guest_ntbtlog.txt') -Force -ErrorAction SilentlyContinue
        }
    } finally {
        & reg unload "HKLM\$HiveName" 2>$null | Out-Null
        try { Dismount-VHD -Path $VhdPath -ErrorAction Stop } catch { Log "WARN dismount: $($_.Exception.Message)" }
    }
    $report.offline = $f

    # ---------- verdict
    $reasons = @()
    $peOk = ($report.pe_phase.vm_powered_off -and $f.windows_present)
    if ($peOk) { $reasons += 'PE_INSTALL_OK' } else { $reasons += 'PE_INSTALL_FAILED' }
    if ($report.pe_phase.vm_powered_off) { $reasons += 'PE_SELF_SHUTDOWN' } else { $reasons += 'PE_NO_SHUTDOWN' }
    if ($diskOk) { $reasons += 'DISK_BOOT_OK' } else { $reasons += 'DISK_BOOT_FAILED' }
    if ($f.vmbus_children -gt 0) { $reasons += 'VMBUS_CHILDREN_PRESENT' } else { $reasons += 'VMBUS_NO_CHILDREN' }
    if (@($f.mouse_class).Count -gt 0) { $reasons += 'MOUSE_DEVICE_PRESENT' } else { $reasons += 'MOUSE_MISSING' }
    if ($f.enum_hid -gt 0) { $reasons += 'HID_ENUMERATED' }
    $missing = @($f.drivers | Where-Object { -not $_.exists } | ForEach-Object { $_.name })
    if ($missing.Count) { $reasons += 'DRIVERS_MISSING' }
    $nlGlue = @($f.ntbtlog_targets | Where-Object { $_.status -eq 'NOT_LOADED' -and $_.path -match 'System32\\drivers\\(vmbus|storvsc|VMBusHID|hyperkbd)' })
    if ($nlGlue.Count) { $reasons += 'NTTBLOG_NOT_LOADED_GLUE' }
    if ($f.pe_log.present) { $reasons += 'PE_LOG_PRESENT' } else { $reasons += 'PE_LOG_ABSENT' }
    $dismOk = ($f.pe_log.present -and (@($f.pe_log.lines | Where-Object { $_ -match '(?i)image applied' }).Count -gt 0))
    if ($dismOk) { $reasons += 'DISM_APPLY_OK' } else { $reasons += 'DISM_APPLY_UNCONFIRMED' }

    $pass = ($peOk -and $diskOk -and ($f.vmbus_children -gt 0) -and (@($f.mouse_class).Count -gt 0) -and ($missing.Count -eq 0) -and ($nlGlue.Count -eq 0))
    $report.verdict.status = if ($pass) { 'PASS' } else { 'FAIL' }
    $report.verdict.reason_codes = $reasons
    $report.verdict.summary = if ($pass) { 'PE+DISM install on Gen1, pure-disk boot, VMBus enumerated, synthetic mouse attached' } else { 'PE install acceptance incomplete - see reason codes' }
    $report.finished_at = (Get-Date).ToString('s')
    $report.elapsed_sec = [math]::Round($script:Sw.Elapsed.TotalSeconds, 1)
    WJ (Join-Path $OutDir 'verdict.json') $report

    $summary = @(
        "ISO            : $IsoPath"
        "iso sha256     : $($report.iso.sha256)"
        "PE phase       : off_by_itself=$($report.pe_phase.vm_powered_off) seconds=$($report.pe_phase.seconds) vhdx=$([math]::Round($report.pe_phase.vhdx_bytes/1GB,2))GB"
        "disk boot      : desktop=$diskOk"
        "windows        : present=$($f.windows_present) winload=$($f.winload_present) users=$($f.users -join ',')"
        "PE installer   : log_present=$($f.pe_log.present) dism_apply_logged=$dismOk"
        "vmbus          : children=$($f.vmbus_children)"
        "mouse/kbd/hid  : mouse=$(@($f.mouse_class).Count) kbd=$(@($f.keyboard_class).Count) hidclass=$(@($f.hidclass_class).Count) enum_hid=$($f.enum_hid)"
        "drivers missing: $(if ($missing.Count) { $missing -join ',' } else { 'none' })"
        "ntbtlog        : present=$($f.ntbtlog_present) $(($f.ntbtlog_targets | ForEach-Object { "$($_.status):$(Split-Path $_.path -Leaf)" }) -join ' ')"
        "verdict        : $($report.verdict.status) [$($reasons -join ',')]"
        "elapsed        : $($report.elapsed_sec)s"
    )
    [IO.File]::WriteAllText((Join-Path $OutDir 'summary.txt'), ($summary -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    foreach ($l in $summary) { Log $l }
    # PE log excerpt for the human reader
    if ($f.pe_log.present) { foreach ($l in @($f.pe_log.lines | Select-Object -Last 25)) { Log "  pe_log| $l" } }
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