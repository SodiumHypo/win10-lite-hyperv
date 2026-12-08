# Phase 40: discriminate \SystemRoot/System32 resolution defect: sc config binPath to drive-letter
# absolute C:\Windows\System32\drivers\... then sc start (64-bit SCM). If loads -> children appear
# and the fix is drive-letter binPath. Diag cmd written to disk to avoid Run-key quoting issues.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase40_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase40 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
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
$cmdContent = @'
@echo off
dir C:\Windows\System32\drivers\vmbus.sys > C:\vmbusdiag3.txt 2>&1
fsutil reparsepoint query C:\Windows\System32\drivers\vmbus.sys >> C:\vmbusdiag3.txt 2>&1
sc config vmbus binPath= "C:\Windows\System32\drivers\vmbus.sys" >> C:\vmbusdiag3.txt 2>&1
sc start vmbus >> C:\vmbusdiag3.txt 2>&1
sc query vmbus >> C:\vmbusdiag3.txt 2>&1
sc config storvsc binPath= "C:\Windows\System32\drivers\storvsc.sys" >> C:\vmbusdiag3.txt 2>&1
sc start storvsc >> C:\vmbusdiag3.txt 2>&1
fltmc filters >> C:\vmbusdiag3.txt 2>&1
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
    Copy-Item "${g}:\vmbusdiag3.txt" "$root\work\guest_vmbusdiag3.txt" -Force -ErrorAction SilentlyContinue
    Log "diag3 copied=$(Test-Path "$root\work\guest_vmbusdiag3.txt")"
    reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
    $kids = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' })
    Log "VMBUS children count=$([Math]::Max(0, $kids.Count - 1))"
    reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>&1 | Out-File $log -Append -Encoding utf8
    reg unload HKLM\IS_GUEST_SYS | Out-Null
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog11.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase40 done ==='
