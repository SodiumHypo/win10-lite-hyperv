# iso_forensics_only.ps1 - offline forensics for an already-installed ISO test disk.
# Used when the install/boot phases already succeeded but the combined script failed later:
# mounts the VHDX read-only and writes verdict.json + summary.txt into the same run dir.
[CmdletBinding()]
param(
    [string]$VhdPath,
    [string]$OutDir,
    [string]$IsoPath,
    [string]$VmName = 'Win10LiteIso'
)
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\DSHUReverse\IsoMaker'
function ResolveP([string]$p, [string]$def) {
    if ([string]::IsNullOrWhiteSpace($p)) { $p = $def }
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $root $p }
    return [IO.Path]::GetFullPath($p)
}
$VhdPath = ResolveP $VhdPath 'work\harness\disks\Win10LiteIso.vhdx'
$OutDir = ResolveP $OutDir 'work\harness\runs\iso_pe_install3'
$IsoPath = ResolveP $IsoPath 'work\harness\disks\pe_install3.iso'
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$log = Join-Path $OutDir 'forensics.log'
$Hive = 'ISF_SYS'
function Log($m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Add-Content -LiteralPath $log -Value $line -Encoding UTF8 }
function Sha([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
function WJ([string]$p, $o) { [IO.File]::WriteAllText($p, ($o | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false))) }
# reg.exe based readers: the .NET Registry API blocks on a read-only mounted hive here, and
# "$array -match" never fills $Matches, so always iterate lines explicitly.
function RegVal([string]$sub, [string]$name) {
    $o = @(& reg query "HKLM\$Hive\$sub" /v $name 2>$null)
    foreach ($l in $o) {
        if ($l -match "^\s+$([regex]::Escape($name))\s+(REG_\w+)\s*(.*)$") {
            $type = $Matches[1]
            $raw = $Matches[2].Trim()
            if ($type -eq 'REG_DWORD') {
                $hex = $raw -replace '^0x', ''
                return [Convert]::ToInt32($hex, 16)
            }
            return $raw
        }
    }
    return $null
}
function RegKids([string]$sub) {
    $o = @(& reg query "HKLM\$Hive\$sub" 2>$null)
    if ($LASTEXITCODE -ne 0) { return @() }
    return @($o | Where-Object { $_ -match '^HKEY_' } | Select-Object -Skip 1 | ForEach-Object { ($_ -split '\\')[-1] })
}
"=== iso forensics $(Get-Date -Format s) ===" | Out-File $log -Encoding UTF8

$report = [ordered]@{
    started_at = (Get-Date).ToString('s'); vm = $VmName; vhd = [ordered]@{ path = $VhdPath; size = (Get-Item -LiteralPath $VhdPath).Length }
    iso = [ordered]@{ path = $IsoPath; size = (Get-Item -LiteralPath $IsoPath).Length; sha256 = (Sha $IsoPath) }
    phases = $null; offline = $null; verdict = [ordered]@{ status = 'FAIL'; reason_codes = @(); summary = '' }
}
# carry over what the install run already proved
$prev = Join-Path $OutDir 'verdict.json'
if (Test-Path -LiteralPath $prev) {
    try {
        $p = [IO.File]::ReadAllText($prev, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
        $report.phases = [ordered]@{
            pe_phase = $p.pe_phase; disk_boot = $p.disk_boot; screens = @($p.screens); iso_sha256 = $p.iso.sha256
        }
        Log "carried over phases from previous verdict.json"
    } catch { Log "WARN could not read previous verdict: $($_.Exception.Message)" }
}

$f = [ordered]@{}
$vhd = $null
for ($i = 1; $i -le 8; $i++) {
    try { $vhd = Mount-VHD -Path $VhdPath -ReadOnly -Passthru -ErrorAction Stop; break } catch { Log "mount try ${i}: $($_.Exception.Message)"; Start-Sleep -Seconds 4 }
}
if (-not $vhd) { Log 'FATAL cannot mount'; exit 3 }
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
    $f.explorer_present = Test-Path -LiteralPath "$win\explorer.exe"
    $f.users = @(Get-ChildItem "${letter}:\Users" -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    $f.boot_dir = @(Get-ChildItem "${letter}:\Boot" -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })

    $peLog = "${letter}:\isomaker_install.log"
    $f.pe_log = [ordered]@{ path = $peLog; present = (Test-Path -LiteralPath $peLog); lines = @(); dism_applied = $false; bcdboot_rc = $null; media = $null }
    if ($f.pe_log.present) {
        $f.pe_log.lines = @(Get-Content -LiteralPath $peLog -ErrorAction SilentlyContinue)
        Copy-Item -LiteralPath $peLog -Destination (Join-Path $OutDir 'isomaker_install.log') -Force -ErrorAction SilentlyContinue
        $joined = ($f.pe_log.lines -join "`n")
        $f.pe_log.dism_applied = ($joined -match '(?m)^\[IsoMaker\] image applied')
        if ($joined -match '(?m)\[IsoMaker\] bcdboot rc=(\d+)') { $f.pe_log.bcdboot_rc = [int]$Matches[1] }
        if ($joined -match '(?m)\[IsoMaker\] media=(\w:)') { $f.pe_log.media = $Matches[1] }
        Log "PE log: lines=$($f.pe_log.lines.Count) image_applied=$($f.pe_log.dism_applied) bcdboot_rc=$($f.pe_log.bcdboot_rc) media=$($f.pe_log.media)"
    } else { Log 'PE installer log absent' }

    $drv = @('winhv.sys', 'vmbkmcl.sys', 'hvsocket.sys', 'vmbus.sys', 'storvsc.sys', 'vmgid.sys', 'hyperkbd.sys', 'VMBusHID.sys', 'cdrom.sys')
    $f.drivers = @()
    foreach ($n in $drv) {
        $p = "$win\System32\drivers\$n"
        $ex = Test-Path -LiteralPath $p
        $f.drivers += [ordered]@{ name = $n; exists = $ex; size = if ($ex) { (Get-Item -LiteralPath $p).Length } else { 0 }; version = if ($ex) { (Get-Item -LiteralPath $p).VersionInfo.FileVersion } else { $null } }
    }

    & reg unload "HKLM\$Hive" 2>$null | Out-Null
    & reg load "HKLM\$Hive" "$win\System32\config\SYSTEM" 2>&1 | Out-Null
    $f.hive_loaded = ($LASTEXITCODE -eq 0)
    Log "reg load exit=$LASTEXITCODE"
    if ($f.hive_loaded) {
        $selCur = RegVal 'Select' 'Current'
        $ccs = if ($null -ne $selCur) { 'ControlSet{0:D3}' -f [int]$selCur } else { 'ControlSet001' }
        $f.controlset = $ccs
        $kids = @(RegKids "$ccs\Enum\VMBUS")
        $f.vmbus_children = $kids.Count
        $f.vmbus_child_names = $kids
        $f.enum_hid = @(RegKids "$ccs\Enum\HID").Count
        $f.hid_device_ids = @(RegKids "$ccs\Enum\HID")

        function ClsInst([string]$guid) {
            $rows = @()
            foreach ($n in @(RegKids "$ccs\Control\Class\$guid")) {
                if ($n -notmatch '^\d{4}$') { continue }
                $rows += [ordered]@{
                    index = $n
                    service = RegVal "$ccs\Control\Class\$guid\$n" 'Service'
                    driver = RegVal "$ccs\Control\Class\$guid\$n" 'Driver'
                }
            }
            return $rows
        }
        $f.mouse_class = ClsInst '{4d36e96f-e325-11ce-bfc1-08002be10318}'
        $f.keyboard_class = ClsInst '{4d36e96b-e325-11ce-bfc1-08002be10318}'
        $f.hidclass_class = ClsInst '{745a17a0-74d3-11d0-b6fe-00a0c90f57da}'

        $f.services = @()
        foreach ($s in @('vmbus', 'storvsc', 'vmgid', 'hyperkbd', 'vmbushid', 'cdrom', 'vmicheartbeat', 'vmicshutdown', 'vmictimesync', 'vmicguestinterface', 'vmickvpexchange')) {
            $sub = "$ccs\Services\$s"
            $present = (@(RegKids "$ccs\Services") -contains $s)
            $f.services += [ordered]@{
                name = $s; present = $present
                start = RegVal $sub 'Start'
                image_path = RegVal $sub 'ImagePath'
                service_dll = RegVal "$sub\Parameters" 'ServiceDll'
                winsock_subtree = ((@(RegKids "$sub\Parameters") -contains 'Winsock'))
            }
        }
        & reg unload "HKLM\$Hive" 2>$null | Out-Null
        $f.hive_loaded = $false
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
    & reg unload "HKLM\$Hive" 2>$null | Out-Null
    try { Dismount-VHD -Path $VhdPath -ErrorAction Stop } catch { Log "WARN dismount: $($_.Exception.Message)" }
}
$report.offline = $f

$reasons = @()
$peOk = ($f.windows_present -and $f.winload_present)
$dismOk = [bool]$f.pe_log.dism_applied
$diskBootOk = $false
if ($report.phases -and $report.phases.disk_boot) { $diskBootOk = [bool]$report.phases.disk_boot.desktop_reached }
$peOff = $false
if ($report.phases -and $report.phases.pe_phase) { $peOff = [bool]$report.phases.pe_phase.vm_powered_off }

if ($peOk) { $reasons += 'PE_INSTALL_OK' } else { $reasons += 'PE_INSTALL_FAILED' }
if ($peOff) { $reasons += 'PE_SELF_SHUTDOWN' }
if ($dismOk) { $reasons += 'DISM_APPLY_OK' } else { $reasons += 'DISM_APPLY_UNCONFIRMED' }
if ($diskBootOk) { $reasons += 'DISK_BOOT_OK' } else { $reasons += 'DISK_BOOT_FAILED' }
if ($f.vmbus_children -gt 0) { $reasons += 'VMBUS_CHILDREN_PRESENT' } else { $reasons += 'VMBUS_NO_CHILDREN' }
if (@($f.mouse_class).Count -gt 0) { $reasons += 'MOUSE_DEVICE_PRESENT' } else { $reasons += 'MOUSE_MISSING' }
if (@($f.keyboard_class).Count -gt 0) { $reasons += 'KEYBOARD_DEVICE_PRESENT' }
if ($f.enum_hid -gt 0) { $reasons += 'HID_ENUMERATED' }
$missing = @($f.drivers | Where-Object { -not $_.exists } | ForEach-Object { $_.name })
if ($missing.Count) { $reasons += 'DRIVERS_MISSING' }
$nl = @($f.ntbtlog_targets | Where-Object { $_.status -eq 'NOT_LOADED' -and $_.path -match 'System32\\drivers\\(vmbus|storvsc|VMBusHID|hyperkbd)' })
if ($nl.Count) { $reasons += 'NTTBLOG_NOT_LOADED_GLUE' }
$vmic = @($f.services | Where-Object { $_.name -like 'vmic*' -and $_.present })
if ($vmic.Count) { $reasons += 'VMIC_SERVICES_PRESENT' } else { $reasons += 'VMIC_ABSENT_STAGE_A_ONLY' }

$pass = ($peOk -and $dismOk -and $diskBootOk -and ($f.vmbus_children -gt 0) -and (@($f.mouse_class).Count -gt 0) -and ($missing.Count -eq 0) -and ($nl.Count -eq 0))
$report.verdict.status = if ($pass) { 'PASS' } else { 'FAIL' }
$report.verdict.reason_codes = $reasons
$report.verdict.summary = if ($pass) { 'ISO install via WinPE+DISM on Gen1: applied, self-shutdown, pure-disk boot to desktop, VMBus enumerated, synthetic mouse attached' } else { 'acceptance incomplete - see reason codes' }
$report.finished_at = (Get-Date).ToString('s')
WJ (Join-Path $OutDir 'verdict.json') $report

$summary = @(
    "ISO              : $IsoPath"
    "iso sha256       : $($report.iso.sha256)"
    "vhd              : $VhdPath $([math]::Round($report.vhd.size/1GB,2))GB"
    "PE phase         : self_shutdown=$peOff"
    "disk boot        : desktop=$diskBootOk"
    "windows          : present=$($f.windows_present) winload=$($f.winload_present) explorer=$($f.explorer_present) users=$($f.users -join ',')"
    "PE installer log : present=$($f.pe_log.present) image_applied=$dismOk bcdboot_rc=$($f.pe_log.bcdboot_rc) media=$($f.pe_log.media)"
    "partitions       : $(($f.partitions | ForEach-Object { "#$($_.num):$($_.size_gb)GB/$($_.letter)/active=$($_.active)" }) -join ' ')"
    "vmbus            : children=$($f.vmbus_children)"
    "mouse/kbd/hid    : mouse=$(@($f.mouse_class).Count) kbd=$(@($f.keyboard_class).Count) hidclass=$(@($f.hidclass_class).Count) enum_hid=$($f.enum_hid)"
    "glue drivers     : $(($f.drivers | ForEach-Object { "$($_.name)=$($_.exists)" }) -join ' ')"
    "vmic services    : $($vmic.Count) present"
    "ntbtlog          : present=$($f.ntbtlog_present) $(($f.ntbtlog_targets | ForEach-Object { "$($_.status):$(Split-Path $_.path -Leaf)" }) -join ' ')"
    "verdict          : $($report.verdict.status) [$($reasons -join ',')]"
)
[IO.File]::WriteAllText((Join-Path $OutDir 'summary.txt'), ($summary -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
foreach ($l in $summary) { Log $l }
if ($pass) { exit 0 } else { exit 4 }