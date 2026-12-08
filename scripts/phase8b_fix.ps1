# Phase 8b: copy inbox-style DriverDatabase package keys from DonorCtrl GUEST hive
# (install.wim DriverDatabase is generalized/empty; runtime guest hive is the valid source).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$log  = "$root\work\phase8b_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase8b start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
if (-not (Test-Path "$ml\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\install.wim" /Index:1 /MountDir:"$ml" | Out-File $log -Append -Encoding utf8
    Log "mount lite exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { exit 1 }
}
$vhd = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
reg load HKLM\IS_LITE_SYS "$ml\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_CTRL_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
Log "loads: lite=$LASTEXITCODE"

$repos = @(
    'wvmbus.inf_amd64_6d3d752d31d60f91',
    'wvmbushid.inf_amd64_6031f8c6d4e417e9',
    'whyperkbd.inf_amd64_3f391f83cf30b5a1',
    'wstorvsc.inf_amd64_1a21e15bf6d68325',
    'wvmgid.inf_amd64_2df5faf91ba9a2f6',
    'wgencounter.inf_amd64_57bd921e8830f5c2'
)
foreach ($r in $repos) {
    $dp = "DriverDatabase\DriverPackages\$r"
    reg query "HKLM\IS_CTRL_SYS\$dp" >$null 2>&1
    if ($LASTEXITCODE -ne 0) { Log "SOURCE MISSING $r"; continue }
    reg delete "HKLM\IS_LITE_SYS\$dp" /f 2>$null | Out-Null
    reg copy "HKLM\IS_CTRL_SYS\$dp" "HKLM\IS_LITE_SYS\$dp" /s /f | Out-Null
    Log "pkg $r copy exit=$LASTEXITCODE"
    $v = @(reg query "HKLM\IS_LITE_SYS\$dp" /ve 2>$null)
    Log "   default: $(($v | Where-Object { $_ -match 'REG_SZ' }) -join ' ')"
}
reg unload HKLM\IS_LITE_SYS | Out-Null
reg unload HKLM\IS_CTRL_SYS | Out-Null
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
dism /English /Unmount-Image /MountDir:"$ml" /Commit | Out-File $log -Append -Encoding utf8
Log "commit exit=$LASTEXITCODE"
Log "=== Phase8b done $(Get-Date -Format s) ==="
