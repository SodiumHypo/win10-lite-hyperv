# Control experiment: same Lite disk, Gen1 VM at configuration version 9.0.
# If VMBUS children appear -> root cause is VM config version 12.0 Gen1 exposure.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$src  = "$root\work\Win10LiteTest.vhdx"
$dst  = "$root\work\Win10LiteVer9.vhdx"
$vmName = 'Win10LiteVer9'
$log  = "$root\work\phase5g_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5g start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
if (Test-Path $dst) { Log 'FATAL: dst vhdx exists'; exit 1 }
if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) { Log 'FATAL: vm exists'; exit 1 }
Copy-Item $src $dst
Log 'vhdx copied'
$sw = (Get-VMSwitch | Select-Object -First 1).Name
New-VM -Name $vmName -Generation 1 -Version 9.0 -MemoryStartupBytes 2GB -VHDPath $dst -SwitchName $sw | Out-Null
Log "VM created version=$((Get-VM -Name $vmName).Version)"
Start-VM -Name $vmName
Start-Sleep -Seconds 100
Stop-VM -Name $vmName -Force
foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
Log 'VM stopped'

$vhd = $null
foreach ($i in 1..10) {
    try { $vhd = Mount-VHD -Path $dst -ReadOnly -Passthru -ErrorAction Stop; break }
    catch { Start-Sleep -Seconds 3 }
}
if (-not $vhd) { Log 'FATAL: mount failed'; exit 1 }
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
reg load HKLM\IS_V9_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
reg query 'HKLM\IS_V9_SYS\ControlSet001\Enum\VMBUS' >$null 2>&1
Log "Enum\VMBUS: $(if ($LASTEXITCODE -eq 0) {'PRESENT'} else {'absent'})"
Log '--- Enum\VMBUS /s ---'
reg query 'HKLM\IS_V9_SYS\ControlSet001\Enum\VMBUS' /s 2>&1 | Out-File $log -Append -Encoding utf8
reg query 'HKLM\IS_V9_SYS\ControlSet001\Services\cdrom' /v Start >$null 2>&1
Log "Services\cdrom: $(if ($LASTEXITCODE -eq 0) {'PRESENT'} else {'absent'})"
reg unload HKLM\IS_V9_SYS | Out-Null
Dismount-VHD -Path $dst
Log "=== Phase5g done $(Get-Date -Format s) ==="
