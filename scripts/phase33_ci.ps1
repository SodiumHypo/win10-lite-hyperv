# Phase 33: boot-CI facts: guest CatRoot component catalogs present? vmbus.sys hash vs donor?
# CI policy files (SiPolicy.p7b)? BCD option diff guest vs ctrl? Session Manager diff?
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase33_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase33 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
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
$vc = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$dc = $vc | Get-Disk
$c = $null
foreach ($i in 1..20) {
    $c = ($dc | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($c) { break }; Start-Sleep -Seconds 2
}
if (-not $g -or -not $c) { Log "FATAL letters g=$g c=$c"; exit 1 }

$catDir = 'System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}'
Log "guest CatRoot component count=$((Get-ChildItem "${g}:\Windows\$catDir" -ErrorAction SilentlyContinue | Measure-Object).Count)"
Log "guest Feature04 cat=$(Test-Path "${g}:\Windows\$catDir\Microsoft-Windows-Client-Features-Package04~31bf3856ad364e35~amd64~~10.0.18362.387.cat")"
Log "guest Desktop0110 cat=$(Test-Path "${g}:\Windows\$catDir\Microsoft-Windows-Client-Desktop-Required-Package0110~31bf3856ad364e35~amd64~~10.0.18362.418.cat")"
Log "guest CodeIntegrity dir: $((Get-ChildItem "${g}:\Windows\System32\CodeIntegrity" -Force -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name) -join ', ')"
Log "guest CiPolicies dir: $((Get-ChildItem "${g}:\Windows\System32\CodeIntegrity\CiPolicies\Active" -Force -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name) -join ', ')"
Log "guest vmbus sha=$((Get-FileHash "${g}:\Windows\System32\drivers\vmbus.sys").Hash.Substring(0,16))"
Log "ctrl  vmbus sha=$((Get-FileHash "${c}:\Windows\System32\drivers\vmbus.sys").Hash.Substring(0,16))"
Log "ctrl CatRoot component count=$((Get-ChildItem "${c}:\Windows\$catDir" -ErrorAction SilentlyContinue | Measure-Object).Count)"
Log '--- guest BCD default ---'
bcdedit /store "${g}:\Boot\BCD" /enum '{default}' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- ctrl BCD default ---'
bcdedit /store "${c}:\Boot\BCD" /enum '{default}' 2>&1 | Out-File $log -Append -Encoding utf8
reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_CTRL_SYS "${c}:\Windows\System32\config\SYSTEM" | Out-Null
Log '--- guest Session Manager values ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Control\Session Manager' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- ctrl Session Manager values ---'
reg query 'HKLM\IS_CTRL_SYS\ControlSet001\Control\Session Manager' 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
reg unload HKLM\IS_CTRL_SYS | Out-Null
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Log '=== Phase33 done ==='
