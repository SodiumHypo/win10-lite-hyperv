# ===== 配置 =====
$WimPath  = "D:\Downloads\win10simplified\ISO_Work\install.wim"
$VhdxPath = "D:\Downloads\win10simplified\Win10Lite.vhdx"
$VhdxSizeGB = 40

# ===== 1. 创建动态扩展 VHDX =====
New-VHD -Path $VhdxPath -SizeBytes ($VhdxSizeGB * 1GB) -Dynamic | Out-Null

# ===== 2. 挂载并初始化（第一代虚拟机 -> MBR 分区） =====
$vhd  = Mount-VHD -Path $VhdxPath -Passthru
$disk = $vhd | Get-Disk
Initialize-Disk -Number $disk.Number -PartitionStyle MBR

# ===== 3. 建活动主分区并格式化 =====
$part  = New-Partition -DiskNumber $disk.Number -UseMaximumSize -IsActive -AssignDriveLetter
$drive = $part.DriveLetter
Format-Volume -DriveLetter $drive -FileSystem NTFS -NewFileSystemLabel "System" -Confirm:$false

# ===== 4. 应用 WIM 到分区 =====
& dism /Apply-Image /ImageFile:"$WimPath" /Index:1 /ApplyDir:"${drive}:\"

# ===== 5. 写入 BIOS 引导记录（第一代虚拟机用 /f BIOS） =====
& bcdboot "${drive}:\Windows" /s "${drive}:" /f BIOS

# ===== 6. 卸载 VHDX =====
Dismount-VHD -Path $VhdxPath

Write-Host "`nVHDX 准备完成: $VhdxPath" -ForegroundColor Green