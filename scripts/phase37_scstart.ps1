# Phase 37: decisive diagnostic — Run-key command at logon: sc qc/start/query vmbus (64-bit SCM).
# If sc start succeeds -> driver+CI fine, boot-phase load path is the defect; children appear.
# If it fails -> exact Win32 error code (577 sig / 2 missing / 127 import / 5 access...).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase37_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase37 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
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
reg load HKLM\IS_GUEST_SW "${g}:\Windows\System32\config\SOFTWARE" | Out-Null
$cmd = 'cmd.exe /c sc qc vmbus > C:\vmbusdiag.txt 2>&1 & sc start vmbus >> C:\vmbusdiag.txt 2>&1 & sc query vmbus >> C:\vmbusdiag.txt 2>&1 & sc qc storvsc >> C:\vmbusdiag.txt 2>&1 & sc start storvsc >> C:\vmbusdiag.txt 2>&1'
$out = reg add 'HKLM\IS_GUEST_SW\Microsoft\Windows\CurrentVersion\Run' /v VmbusDiag /t REG_SZ /d $cmd /f 2>&1
Log "Run key exit=$LASTEXITCODE $($out -join ' | ')"
reg unload HKLM\IS_GUEST_SW | Out-Null
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 150s (logon runs sc start)...'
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
    Copy-Item "${g}:\vmbusdiag.txt" "$root\work\guest_vmbusdiag.txt" -Force -ErrorAction SilentlyContinue
    Log "vmbusdiag copied=$(Test-Path "$root\work\guest_vmbusdiag.txt")"
    reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
    $kids = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' })
    Log "VMBUS children count=$([Math]::Max(0, $kids.Count - 1))"
    reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>&1 | Out-File $log -Append -Encoding utf8
    reg unload HKLM\IS_GUEST_SYS | Out-Null
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog9.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase37 done ==='
