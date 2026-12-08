# Phase 23: file-level facts on guest vmbus.sys (PE machine/version/hash vs donor),
# raw ImagePath, class node list, ntbtlog head. Offline, no boot.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase23_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase23 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
function PEInfo($path) {
    if (-not (Test-Path $path)) { return 'MISSING' }
    $b = [IO.File]::ReadAllBytes($path)
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    $machine = [BitConverter]::ToUInt16($b, $pe + 4)
    $sha = (Get-FileHash $path -Algorithm SHA256).Hash.Substring(0, 16)
    $ver = (Get-Item $path).VersionInfo.FileVersion
    "machine=0x{0:X4} size={1} ver={2} sha={3}" -f $machine, $b.Length, $ver, $sha
}
reg unload HKLM\IS_GUEST_SYS 2>$null | Out-Null
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no letter'; exit 1 }
Log "guest vmbus.sys: $(PEInfo "${g}:\Windows\System32\drivers\vmbus.sys")"
Log "guest SysWow64 vmbus.sys: $(PEInfo "${g}:\Windows\SysWow64\drivers\vmbus.sys")"
Log "guest Wdf01000.sys: $(PEInfo "${g}:\Windows\System32\drivers\Wdf01000.sys")"
Log "guest vmgencounter.sys: $(PEInfo "${g}:\Windows\System32\drivers\vmgencounter.sys")"
# donor reference copies from DriverStore repository on guest (staged by DISM)
$repo = Get-ChildItem "${g}:\Windows\System32\DriverStore\FileRepository\wvmbus.inf_amd64_*" -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
if ($repo) { Log "guest DriverStore wvmbus vmbus.sys: $(PEInfo (Join-Path $repo.FullName 'vmbus.sys'))" }
reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
Log '--- raw ImagePath ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\vmbus' /v ImagePath 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- class nodes ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Control\Class\{4d36e97d-e325-11ce-bfc1-08002be10318}' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- vmbus Parameters ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\vmbus\Parameters' /s 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '--- ntbtlog head ---'
Get-Content "$root\work\guest_ntbtlog.txt" -TotalCount 25 | Out-File $log -Append -Encoding utf8
Log '=== Phase23 done ==='
