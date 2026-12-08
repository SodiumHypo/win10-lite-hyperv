# Pull guest event logs + ServiceGroupOrder for root-cause of vmbus not enumerating.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase5d_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5d start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
$wl = "${d}:\Windows\System32\winevt\Logs"
foreach ($n in 'System.evtx', 'Microsoft-Windows-CodeIntegrity%4Operational.evtx', 'Microsoft-Windows-Kernel-PnP%4Configuration.evtx') {
    if (Test-Path "$wl\$n") {
        Copy-Item "$wl\$n" "$root\work\guest_$n" -Force
        Log "copied $n"
    } else { Log "absent $n" }
}
reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
Log '--- ServiceGroupOrder ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Control\ServiceGroupOrder' /v List 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- Services\gencounter ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\gencounter' 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path $vhdx
Log "=== Phase5d done $(Get-Date -Format s) ==="
