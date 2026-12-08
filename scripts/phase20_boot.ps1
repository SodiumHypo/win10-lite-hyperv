# Phase 20: decisive Stage A boot observation.
# Facts: VM was booting donor WinPE setup from DVD (CD first in BIOS order, donor ISO attached).
# Fix: detach DVD media, IDE first, ensure MBR partition active, boot 180s with screens,
# then offline check (Enum\VMBUS children, cdrom service/files, logs).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$vmName = 'Win10LiteTest'
$log  = "$root\work\phase20_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase20 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

if ((Get-VM -Name $vmName).State -ne 'Off') {
    Stop-VM -Name $vmName -Force
    foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
}
Set-VMDvdDrive -VMName $vmName -ControllerNumber 1 -ControllerLocation 0 -Path $null
Set-VMBios -VMName $vmName -StartupOrder @('IDE', 'CD', 'LegacyNetworkAdapter', 'Floppy')
Log "dvd path now: $((Get-VMDvdDrive -VMName $vmName).Path)"
Log "startup now: $((Get-VMBios -VMName $vmName).StartupOrder -join ',')"

# MBR boot needs an active partition
$vhd = Mount-VHD -Path $vhdx -Passthru
$disk = $vhd | Get-Disk
$p = $disk | Get-Partition | Select-Object -First 1
Log "partition IsActive=$($p.IsActive)"
if (-not $p.IsActive) { Set-Partition -DiskNumber $disk.Number -PartitionNumber $p.PartitionNumber -IsActive $true; Log 'set active' }
Dismount-VHD -Path $vhdx

Start-VM -Name $vmName
Log 'booting 180s (screens at +60/+120/+180)...'
Start-Sleep -Seconds 60
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_g.png" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 60
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_h.png" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 60
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_i.png" -Force -ErrorAction SilentlyContinue
Stop-VM -Name $vmName -Force
foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }

# offline verification
reg unload HKLM\IS_GUEST_SYS 2>$null | Out-Null
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$disk = $vhd | Get-Disk
$d = $null
foreach ($i in 1..20) {
    $d = ($disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($d) { break }
    Start-Sleep -Seconds 2
}
if (-not $d) { Log 'FATAL no letter'; Dismount-VHD -Path $vhdx; exit 1 }
Log "guest drive=${d}:"
Log "cdrom.sys=$(Test-Path "${d}:\Windows\System32\drivers\cdrom.sys") vmbus.sys=$(Test-Path "${d}:\Windows\System32\drivers\vmbus.sys")"
$out = reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" 2>&1
Log "reg load exit=$LASTEXITCODE $($out -join ' | ')"
if ($LASTEXITCODE -eq 0) {
    $kids = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' })
    Log "VMBUS children count=$([Math]::Max(0, $kids.Count - 1))"
    reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>&1 | Out-File $log -Append -Encoding utf8
    reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\cdrom' /v Start 2>&1 | Out-File $log -Append -Encoding utf8
    reg unload HKLM\IS_GUEST_SYS | Out-Null
}
Copy-Item "${d}:\Windows\INF\setupapi.dev.log" "$root\work\guest_setupapi6.dev.log" -Force -ErrorAction SilentlyContinue
Copy-Item "${d}:\Windows\System32\winevt\Logs\System.evtx" "$root\work\guest_System6.evtx" -Force -ErrorAction SilentlyContinue
Dismount-VHD -Path $vhdx
Log "=== Phase20 done $(Get-Date -Format s) ==="
