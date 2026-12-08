# Phase 34: enable verbose SetupAPI logging (SOFTWARE\...\Setup\LogLevel) and boot once;
# pull setupapi.dev.log to see why ACPI\VMBus devnode is never started/installed.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase34_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase34 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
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
$out = reg add 'HKLM\IS_GUEST_SW\Microsoft\Windows\CurrentVersion\Setup' /v LogLevel /t REG_DWORD /d 0x2000FFFF /f 2>&1
Log "LogLevel exit=$LASTEXITCODE $($out -join ' | ')"
reg unload HKLM\IS_GUEST_SW | Out-Null
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Start-VM -Name $vmName
Log 'booting 120s...'
Start-Sleep -Seconds 120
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
    Copy-Item "${g}:\Windows\INF\setupapi.dev.log" "$root\work\guest_setupapi8.dev.log" -Force -ErrorAction SilentlyContinue
    Log "setupapi8 size=$((Get-Item "$root\work\guest_setupapi8.dev.log" -ErrorAction SilentlyContinue).Length)"
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase34 done ==='
