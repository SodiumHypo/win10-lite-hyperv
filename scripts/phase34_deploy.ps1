# Phase 3+4 (Stage A): commit Lite WIM, deploy to new VHDX (MBR/BIOS), create Gen1 test VM.
# Refuses to overwrite an existing VHDX/VM. Log: work\phase34_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$wim  = "$root\work\install.wim"
$vhdx = "$root\work\Win10LiteTest.vhdx"
$vmName = 'Win10LiteTest'
$donorIso = "$root\images\cn_windows_10_business_editions_version_1909_x64_dvd_0ca83907.iso"
$log  = "$root\work\phase34_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase34 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

# --- safety: no overwrite ---
if (Test-Path $vhdx) { Log "FATAL: $vhdx exists, abort (no overwrite)"; exit 1 }
if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) { Log "FATAL: VM $vmName exists, abort"; exit 1 }

# --- 1. commit Lite mount ---
Log '--- Unmount-Image /Commit ---'
dism /English /Unmount-Image /MountDir:"$ml" /Commit | Out-File $log -Append -Encoding utf8
Log "commit exit=$LASTEXITCODE"
if ($LASTEXITCODE -ne 0) { Log 'FATAL: commit failed, abort'; exit 1 }

# --- 2. VHDX + MBR + NTFS ---
New-VHD -Path $vhdx -SizeBytes 40GB -Dynamic | Out-Null
$vhd  = Mount-VHD -Path $vhdx -Passthru
$disk = $vhd | Get-Disk
Initialize-Disk -Number $disk.Number -PartitionStyle MBR
$part = New-Partition -DiskNumber $disk.Number -UseMaximumSize -IsActive -AssignDriveLetter
$drive = $part.DriveLetter
Format-Volume -DriveLetter $drive -FileSystem NTFS -NewFileSystemLabel 'System' -Confirm:$false | Out-Null
Log "VHDX mounted, drive=${drive}:"

# --- 3. apply image + boot files ---
Log '--- Apply-Image ---'
dism /English /Apply-Image /ImageFile:"$wim" /Index:1 /ApplyDir:"${drive}:\" | Out-File $log -Append -Encoding utf8
Log "apply exit=$LASTEXITCODE"
if ($LASTEXITCODE -ne 0) { Dismount-VHD -Path $vhdx; Log 'FATAL: apply failed'; exit 1 }
Log '--- bcdboot BIOS ---'
bcdboot "${drive}:\Windows" /s "${drive}:" /f BIOS | Out-File $log -Append -Encoding utf8
Log "bcdboot exit=$LASTEXITCODE"
Dismount-VHD -Path $vhdx
Log 'VHDX dismounted'

# --- 4. switch: reuse existing, else create Internal (no physical network change) ---
$sw = Get-VMSwitch | Select-Object -First 1
if (-not $sw) {
    New-VMSwitch -Name 'IsoMakerTest' -SwitchType Internal | Out-Null
    $sw = Get-VMSwitch -Name 'IsoMakerTest'
    Log 'created Internal switch IsoMakerTest'
}
Log "using switch: $($sw.Name)"

# --- 5. new Gen1 VM + DVD (donor ISO as test disc) ---
New-VM -Name $vmName -Generation 1 -MemoryStartupBytes 2GB -VHDPath $vhdx -SwitchName $sw.Name | Out-Null
Set-VMDvdDrive -VMName $vmName -Path $donorIso
Set-VM -Name $vmName -AutomaticStopAction ShutDown -AutomaticStartAction Nothing
Log 'VM created (Gen1, 2GB static, DVD=donor ISO)'

# --- 6. start + brief state check ---
Start-VM -Name $vmName
Start-Sleep -Seconds 25
$vm = Get-VM -Name $vmName
Log "VM state: $($vm.State), uptime: $($vm.Uptime)"
Log '--- integration services (Stage A: IS not yet restored, expect no heartbeat) ---'
Get-VMIntegrationService -VMName $vmName | Out-String | Out-File $log -Append -Encoding utf8
Log "=== Phase34 done $(Get-Date -Format s) ==="
