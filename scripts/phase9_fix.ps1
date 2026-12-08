# Phase 9: install inbox package keys via reg export/import (reg copy proved unreliable here).
# Export from DonorCtrl guest hive, rewrite hive name to IS_LITE_SYS, import into Lite WIM hive.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$log  = "$root\work\phase9_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase9 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
if (-not (Test-Path "$ml\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\install.wim" /Index:1 /MountDir:"$ml" | Out-File $log -Append -Encoding utf8
    Log "mount lite exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { exit 1 }
}
$vhd = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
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
foreach ($r in $repos) {
    $dp = "DriverDatabase\DriverPackages\$r"
    $regfile = "$root\work\pkg_$r.reg"
    reg export "HKLM\IS_CTRL_SYS\$dp" "$regfile" /y | Out-Null
    Log "export $r exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { continue }
    # rewrite target hive name (reg files are UTF-16LE)
    $txt = Get-Content $regfile -Encoding Unicode -Raw
    $txt = $txt -replace 'IS_CTRL_SYS', 'IS_LITE_SYS'
    Set-Content $regfile -Value $txt -Encoding Unicode -NoNewline
    reg delete "HKLM\IS_LITE_SYS\$dp" /f 2>$null | Out-Null
    reg import "$regfile" | Out-Null
    Log "import $r exit=$LASTEXITCODE"
    $v = @(reg query "HKLM\IS_LITE_SYS\$dp" /ve 2>$null)
    $def = ($v | Where-Object { $_ -match 'REG_SZ' }) -join ' '
    Log "   default: $def"
}
reg unload HKLM\IS_LITE_SYS | Out-Null
reg unload HKLM\IS_CTRL_SYS | Out-Null
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
dism /English /Unmount-Image /MountDir:"$ml" /Commit | Out-File $log -Append -Encoding utf8
Log "commit exit=$LASTEXITCODE"
Log "=== Phase9 done $(Get-Date -Format s) ==="
