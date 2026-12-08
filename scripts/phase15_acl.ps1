# Phase 15: owner-implied WRITE_DAC lets Administrators rewrite the protected DACL on
# DriverDatabase package keys; then replace them with donor-control inbox registration.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$log  = "$root\work\phase15_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase15 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
if (-not (Test-Path "$ml\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\install.wim" /Index:1 /MountDir:"$ml" | Out-File $log -Append -Encoding utf8
    Log "mount lite exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { exit 1 }
}
$vhd = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$disk = $vhd | Get-Disk
$d = $null
foreach ($i in 1..20) {
    $d = ($disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($d) { break }
    Start-Sleep -Seconds 2
}
if (-not $d) { Log 'FATAL no letter'; exit 1 }
reg load HKLM\IS_LITE_SYS "$ml\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_CTRL_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null

$repos = @(
    'wvmbus.inf_amd64_6d3d752d31d60f91',
    'wvmbushid.inf_amd64_6031f8c6d4e417e9',
    'whyperkbd.inf_amd64_3f391f83cf30b5a1',
    'wstorvsc.inf_amd64_1a21e15bf6d68325',
    'wvmgid.inf_amd64_2df5faf91ba9a2f6',
    'wgencounter.inf_amd64_57bd921e8830f5c2'
)
$admin = New-Object Security.Principal.NTAccount('BUILTIN\Administrators')
foreach ($r in $repos) {
    $path = "IS_LITE_SYS\DriverDatabase\DriverPackages\$r"
    # take DACL rewrite via owner rights, grant Administrators full control (inheritable)
    try {
        $rk = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($path, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [System.Security.AccessControl.RegistryRights]::ChangePermissions)
        $ac = $rk.GetAccessControl()
        $rule = New-Object Security.AccessControl.RegistryAccessRule($admin, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $ac.AddAccessRule($rule)
        $rk.SetAccessControl($ac)
        $rk.Close()
        Log "DACL rewritten: $r"
    } catch { Log "DACL FAIL $r : $_"; continue }
    reg delete "HKLM\IS_LITE_SYS\DriverDatabase\DriverPackages\$r" /f 2>&1 | Out-Null
    Log "delete $r exit=$LASTEXITCODE"
    reg copy "HKLM\IS_CTRL_SYS\DriverDatabase\DriverPackages\$r" "HKLM\IS_LITE_SYS\DriverDatabase\DriverPackages\$r" /s /f 2>&1 | Out-Null
    Log "copy $r exit=$LASTEXITCODE"
    $v = @(reg query "HKLM\IS_LITE_SYS\DriverDatabase\DriverPackages\$r" /ve 2>$null)
    Log "   default: $(($v | Where-Object { $_ -match 'REG_SZ' }) -join ' ')"
}
reg unload HKLM\IS_LITE_SYS | Out-Null
reg unload HKLM\IS_CTRL_SYS | Out-Null
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
dism /English /Unmount-Image /MountDir:"$ml" /Commit | Out-File $log -Append -Encoding utf8
Log "commit exit=$LASTEXITCODE"
Log "=== Phase15 done $(Get-Date -Format s) ==="
