# Phase 4b: re-apply fixed WIM to test VHDX, boot 90s, then offline-verify
# VMBUS children + cdrom install (Stage A objective verification). Log: work\phase4b_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$wim  = "$root\work\install.wim"
$vhdx = "$root\work\Win10LiteTest.vhdx"
$vmName = 'Win10LiteTest'
$log  = "$root\work\phase4b_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase4b start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

function Wait-Off {
    foreach ($i in 1..30) {
        Start-Sleep -Seconds 2
        if ((Get-VM -Name $vmName).State -eq 'Off') { return }
    }
}
function Mount-Guest([switch]$ReadOnly) {
    foreach ($i in 1..10) {
        try {
            if ($ReadOnly) { return Mount-VHD -Path $vhdx -ReadOnly -Passthru -ErrorAction Stop }
            return Mount-VHD -Path $vhdx -Passthru -ErrorAction Stop
        } catch { Start-Sleep -Seconds 3 }
    }
    return $null
}

$vm = Get-VM -Name $vmName
if ($vm.State -ne 'Off') { Stop-VM -Name $vmName -Force; Wait-Off }

# --- re-apply ---
$vhd = Mount-Guest
if (-not $vhd) { Log 'FATAL mount for apply'; exit 1 }
$disk = $vhd | Get-Disk
$d = $null
foreach ($i in 1..20) {
    $d = ($disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($d) { break }
    Start-Sleep -Seconds 2
}
if (-not $d) { Log 'FATAL no letter for apply'; Dismount-VHD -Path $vhdx; exit 1 }
Format-Volume -DriveLetter $d -FileSystem NTFS -NewFileSystemLabel 'System' -Confirm:$false | Out-Null
dism /English /Apply-Image /ImageFile:"$wim" /Index:1 /ApplyDir:"${d}:\" | Out-File $log -Append -Encoding utf8
Log "apply exit=$LASTEXITCODE"
if ($LASTEXITCODE -ne 0) { Dismount-VHD -Path $vhdx; Log 'FATAL apply'; exit 1 }
bcdboot "${d}:\Windows" /s "${d}:" /f BIOS | Out-File $log -Append -Encoding utf8
Log "bcdboot exit=$LASTEXITCODE"
Dismount-VHD -Path $vhdx

# --- boot (screen captures inside the 90s window save a separate boot cycle) ---
Start-VM -Name $vmName
Log 'booting 90s (screens at +45s/+85s)...'
Start-Sleep -Seconds 45
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_a.png" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 40
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_b.png" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 5
Stop-VM -Name $vmName -Force
Wait-Off
Log 'stopped for offline verification'

# --- offline verify ---
$vhd = Mount-Guest -ReadOnly
if (-not $vhd) { Log 'FATAL mount'; exit 1 }
$disk = $vhd | Get-Disk
$d = $null
foreach ($i in 1..20) {
    $d = ($disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($d) { break }
    Start-Sleep -Seconds 2
}
if (-not $d) { Log 'FATAL: no drive letter'; Dismount-VHD -Path $vhdx; exit 1 }
Log "guest drive=${d}:"
Log "cdrom.sys in guest drivers: $(if (Test-Path "${d}:\Windows\System32\drivers\cdrom.sys") {'OK'} else {'MISSING'})"
Copy-Item "${d}:\Windows\INF\setupapi.dev.log" "$root\work\guest_setupapi3.dev.log" -Force -ErrorAction SilentlyContinue
Copy-Item "${d}:\Windows\System32\winevt\Logs\System.evtx" "$root\work\guest_System3.evtx" -Force -ErrorAction SilentlyContinue
reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' >$null 2>&1
Log "Enum\VMBUS: $(if ($LASTEXITCODE -eq 0) {'PRESENT'} else {'absent'})"
# reg query echoes the queried key itself as first line -> children = matched lines - 1
$kids = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' })
Log "VMBUS children count=$([Math]::Max(0, $kids.Count - 1))"
Log '--- Enum\VMBUS /s ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' /s 2>&1 | Out-File $log -Append -Encoding utf8
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\cdrom' /v Start 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path $vhdx
Log "=== Phase4b done $(Get-Date -Format s) ==="
