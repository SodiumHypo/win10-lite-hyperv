# Phase 30: (a) guest kernel/native-driver PE architecture + SCM event log service errors;
# (b) donor ctrl ntbtlog with bootlog enabled (is SysWow64 NOT_LOADED normal noise there too,
#     and does ctrl show an extra System32 LOADED vmbus line?).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase30_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
function PEMachine($path) {
    if (-not (Test-Path $path)) { return 'MISSING' }
    $b = [IO.File]::ReadAllBytes($path)
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    "0x{0:X4}" -f [BitConverter]::ToUInt16($b, $pe + 4)
}
"=== Phase30 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
foreach ($vm in 'Win10LiteTest', 'DonorCtrl') {
    if ((Get-VM -Name $vm).State -ne 'Off') {
        Stop-VM -Name $vm -Force
        foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vm).State -eq 'Off') { break } }
    }
}
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no guest letter'; exit 1 }
Log "guest ntoskrnl machine=$(PEMachine "${g}:\Windows\System32\ntoskrnl.exe")"
Log "guest hal machine=$(PEMachine "${g}:\Windows\System32\hal.dll")"
Log "guest disk.sys machine=$(PEMachine "${g}:\Windows\System32\drivers\disk.sys")"
Log "guest winload machine=$(PEMachine "${g}:\Windows\System32\winload.exe")"
Log "guest services.exe machine=$(PEMachine "${g}:\Windows\System32\services.exe")"
Copy-Item "${g}:\Windows\System32\winevt\Logs\System.evtx" "$root\work\guest_System7.evtx" -Force -ErrorAction SilentlyContinue
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '--- guest System.evtx service/control events ---'
try {
    Get-WinEvent -Path "$root\work\guest_System7.evtx" -ErrorAction Stop |
        Where-Object { $_.Id -in 7000,7001,7009,7011,7023,7024,7026,7031,7034,219,220,221,222,223,224,225 } |
        ForEach-Object { $msg = $_.Message -replace "`r`n", ' | '; "evt $($_.Id) $($_.TimeCreated) : $msg" } |
        Out-File $log -Append -Encoding utf8
} catch { Log "evtx read: $_" }

# donor bootlog
$vc = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -Passthru
$dc = $vc | Get-Disk
$c = $null
foreach ($i in 1..20) {
    $c = ($dc | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($c) { break }; Start-Sleep -Seconds 2
}
if (-not $c) { Log 'FATAL no ctrl letter'; exit 1 }
$out = bcdedit /store "${c}:\Boot\BCD" /set '{default}' bootlog on 2>&1
Log "ctrl bootlog exit=$LASTEXITCODE"
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
# ctrl must boot its own OS from base disk: no auto-checkpoint overlay, no CD boot
Set-VM -Name 'DonorCtrl' -AutomaticCheckpointsEnabled $false
Get-VMSnapshot -VMName 'DonorCtrl' | ForEach-Object { Remove-VMSnapshot -VMName 'DonorCtrl' -Name $_.Name }
$dvd = Get-VMDvdDrive -VMName 'DonorCtrl'
if ($dvd.Path) { Set-VMDvdDrive -VMName 'DonorCtrl' -ControllerNumber $dvd.ControllerNumber -ControllerLocation $dvd.ControllerLocation -Path $null }
Set-VMBios -VMName 'DonorCtrl' -StartupOrder @('IDE', 'CD', 'LegacyNetworkAdapter', 'Floppy')
Start-VM -Name 'DonorCtrl'
Log 'ctrl booting 90s...'
Start-Sleep -Seconds 90
Stop-VM -Name 'DonorCtrl' -Force
foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name 'DonorCtrl').State -eq 'Off') { break } }
$vc = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$dc = $vc | Get-Disk
$c = $null
foreach ($i in 1..20) {
    $c = ($dc | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($c) { break }; Start-Sleep -Seconds 2
}
if ($c) { Copy-Item "${c}:\Windows\ntbtlog.txt" "$root\work\ctrl_ntbtlog.txt" -Force -ErrorAction SilentlyContinue; Log "ctrl ntbtlog copied=$(Test-Path "$root\work\ctrl_ntbtlog.txt")" }
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Log '=== Phase30 done ==='
