# Check all ControlSets in guest hive: Select values + vmbus/cdrom presence per set.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase5f_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5f start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
Log '--- root subkeys (ControlSets) ---'
reg query 'HKLM\IS_GUEST_SYS' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- Select ---'
reg query 'HKLM\IS_GUEST_SYS\Select' 2>&1 | Out-File $log -Append -Encoding utf8
foreach ($cs in 'ControlSet001', 'ControlSet002', 'ControlSet003') {
    foreach ($svc in 'vmbus', 'cdrom', 'VMBusHID') {
        reg query "HKLM\IS_GUEST_SYS\$cs\Services\$svc" /v Start >$null 2>&1
        Log "$cs Services\$svc Start: $(if ($LASTEXITCODE -eq 0) {'PRESENT'} else {'absent'})"
    }
    reg query "HKLM\IS_GUEST_SYS\$cs\Enum\VMBUS" >$null 2>&1
    Log "$cs Enum\VMBUS: $(if ($LASTEXITCODE -eq 0) {'PRESENT'} else {'absent'})"
}
reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path $vhdx
Log "=== Phase5f done $(Get-Date -Format s) ==="
