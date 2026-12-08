# Phase 42: hunt the ImagePath rewriter. Post-boot ImagePath of vmbus/storvsc/VMBusHID;
# diff service name lists guest vs ctrl (Lite-added hack services); Run keys both SOFTWARE hives.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase42_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase42 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
foreach ($h in 'IS_GUEST_SYS','IS_CTRL_SYS','IS_GUEST_SW','IS_CTRL_SW') { reg unload "HKLM\$h" 2>$null | Out-Null }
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
reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_CTRL_SYS "${c}:\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_GUEST_SW "${g}:\Windows\System32\config\SOFTWARE" | Out-Null
reg load HKLM\IS_CTRL_SW "${c}:\Windows\System32\config\SOFTWARE" | Out-Null
foreach ($s in @('vmbus','storvsc','VMBusHID')) {
    Log "--- post-boot $s ImagePath ---"
    reg query "HKLM\IS_GUEST_SYS\ControlSet001\Services\$s" /v ImagePath 2>&1 | Out-File $log -Append -Encoding utf8
}
$gs = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' } | ForEach-Object { ($_ -split '\\')[-1] })
$cs = @(reg query 'HKLM\IS_CTRL_SYS\ControlSet001\Services' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' } | ForEach-Object { ($_ -split '\\')[-1] })
Log "guest-only services: $((Compare-Object $gs $cs | Where-Object { $_.SideIndicator -eq '<=' } | ForEach-Object { $_.InputObject }) -join ', ')"
Log '--- guest Run keys ---'
reg query 'HKLM\IS_GUEST_SW\Microsoft\Windows\CurrentVersion\Run' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- guest RunOnce ---'
reg query 'HKLM\IS_GUEST_SW\Microsoft\Windows\CurrentVersion\RunOnce' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- guest Winlogon Userinit/Shell ---'
reg query 'HKLM\IS_GUEST_SW\Microsoft\Windows NT\CurrentVersion\Winlogon' /v Userinit 2>&1 | Out-File $log -Append -Encoding utf8
reg query 'HKLM\IS_GUEST_SW\Microsoft\Windows NT\CurrentVersion\Winlogon' /v Shell 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
reg unload HKLM\IS_CTRL_SYS | Out-Null
reg unload HKLM\IS_GUEST_SW | Out-Null
reg unload HKLM\IS_CTRL_SW | Out-Null
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Log '=== Phase42 done ==='
