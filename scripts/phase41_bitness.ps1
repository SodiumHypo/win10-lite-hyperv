# Phase 41: PE bitness of guest PnP/SCM/shell chain binaries (32-bit Lite defect hunt).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase41_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
function PEMachine($path) {
    if (-not (Test-Path $path)) { return 'MISSING' }
    $b = [IO.File]::ReadAllBytes($path)
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    "0x{0:X4}" -f [BitConverter]::ToUInt16($b, $pe + 4)
}
"=== Phase41 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no letter'; exit 1 }
foreach ($f in @('cmd.exe', 'sc.exe', 'drvinst.exe', 'svchost.exe', 'explorer.exe', 'services.exe',
                 'smss.exe', 'csrss.exe', 'wininit.exe', 'winlogon.exe', 'LogonUI.exe',
                 'System32\ntdll.dll', 'SysWow64\ntdll.dll', 'System32\kernel32.dll',
                 'System32\setupapi.dll', 'System32\cfgmgr32.dll', 'System32\newdev.dll',
                 'System32\umpnpmgr.dll', 'System32\umpo.dll', 'System32\devrtl.dll')) {
    if ($f -eq 'explorer.exe') { $p = "${g}:\Windows\explorer.exe" }
    elseif ($f -notmatch '\\') { $p = "${g}:\Windows\System32\$f" }
    else { $p = "${g}:\Windows\$f" }
    Log "$f = $(PEMachine $p)"
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase41 done ==='
