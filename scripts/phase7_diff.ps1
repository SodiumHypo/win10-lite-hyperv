# Diff Lite guest vs donor-control guest: vmbus service, driver node, DriverDatabase package registration.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase7_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase7 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vhL = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$vhD = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$dL = ($vhL | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
$dD = ($vhD | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
reg load HKLM\IS_L_SYS "${dL}:\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_D_SYS "${dD}:\Windows\System32\config\SYSTEM" | Out-Null

foreach ($side in 'L', 'D') {
    Log "########## side $side ##########"
    Log '--- DriverDatabase\DriverPackages subkeys ---'
    reg query "HKLM\IS_${side}_SYS\DriverDatabase\DriverPackages" 2>&1 | Out-File $log -Append -Encoding utf8
    Log '--- Class {4d36e97d} subkeys ---'
    reg query "HKLM\IS_${side}_SYS\ControlSet001\Control\Class\{4d36e97d-e325-11ce-bfc1-08002be10318}" 2>&1 | Out-File $log -Append -Encoding utf8
}
# driver node bound to ACPI\VMBus on each side
foreach ($side in 'L', 'D') {
    $q = reg query "HKLM\IS_${side}_SYS\ControlSet001\Enum\ACPI\VMBus\0" /v Driver 2>$null
    if ($q -match 'REG_SZ\s+(\S+)') {
        $node = $Matches[1]
        Log "--- side $side driver node $node ---"
        reg query "HKLM\IS_${side}_SYS\ControlSet001\Control\Class\$node" 2>&1 | Out-File $log -Append -Encoding utf8
    }
}
# full package entries mentioning vmbus in DriverDatabase (both sides)
foreach ($side in 'L', 'D') {
    Log "########## side $side DriverDatabase vmbus entries ##########"
    $keys = reg query "HKLM\IS_${side}_SYS\DriverDatabase\DriverPackages" 2>$null
    foreach ($k in $keys) {
        if ($k -match 'vmbus|oem1\.inf') {
            Log "--- $k ---"
            reg query $k /s 2>&1 | Out-File $log -Append -Encoding utf8
        }
    }
}
reg unload HKLM\IS_L_SYS | Out-Null
reg unload HKLM\IS_D_SYS | Out-Null
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Log "=== Phase7 done $(Get-Date -Format s) ==="
