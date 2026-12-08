# Phase 51: bounded vmguest alternate-version bypass test (user's idea).
# Place 6.3.9600 vmbus/storvsc (+winhv/vmbkmcl deps) under new names, add update.cat to CatRoot,
# sc start at logon. Error 2 = string-hook; 577 = hash-hook bypassed but CI; 31/1075 = passed hook,
# dependency/entry issue; RUNNING = bypass works.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase51_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase51 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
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
$src = Get-ChildItem "$root\work\vmguest\x64_6x\amd64_wvmbus.inf_*" -Directory | Select-Object -First 1
$srcS = Get-ChildItem "$root\work\vmguest\x64_6x\amd64_wstorvsc.inf_*" -Directory | Select-Object -First 1
Copy-Item (Join-Path $src.FullName 'vmbus.sys') "${g}:\Windows\System32\drivers\vmbusG.sys" -Force
Copy-Item (Join-Path $src.FullName 'winhv.sys') "${g}:\Windows\System32\drivers\winhvG.sys" -Force
Copy-Item (Join-Path $src.FullName 'vmbkmcl.sys') "${g}:\Windows\System32\drivers\vmbkmclG.sys" -Force
Copy-Item (Join-Path $srcS.FullName 'storvsc.sys') "${g}:\Windows\System32\drivers\storvscG.sys" -Force
Copy-Item "$root\work\vmguest\x64_6x\update.cat" "${g}:\Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}\vmguest6x.cat" -Force
Log 'files placed'
$cmdContent = @'
@echo off
sc create vmbusG type= kernel binPath= "C:\Windows\System32\drivers\vmbusG.sys" > C:\vmbusdiag7.txt 2>&1
sc start vmbusG >> C:\vmbusdiag7.txt 2>&1
sc query vmbusG >> C:\vmbusdiag7.txt 2>&1
sc create storvscG type= kernel binPath= "C:\Windows\System32\drivers\storvscG.sys" >> C:\vmbusdiag7.txt 2>&1
sc start storvscG >> C:\vmbusdiag7.txt 2>&1
sc query storvscG >> C:\vmbusdiag7.txt 2>&1
'@
Set-Content -Path "${g}:\vmbusdiag.cmd" -Value $cmdContent -Encoding ASCII
reg load HKLM\IS_GUEST_SW "${g}:\Windows\System32\config\SOFTWARE" | Out-Null
$out = reg add 'HKLM\IS_GUEST_SW\Microsoft\Windows\CurrentVersion\Run' /v VmbusDiag /t REG_SZ /d 'C:\vmbusdiag.cmd' /f 2>&1
Log "Run key exit=$LASTEXITCODE"
reg unload HKLM\IS_GUEST_SW | Out-Null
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
    Copy-Item "${g}:\vmbusdiag7.txt" "$root\work\guest_vmbusdiag7.txt" -Force -ErrorAction SilentlyContinue
    Log "diag7 copied=$(Test-Path "$root\work\guest_vmbusdiag7.txt")"
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog14.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase51 done ==='
