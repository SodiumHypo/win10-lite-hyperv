# Phase 12: (a) drop vmbus\Parameters\Winsock (references wshhyperv.dll absent in Lite -> logon hang)
# (b) provide oemN.cat copies of the component catalog for boot-CI oem package lookup.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$md   = "$root\work\mount_donor"
$log  = "$root\work\phase12_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase12 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
if (-not (Test-Path "$ml\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\install.wim" /Index:1 /MountDir:"$ml" | Out-File $log -Append -Encoding utf8
    Log "mount lite exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { exit 1 }
}
if (-not (Test-Path "$md\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\donor_install.wim" /Index:2 /MountDir:"$md" /ReadOnly | Out-File $log -Append -Encoding utf8
    Log "mount donor exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { exit 1 }
}

reg load HKLM\IS_LITE_SYS "$ml\Windows\System32\config\SYSTEM" | Out-Null
reg delete 'HKLM\IS_LITE_SYS\ControlSet001\Services\vmbus\Parameters\Winsock' /f | Out-Null
Log "delete vmbus Winsock exit=$LASTEXITCODE"
foreach ($svc in 'vmbus', 'VMBusHID', 'hyperkbd', 'storvsc', 'vmgid', 'gencounter') {
    Log "--- Parameters of $svc ---"
    reg query "HKLM\IS_LITE_SYS\ControlSet001\Services\$svc\Parameters" /s 2>&1 | Out-File $log -Append -Encoding utf8
}
reg query 'HKLM\IS_LITE_SYS\ControlSet001\Services\Wdf01000' /v Start 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_LITE_SYS | Out-Null

# oemN.cat for boot-CI oem package catalog lookup (oem1-6 = our six packages)
$cr = 'System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}'
$src = "$md\Windows\$cr\Microsoft-Windows-Client-Features-Package04~31bf3856ad364e35~amd64~~10.0.18362.387.cat"
foreach ($i in 1..6) {
    Copy-Item $src "$ml\Windows\$cr\oem$i.cat" -Force
    Log "oem$i.cat copied=$(Test-Path "$ml\Windows\$cr\oem$i.cat")"
}
dism /English /Unmount-Image /MountDir:"$ml" /Commit | Out-File $log -Append -Encoding utf8
Log "commit exit=$LASTEXITCODE"
Log "=== Phase12 done $(Get-Date -Format s) ==="
