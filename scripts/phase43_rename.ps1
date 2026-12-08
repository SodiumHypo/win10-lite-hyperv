# Phase 43: name-hook discrimination. Copy vmbus.sys -> vmbus2.sys; at logon:
#  (a) sc config vmbus binPath=vmbus2.sys + sc start  (service name same, file name changed)
#  (b) sc create vmbusX binPath=vmbus.sys + sc start   (file name same, service name changed)
# If (a) loads -> hook keys on file name; if (b) loads -> hook keys on service name;
# if both fail -> not a name hook (content/CI/kernel-path issue).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase43_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase43 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vmName = 'Win10LiteTest'
if ((Get-VM -Name $vmName).State -ne 'Off') {
    Stop-VM -Name $vmName -Force
    foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
}
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no letter'; exit 1 }
Copy-Item "${g}:\Windows\System32\drivers\vmbus.sys" "${g}:\Windows\System32\drivers\vmbus2.sys" -Force
$cmdContent = @'
@echo off
sc config vmbus binPath= "C:\Windows\System32\drivers\vmbus2.sys" > C:\vmbusdiag4.txt 2>&1
sc start vmbus >> C:\vmbusdiag4.txt 2>&1
sc query vmbus >> C:\vmbusdiag4.txt 2>&1
sc create vmbusX type= kernel binPath= "C:\Windows\System32\drivers\vmbus.sys" >> C:\vmbusdiag4.txt 2>&1
sc start vmbusX >> C:\vmbusdiag4.txt 2>&1
sc query vmbusX >> C:\vmbusdiag4.txt 2>&1
'@
Set-Content -Path "${g}:\vmbusdiag.cmd" -Value $cmdContent -Encoding ASCII
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 150s...'
Start-Sleep -Seconds 150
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
    Copy-Item "${g}:\vmbusdiag4.txt" "$root\work\guest_vmbusdiag4.txt" -Force -ErrorAction SilentlyContinue
    Log "diag4 copied=$(Test-Path "$root\work\guest_vmbusdiag4.txt")"
    reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
    $kids = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' })
    Log "VMBUS children count=$([Math]::Max(0, $kids.Count - 1))"
    reg unload HKLM\IS_GUEST_SYS | Out-Null
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog12.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase43 done ==='
