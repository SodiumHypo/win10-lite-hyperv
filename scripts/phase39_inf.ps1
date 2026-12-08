# Phase 39: post-boot raw ImagePath + wvmbus.inf AddService/ServiceBinary dirids + ntbtlog10 ordering.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase39_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase39 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
reg unload HKLM\IS_GUEST_SYS 2>$null | Out-Null
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no letter'; exit 1 }
reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
Log '--- post-boot Services\vmbus full ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\vmbus' /s 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- post-boot Services\storvsc ImagePath ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\storvsc' /v ImagePath 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- post-boot Services\VMBusHID ImagePath ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\VMBusHID' /v ImagePath 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- post-boot Services\cdrom ImagePath ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\cdrom' /v ImagePath 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
Copy-Item "${g}:\Windows\INF\wvmbus.inf" "$root\work\guest_wvmbus2.inf" -Force
Copy-Item "${g}:\Windows\INF\wstorvsc.inf" "$root\work\guest_wstorvsc2.inf" -Force
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '--- wvmbus.inf AddService/ServiceBinary ---'
Select-String -Path "$root\work\guest_wvmbus2.inf" -Pattern 'AddService|ServiceBinary|SysWow64|wow64' -Context 0,2 |
    ForEach-Object { $_.Line; $_.Context.PostContext } | Out-File $log -Append -Encoding utf8
Log '--- ntbtlog10 Wdf lines + last 12 ---'
Select-String -Path "$root\work\guest_ntbtlog10.txt" -Pattern 'Wdf|WDFLDR' | ForEach-Object { $_.Line } | Out-File $log -Append -Encoding utf8
Get-Content "$root\work\guest_ntbtlog10.txt" -Tail 12 | Out-File $log -Append -Encoding utf8
Log '=== Phase39 done ==='
