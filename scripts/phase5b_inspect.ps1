# Inspect guest Enum buses + vmbus service + present device classes (offline, RO).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase5b_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5b start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
Log "guest drive=${d}:"
reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
Log "load exit=$LASTEXITCODE"

Log '--- Enum\ACPI subkeys ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\ACPI' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- Enum\PCI subkeys ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\PCI' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- Enum root subkeys ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- Services\vmbus /s ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\vmbus' /s 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- Control\Class subkeys ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Control\Class' 2>&1 | Out-File $log -Append -Encoding utf8

reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path $vhdx
Log "=== Phase5b done $(Get-Date -Format s) ==="
