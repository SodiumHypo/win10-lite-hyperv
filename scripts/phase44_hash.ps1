# Phase 44: hash-blacklist discrimination.
#  vmbusY -> copy of cdrom.sys (non-Hyper-V content, new name): expect RUNNING if hash hook
#  vmgid  -> existing demand service (non-blacklisted content): expect RUNNING
#  vmbusZ -> VMBusHID.sys content (Hyper-V blacklisted hash, new name): expect FAIL
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase44_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase44 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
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
Copy-Item "${g}:\Windows\System32\drivers\cdrom.sys" "${g}:\Windows\System32\drivers\cdromcopy.sys" -Force
if (-not (Test-Path "${g}:\Windows\System32\drivers\VMBusHID.sys")) {
    $repo = Get-ChildItem "${g}:\Windows\System32\DriverStore\FileRepository\wvmbushid.inf_amd64_*" -Directory | Select-Object -First 1
    Copy-Item (Join-Path $repo.FullName 'VMBusHID.sys') "${g}:\Windows\System32\drivers\VMBusHID.sys" -Force
    Log 'VMBusHID.sys copied from DriverStore'
}
$cmdContent = @'
@echo off
sc create vmbusY type= kernel binPath= "C:\Windows\System32\drivers\cdromcopy.sys" > C:\vmbusdiag5.txt 2>&1
sc start vmbusY >> C:\vmbusdiag5.txt 2>&1
sc query vmbusY >> C:\vmbusdiag5.txt 2>&1
sc start vmgid >> C:\vmbusdiag5.txt 2>&1
sc query vmgid >> C:\vmbusdiag5.txt 2>&1
sc create vmbusZ type= kernel binPath= "C:\Windows\System32\drivers\VMBusHID.sys" >> C:\vmbusdiag5.txt 2>&1
sc start vmbusZ >> C:\vmbusdiag5.txt 2>&1
sc query vmbusZ >> C:\vmbusdiag5.txt 2>&1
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
    Copy-Item "${g}:\vmbusdiag5.txt" "$root\work\guest_vmbusdiag5.txt" -Force -ErrorAction SilentlyContinue
    Log "diag5 copied=$(Test-Path "$root\work\guest_vmbusdiag5.txt")"
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog13.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase44 done ==='
