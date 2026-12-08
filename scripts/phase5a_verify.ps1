# Phase 5a (Stage A objective verification): stop test VM, mount its VHDX read-only,
# inspect guest PnP results (VMBus/CDROM device instances, installed driver files,
# setupapi.dev.log). Log: work\phase5a_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$vmName = 'Win10LiteTest'
$log  = "$root\work\phase5a_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5a start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

$vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
if ($vm -and $vm.State -ne 'Off') {
    Stop-VM -Name $vmName -Force
    Log 'test VM force-stopped (disposable)'
    foreach ($i in 1..30) {
        Start-Sleep -Seconds 2
        if ((Get-VM -Name $vmName).State -eq 'Off') { break }
    }
    Log "VM state now: $((Get-VM -Name $vmName).State)"
}

# mount with retry (worker process may still hold the file briefly after stop)
$vhd = $null
foreach ($i in 1..10) {
    try { $vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru -ErrorAction Stop; break }
    catch { Log "mount attempt $i failed: $_"; Start-Sleep -Seconds 3 }
}
if (-not $vhd) { Log 'FATAL: cannot mount VHDX'; exit 1 }
$part = $vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1
$d = $part.DriveLetter
if (-not $d) { Dismount-VHD -Path $vhdx; Log 'FATAL: no drive letter'; exit 1 }
Log "guest drive=${d}:"

Log '--- installed driver files in guest ---'
foreach ($f in 'vmbus.sys', 'VMBusHID.sys', 'hyperkbd.sys', 'cdrom.sys', 'storvsc.sys', 'vmgid.sys', 'vmgencounter.sys') {
    Log "$f : $(if (Test-Path "${d}:\Windows\System32\drivers\$f") {'OK'} else {'MISSING'})"
}
Log "vmbuspipe.dll : $(if (Test-Path "${d}:\Windows\System32\vmbuspipe.dll") {'OK'} else {'MISSING'})"

Copy-Item "${d}:\Windows\INF\setupapi.dev.log" "$root\work\guest_setupapi.dev.log" -Force -ErrorAction SilentlyContinue
Log "setupapi.dev.log copied=$(Test-Path "$root\work\guest_setupapi.dev.log")"

reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
Log '--- guest Enum\VMBUS (device instances) ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' /s 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- guest Enum\IDE (CDROM instances) ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\IDE' /s 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- guest Services\cdrom ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\cdrom' 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path $vhdx
Log "=== Phase5a done $(Get-Date -Format s) ==="
