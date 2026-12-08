# Phase 0 registry inventory #2: vmic* ServiceDll mapping (donor SYSTEM Parameters)
# + svchost group definitions (both SOFTWARE hives). Log: work\phase0_reg2.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase0_reg2.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase0 reg2 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

reg load HKLM\IS_LITE_SYS  "$root\work\mount_lite\Windows\System32\config\SYSTEM"   | Out-Null
reg load HKLM\IS_DONOR_SYS "$root\work\mount_donor\Windows\System32\config\SYSTEM"  | Out-Null
reg load HKLM\IS_LITE_SW   "$root\work\mount_lite\Windows\System32\config\SOFTWARE" | Out-Null
reg load HKLM\IS_DONOR_SW  "$root\work\mount_donor\Windows\System32\config\SOFTWARE"| Out-Null
Log "loads done"

$vmics = 'vmicheartbeat','vmicshutdown','vmictimesync','vmicguestinterface','vmickvpexchange','vmicvss'
foreach ($svc in $vmics) {
    Log "--- DONOR Services\$svc\Parameters ---"
    reg query "HKLM\IS_DONOR_SYS\ControlSet001\Services\$svc\Parameters" 2>&1 | Out-File $log -Append -Encoding utf8
    Log "--- DONOR Services\$svc (full /s) ---"
    reg query "HKLM\IS_DONOR_SYS\ControlSet001\Services\$svc" /s 2>&1 | Out-File $log -Append -Encoding utf8
}

# svchost group definitions: which groups exist and their member lists
foreach ($side in 'LITE','DONOR') {
    Log "--- $side SOFTWARE Svchost (groups) ---"
    reg query "HKLM\IS_${side}_SW\Microsoft\Windows NT\CurrentVersion\Svchost" 2>&1 | Out-File $log -Append -Encoding utf8
}

# does Lite SOFTWARE know ICService-related DLL registrations / icsvc?
Log '--- LITE Services\vmickvpexchange (recheck) ---'
reg query "HKLM\IS_LITE_SYS\ControlSet001\Services\vmickvpexchange" /s 2>&1 | Out-File $log -Append -Encoding utf8

reg unload HKLM\IS_LITE_SYS  | Out-Null
reg unload HKLM\IS_DONOR_SYS | Out-Null
reg unload HKLM\IS_LITE_SW   | Out-Null
reg unload HKLM\IS_DONOR_SW  | Out-Null
Log "=== Phase0 reg2 done $(Get-Date -Format s) ==="
