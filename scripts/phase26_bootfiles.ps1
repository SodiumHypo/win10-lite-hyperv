# Phase 26: swap guest boot files (bootmgr + winload.exe) to pristine donor 18363 versions.
# Facts: SysWow64 NOT_LOADED persists even with the x64 file present there and absolute
# ImagePath -> the 32-bit Gen1 winload (19044/Lite) fails the load and never falls back;
# donor 18363 winload boots the same relative ImagePath fine. BCD store is cross-build compatible.
# Test on VHDX only; WIM untouched until verified.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase26_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase26 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vmName = 'Win10LiteTest'
if ((Get-VM -Name $vmName).State -ne 'Off') {
    Stop-VM -Name $vmName -Force
    foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
}
$vc = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$dc = $vc | Get-Disk
$c = $null
foreach ($i in 1..20) {
    $c = ($dc | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($c) { break }; Start-Sleep -Seconds 2
}
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $c -or -not $g) { Log "FATAL letters c=$c g=$g"; exit 1 }

foreach ($pair in @(
    @("${c}:\bootmgr", "${g}:\bootmgr"),
    @("${c}:\Windows\System32\winload.exe", "${g}:\Windows\System32\winload.exe"))) {
    $src = $pair[0]; $dst = $pair[1]
    Log "src $src exists=$(Test-Path $src) ver=$((Get-Item $src -Force -ErrorAction SilentlyContinue).VersionInfo.FileVersion)"
    if (Test-Path $dst) { (Get-Item $dst -Force).Attributes = 'Normal' }
    Copy-Item $src $dst -Force
    Log "copied -> $dst ver=$((Get-Item $dst -Force).VersionInfo.FileVersion)"
}
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 120s...'
Start-Sleep -Seconds 100
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_l.png" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 20
Stop-VM -Name $vmName -Force
foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if ($g) {
    reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
    $kids = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' })
    Log "VMBUS children count=$([Math]::Max(0, $kids.Count - 1))"
    reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>&1 | Out-File $log -Append -Encoding utf8
    reg unload HKLM\IS_GUEST_SYS | Out-Null
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog4.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase26 done ==='
