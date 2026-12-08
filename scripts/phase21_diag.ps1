# Phase 21: offline diff guest vs DonorCtrl on VMBus start chain:
# ACPI\VMBus devnode (Service/ConfigFlags/ProblemCode/InfPath), Services\vmbus,
# and deployed DriverDatabase package registration (inbox vs oem residue).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase21_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase21 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
foreach ($h in 'IS_GUEST_SYS','IS_CTRL_SYS') { reg unload "HKLM\$h" 2>$null | Out-Null }

$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
$vc = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$dc = $vc | Get-Disk
$c = $null
foreach ($i in 1..20) {
    $c = ($dc | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($c) { break }; Start-Sleep -Seconds 2
}
if (-not $g -or -not $c) { Log "FATAL letters g=$g c=$c"; exit 1 }
$out = reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" 2>&1
Log "load guest exit=$LASTEXITCODE"
$out = reg load HKLM\IS_CTRL_SYS "${c}:\Windows\System32\config\SYSTEM" 2>&1
Log "load ctrl exit=$LASTEXITCODE"

foreach ($side in @('IS_GUEST_SYS', 'IS_CTRL_SYS')) {
    Log "===== $side ====="
    Log '--- Enum\ACPI (device list) ---'
    reg query "HKLM\$side\ControlSet001\Enum\ACPI" 2>&1 | Out-File $log -Append -Encoding utf8
    Log '--- Enum\ACPI\VMBus /s ---'
    reg query "HKLM\$side\ControlSet001\Enum\ACPI\VMBus" /s 2>&1 | Out-File $log -Append -Encoding utf8
    Log '--- Services\vmbus ---'
    reg query "HKLM\$side\ControlSet001\Services\vmbus" 2>&1 | Out-File $log -Append -Encoding utf8
    Log '--- DriverPackages wvmbus root values ---'
    reg query "HKLM\$side\DriverDatabase\DriverPackages\wvmbus.inf_amd64_6d3d752d31d60f91" 2>&1 | Out-File $log -Append -Encoding utf8
}
reg unload HKLM\IS_GUEST_SYS | Out-Null
reg unload HKLM\IS_CTRL_SYS | Out-Null
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Log '=== Phase21 done ==='
