# Phase 22: KMDF hypothesis + boot-log ground truth.
# Guest ACPI\VMBus lacks Device Parameters\WDF (ctrl has it) -> vmbus is KMDF client.
# If Lite Wdf01000 is not boot-start, boot-start vmbus silently fails (ErrorControl=1, logs stripped).
# Facts: Wdf01000 service both sides; System class driver nodes; wvmbus.inf KMDF sections;
# then enable bootlog, boot 120s, pull ntbtlog.txt (loaded vs did-not-load drivers).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase22_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase22 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
foreach ($h in 'IS_GUEST_SYS','IS_CTRL_SYS') { reg unload "HKLM\$h" 2>$null | Out-Null }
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
$vc = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$dc = $vc | Get-Disk
$c = $null
foreach ($i in 1..20) {
    $c = ($dc | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($c) { break }; Start-Sleep -Seconds 2
}
if (-not $g -or -not $c) { Log "FATAL letters g=$g c=$c"; exit 1 }
reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_CTRL_SYS "${c}:\Windows\System32\config\SYSTEM" | Out-Null

foreach ($side in @('IS_GUEST_SYS','IS_CTRL_SYS')) {
    Log "===== $side Services\Wdf01000 ====="
    reg query "HKLM\$side\ControlSet001\Services\Wdf01000" 2>&1 | Out-File $log -Append -Encoding utf8
}
Log '===== guest System class driver node 0019 ====='
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Control\Class\{4d36e97d-e325-11ce-bfc1-08002be10318}\0019' 2>&1 | Out-File $log -Append -Encoding utf8
Log '===== ctrl System class driver node 0022 ====='
reg query 'HKLM\IS_CTRL_SYS\ControlSet001\Control\Class\{4d36e97d-e325-11ce-bfc1-08002be10318}\0022' 2>&1 | Out-File $log -Append -Encoding utf8
Copy-Item "${g}:\Windows\INF\wvmbus.inf" "$root\work\guest_wvmbus.inf" -Force
reg unload HKLM\IS_GUEST_SYS | Out-Null
reg unload HKLM\IS_CTRL_SYS | Out-Null
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"

# enable boot logging in guest BCD (offline store)
$out = bcdedit /store "${g}:\Boot\BCD" /set '{default}' bootlog on 2>&1
Log "bcdedit bootlog exit=$LASTEXITCODE $($out -join ' | ')"
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 120s for ntbtlog...'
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
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog.txt" -Force -ErrorAction SilentlyContinue
    Log "ntbtlog copied=$(Test-Path "$root\work\guest_ntbtlog.txt")"
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase22 done ==='
