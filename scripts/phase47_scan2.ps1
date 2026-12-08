# Phase 47: corrected collection (drivers subdir + bootmgr) for extended hook scan.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase47_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase47 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no letter'; exit 1 }
Copy-Item "${g}:\bootmgr" "$root\work\hookscan\bootmgr.bin" -Force
foreach ($f in @('cng.sys', 'ksecdd.sys', 'clipsp.sys', 'msrpc.sys', 'Wdf01000.sys', 'WDFLDR.SYS',
                 'mssecflt.sys', 'WdFilter.sys', 'CI.dll', 'clfs.sys', 'tm.sys', 'pshed.dll',
                 'bootvid.dll', 'fltMgr.sys', 'werkernel.sys', 'ntosext.sys')) {
    $p = "${g}:\Windows\System32\drivers\$f"
    if (Test-Path $p) { Copy-Item $p "$root\work\hookscan\$f" -Force } else { Log "missing drivers\$f" }
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase47 done ==='
