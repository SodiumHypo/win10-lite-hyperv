# Phase 18: reset the test VM disk chain after automatic-checkpoint corruption.
# Facts: base VHDX NTFS corrupted (stale auto-checkpoint avhdx merged into re-formatted parent
# at Start-VM). WIM is intact. Fix: kill lingering phase17 runner, disable automatic checkpoints,
# remove snapshot, detach+delete corrupted test disks, recreate MBR/NTFS VHDX, reattach.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$vmName = 'Win10LiteTest'
$log  = "$root\work\phase18_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase18 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

# 1) kill lingering phase17 elevated runner (it is mid-boot-sleep on the corrupted VM)
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*phase17_verify*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Log "killed phase17 pid=$($_.ProcessId)" }
Start-Sleep -Seconds 3

# 2) VM off
if ((Get-VM -Name $vmName).State -ne 'Off') {
    Stop-VM -Name $vmName -Force
    foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
}
Log "vm state=$((Get-VM -Name $vmName).State)"

# 3) disable automatic checkpoints (root cause of the differencing-chain surprises)
Set-VM -Name $vmName -AutomaticCheckpointsEnabled $false
Log "autocheckpoints=$((Get-VM -Name $vmName).AutomaticCheckpointsEnabled)"

# 4) remove snapshot (block-level merge; parent FS state irrelevant)
Get-VMSnapshot -VMName $vmName | ForEach-Object {
    Log "removing snap $($_.Name)"
    Remove-VMSnapshot -VMName $vmName -Name $_.Name -ErrorAction SilentlyContinue
}
Log "snaps left=$((Get-VMSnapshot -VMName $vmName | Measure-Object).Count)"

# 5) detach + delete corrupted test disks (experimental artifacts; WIM untouched)
Get-VMHardDiskDrive -VMName $vmName | ForEach-Object {
    Log "detach $($_.Path)"
    Remove-VMHardDiskDrive -VMName $vmName -ControllerType $_.ControllerType -ControllerNumber $_.ControllerNumber -ControllerLocation $_.ControllerLocation
}
foreach ($f in @($vhdx, "$root\work\Win10LiteTest_4E8A8579-9AC6-4FC8-A7CE-8DA4816B8D55.avhdx")) {
    if (Test-Path $f) { Remove-Item $f -Force; Log "deleted $f exists=$(Test-Path $f)" }
}
# any other stray avhdx of this VM
Get-ChildItem "$root\work\Win10LiteTest_*.avhdx" -ErrorAction SilentlyContinue | ForEach-Object {
    Remove-Item $_.FullName -Force; Log "deleted stray $($_.Name)"
}

# 6) recreate VHDX: MBR + single NTFS partition (Gen1 BIOS boot)
New-VHD -Path $vhdx -Dynamic -SizeBytes 40GB | Out-Null
$vhd = Mount-VHD -Path $vhdx -Passthru
$disk = $vhd | Get-Disk
Initialize-Disk -Number $disk.Number -PartitionStyle MBR
$part = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter
Format-Volume -DriveLetter $part.DriveLetter -FileSystem NTFS -NewFileSystemLabel 'System' -Confirm:$false | Out-Null
Log "new vhdx partition letter=$($part.DriveLetter)"
Dismount-VHD -Path $vhdx
Add-VMHardDiskDrive -VMName $vmName -ControllerType IDE -ControllerNumber 0 -ControllerLocation 0 -Path $vhdx
Log "reattached: $((Get-VMHardDiskDrive -VMName $vmName).Path)"
Log "=== Phase18 done $(Get-Date -Format s) ==="
