# Phase 46: collect candidate binaries + driver hashes for local hook-table byte scan.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase46_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase46 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no letter'; exit 1 }
New-Item -Path "$root\work\hookscan" -ItemType Directory -Force | Out-Null
foreach ($f in @('vmbus.sys', 'storvsc.sys', 'vmgid.sys', 'VMBusHID.sys', 'cdrom.sys')) {
    $p = "${g}:\Windows\System32\drivers\$f"
    if (Test-Path $p) {
        Copy-Item $p "$root\work\hookscan\$f" -Force
        Log "$f sha256=$((Get-FileHash $p -Algorithm SHA256).Hash) sha1=$((Get-FileHash $p -Algorithm SHA1).Hash)"
    }
}
foreach ($f in @('ntoskrnl.exe', 'hal.dll', 'winload.exe', 'services.exe', 'CI.dll',
                 'cng.sys', 'ksecdd.sys', 'clipsp.sys', 'msrpc.sys', 'ntdll.dll',
                 'kernel32.dll', 'KernelBase.dll', 'sechost.dll', 'advapi32.dll',
                 'umpnpmgr.dll', 'cfgmgr32.dll', 'setupapi.dll', 'newdev.dll',
                 'drvinst.exe', 'svchost.exe', 'smss.exe', 'csrss.exe', 'wininit.exe')) {
    $p = "${g}:\Windows\System32\$f"
    if (Test-Path $p) { Copy-Item $p "$root\work\hookscan\$f" -Force } else { Log "missing $f" }
}
Copy-Item "${g}:\Windows\System32\winload.exe" "$root\work\hookscan\winload.exe" -Force -ErrorAction SilentlyContinue
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase46 done ==='
