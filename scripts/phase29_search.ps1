# Phase 29: find the registry value(s) that carry the SysWow64\vmbus path / vmbus.sys references.
# Start=0 and Start=1 both produce SysWow64 NOT_LOADED with no 64-bit load record -> the path
# string likely lives in a value we have not inspected (package Configurations, Parameters, ...).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase29_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase29 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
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
Log '--- values containing SysWow64 ---'
reg query 'HKLM\IS_GUEST_SYS' /s /f 'SysWow64' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- values containing vmbus.sys ---'
reg query 'HKLM\IS_GUEST_SYS' /s /f 'vmbus.sys' 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase29 done ==='
