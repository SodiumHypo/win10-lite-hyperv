# Control experiment: full donor 1909 image on this host Gen1 -> does Enum\VMBUS populate?
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$wim  = "$root\work\donor_install.wim"
$vhdx = "$root\work\DonorCtrl.vhdx"
$vmName = 'DonorCtrl'
$log  = "$root\work\phase6_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase6 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
if (Test-Path $vhdx) { Log 'FATAL vhdx exists'; exit 1 }
if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) { Log 'FATAL vm exists'; exit 1 }

New-VHD -Path $vhdx -SizeBytes 40GB -Dynamic | Out-Null
$vhd = Mount-VHD -Path $vhdx -Passthru
$disk = $vhd | Get-Disk
Initialize-Disk -Number $disk.Number -PartitionStyle MBR
$part = New-Partition -DiskNumber $disk.Number -UseMaximumSize -IsActive -AssignDriveLetter
$d = $part.DriveLetter
Format-Volume -DriveLetter $d -FileSystem NTFS -NewFileSystemLabel 'System' -Confirm:$false | Out-Null
dism /English /Apply-Image /ImageFile:"$wim" /Index:2 /ApplyDir:"${d}:\" | Out-File $log -Append -Encoding utf8
Log "apply exit=$LASTEXITCODE"
bcdboot "${d}:\Windows" /s "${d}:" /f BIOS | Out-File $log -Append -Encoding utf8
Log "bcdboot exit=$LASTEXITCODE"
Dismount-VHD -Path $vhdx

$sw = (Get-VMSwitch | Select-Object -First 1).Name
New-VM -Name $vmName -Generation 1 -MemoryStartupBytes 2GB -VHDPath $vhdx -SwitchName $sw | Out-Null
Start-VM -Name $vmName
Log 'donor booting 150s...'
Start-Sleep -Seconds 150
Stop-VM -Name $vmName -Force
foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }

$vhd = $null
foreach ($i in 1..10) {
    try { $vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru -ErrorAction Stop; break } catch { Start-Sleep -Seconds 3 }
}
if (-not $vhd) { Log 'FATAL mount'; exit 1 }
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
reg load HKLM\IS_CTRL_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
reg query 'HKLM\IS_CTRL_SYS\ControlSet001\Enum\VMBUS' >$null 2>&1
Log "DONOR Enum\VMBUS: $(if ($LASTEXITCODE -eq 0) {'PRESENT'} else {'absent'})"
Log '--- donor Enum\VMBUS subkeys ---'
reg query 'HKLM\IS_CTRL_SYS\ControlSet001\Enum\VMBUS' 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_CTRL_SYS | Out-Null
Dismount-VHD -Path $vhdx
Log "=== Phase6 done $(Get-Date -Format s) ==="
