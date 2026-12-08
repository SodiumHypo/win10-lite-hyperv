# Inspect ACPI\VMBus + Gen_Counter device instance values (Service/ConfigFlags/Driver).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase5c_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5c start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null

foreach ($dev in 'VMBus', 'Hyper_V_Gen_Counter_V1', 'PNP0A03') {
    Log "--- Enum\ACPI\$dev /s ---"
    reg query "HKLM\IS_GUEST_SYS\ControlSet001\Enum\ACPI\$dev" /s 2>&1 | Out-File $log -Append -Encoding utf8
}
Log '--- Enum\IDE CdRom instance /s ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\IDE' /s 2>&1 | Out-File $log -Append -Encoding utf8

reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path $vhdx
Log "=== Phase5c done $(Get-Date -Format s) ==="
