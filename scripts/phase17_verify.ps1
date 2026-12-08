# Phase 17: fact-find the phase4b offline-check anomaly + longer boot observation.
# 1) VM Off: mount test VHDX RO, log FULL partition layout (numbers/sizes/letters/types),
#    verify Windows/cdrom.sys presence per partition, reg load WITH exit check, Enum query.
# 2) Boot with screens at +60/+120/+180/+240s (desktop judgment; previous hang was Welcome).
# 3) Stop, re-mount RO, post-boot offline check (Enum\VMBUS children, cdrom Start, logs).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$vmName = 'Win10LiteTest'
$log  = "$root\work\phase17_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase17 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

function Wait-Off {
    foreach ($i in 1..30) {
        Start-Sleep -Seconds 2
        if ((Get-VM -Name $vmName).State -eq 'Off') { return }
    }
}
function Inspect-Guest([string]$tag) {
    reg unload HKLM\IS_GUEST_SYS 2>$null | Out-Null
    $vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
    if (-not $vhd) { Log "[$tag] FATAL mount"; return }
    $disk = $vhd | Get-Disk
    Log "[$tag] disk number=$($disk.Number) partitions:"
    $parts = @($disk | Get-Partition)
    foreach ($p in $parts) {
        Log "[$tag]   part#$($p.PartitionNumber) size=$([math]::Round($p.Size/1GB,2))GB letter=$($p.DriveLetter) type=$($p.Type) gpt=$($p.GptType)"
    }
    $d = $null
    foreach ($i in 1..20) {
        $d = ($parts | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
        if ($d) { break }
        Start-Sleep -Seconds 2
        $parts = @($disk | Get-Partition)
    }
    if (-not $d) { Log "[$tag] no letter on any partition"; Dismount-VHD -Path $vhdx; return }
    Log "[$tag] guest drive=${d}:"
    Log "[$tag] Windows dir: $(Test-Path "${d}:\Windows")  drivers dir: $(Test-Path "${d}:\Windows\System32\drivers")"
    Log "[$tag] cdrom.sys: $(Test-Path "${d}:\Windows\System32\drivers\cdrom.sys")  vmbus.sys: $(Test-Path "${d}:\Windows\System32\drivers\vmbus.sys")"
    Log "[$tag] SYSTEM hive: $(Test-Path "${d}:\Windows\System32\config\SYSTEM")"
    $out = reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" 2>&1
    Log "[$tag] reg load exit=$LASTEXITCODE $($out -join ' | ')"
    if ($LASTEXITCODE -eq 0) {
        $kids = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' })
        Log "[$tag] VMBUS children count=$([Math]::Max(0, $kids.Count - 1))"
        reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\cdrom' /v Start 2>&1 | Out-File $log -Append -Encoding utf8
        reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' /s 2>&1 | Out-File $log -Append -Encoding utf8
        reg unload HKLM\IS_GUEST_SYS | Out-Null
    }
    Copy-Item "${d}:\Windows\INF\setupapi.dev.log" "$root\work\guest_setupapi5.dev.log" -Force -ErrorAction SilentlyContinue
    Copy-Item "${d}:\Windows\System32\winevt\Logs\System.evtx" "$root\work\guest_System5.evtx" -Force -ErrorAction SilentlyContinue
    Dismount-VHD -Path $vhdx
}

$vm = Get-VM -Name $vmName
if ($vm.State -ne 'Off') { Stop-VM -Name $vmName -Force; Wait-Off }
Inspect-Guest 'preboot'

Start-VM -Name $vmName
Log 'booting 240s (screens at +60/+120/+180/+240)...'
Start-Sleep -Seconds 60
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_c.png" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 60
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_d.png" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 60
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_e.png" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 60
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_f.png" -Force -ErrorAction SilentlyContinue
Stop-VM -Name $vmName -Force
Wait-Off
Inspect-Guest 'postboot'
Log "=== Phase17 done $(Get-Date -Format s) ==="
