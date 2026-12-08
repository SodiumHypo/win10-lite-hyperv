# Phase 31: post-boot state of vmbus service (Start rewritten by specialize?) + on-disk setup scripts.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase31_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase31 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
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
Log '--- post-boot Services\vmbus ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\vmbus' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- post-boot ACPI\VMBus\0 (ProblemCode?) ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\ACPI\VMBus\0' 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
Log '--- on-disk setup scripts ---'
Get-ChildItem "${g}:\Windows\Setup\Scripts" -ErrorAction SilentlyContinue | ForEach-Object { Log "script: $($_.Name)" }
foreach ($f in @('SetupComplete.cmd', 'computername.cmd', 'hklm.cmd')) {
    $p = "${g}:\Windows\Setup\Scripts\$f"
    if (Test-Path $p) { Log "--- $f ---"; Get-Content $p -ErrorAction SilentlyContinue | Out-File $log -Append -Encoding utf8 }
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase31 done ==='
