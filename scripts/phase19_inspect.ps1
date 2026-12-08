# Phase 19: standalone ground-truth inspection of the test VHDX (VM off, no concurrent jobs).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase19_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase19 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
Log "vm state=$((Get-VM -Name 'Win10LiteTest').State)"
reg unload HKLM\IS_GUEST_SYS 2>$null | Out-Null
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$disk = $vhd | Get-Disk
Log "disk=$($disk.Number) size=$([math]::Round($disk.Size/1GB,1))GB"
$parts = @($disk | Get-Partition)
foreach ($p in $parts) { Log "part#$($p.PartitionNumber) size=$([math]::Round($p.Size/1GB,2))GB letter=$($p.DriveLetter) type=$($p.Type)" }
$d = $null
foreach ($i in 1..20) {
    $d = ($parts | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($d) { break }
    Start-Sleep -Seconds 2
    $parts = @($disk | Get-Partition)
}
if (-not $d) { Log 'no letter'; Dismount-VHD -Path $vhdx; exit 1 }
Log "drive=${d}:"
Log "root entries: $((Get-ChildItem "${d}:\" -Force -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name) -join ', ')"
Log "Windows=$(Test-Path "${d}:\Windows") drivers=$(Test-Path "${d}:\Windows\System32\drivers")"
Log "cdrom.sys=$(Test-Path "${d}:\Windows\System32\drivers\cdrom.sys") vmbus.sys=$(Test-Path "${d}:\Windows\System32\drivers\vmbus.sys")"
Log "drivers file count=$((Get-ChildItem "${d}:\Windows\System32\drivers" -ErrorAction SilentlyContinue | Measure-Object).Count)"
Log "SYSTEM hive=$(Test-Path "${d}:\Windows\System32\config\SYSTEM")"
$out = reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" 2>&1
Log "reg load exit=$LASTEXITCODE $($out -join ' | ')"
if ($LASTEXITCODE -eq 0) {
    reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>&1 | Out-File $log -Append -Encoding utf8
    reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\cdrom' /v Start 2>&1 | Out-File $log -Append -Encoding utf8
    reg unload HKLM\IS_GUEST_SYS | Out-Null
}
Dismount-VHD -Path $vhdx
Log '=== Phase19 done ==='
