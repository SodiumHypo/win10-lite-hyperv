# ===== 配置 =====
$OldVhdx = "D:\Downloads\win10simplified\Win10Lite.vhdx"
$NewDir  = "D:\HyperVs"
$NewVhdx = "$NewDir\Win10Lite.vhdx"
$VmName  = "Win10Lite"
$VmPath  = "$NewDir\$VmName"

# ===== 1. 卸载 VHDX（如果还挂着 E 盘）=====
$vhd = Get-VHD -Path $OldVhdx -ErrorAction SilentlyContinue
if ($vhd -and $vhd.Attached) {
    Dismount-VHD -Path $OldVhdx
    Write-Host "VHDX 已卸载" -ForegroundColor Green
}

# ===== 2. 创建目录并移动 VHDX =====
New-Item -ItemType Directory -Path $NewDir -Force | Out-Null
Move-Item -LiteralPath $OldVhdx -Destination $NewVhdx -Force
Write-Host "VHDX 已移动到: $NewVhdx" -ForegroundColor Green

# ===== 3. 创建第一代虚拟机 =====
New-VM -Name $VmName `
       -Generation 1 `
       -MemoryStartupBytes 2GB `
       -VHDPath $NewVhdx `
       -Path $VmPath

# ===== 4. 开启动态内存 =====
Set-VMMemory -VMName $VmName -DynamicMemoryEnabled $true -MinimumBytes 1GB -MaximumBytes 4GB

# ===== 5. 启动虚拟机 =====
Start-VM -Name $VmName
Write-Host "虚拟机 $VmName 已启动" -ForegroundColor Green