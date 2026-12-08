# Phase 32: donor-equivalent combo on guest: relative ImagePath + Start=0 + donor winload (already swapped).
# Matrix: rel+19044winload=fail(p20); abs+18362winload=fail(p27/28); rel+18363winload(ctrl)=OK.
# Untested: rel+18362winload(guest current). Absolute \SystemRoot\System32 is WOW64-redirected
# for 32-bit callers; relative may resolve natively in old winload.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase32_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase32 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vmName = 'Win10LiteTest'
if ((Get-VM -Name $vmName).State -ne 'Off') {
    Stop-VM -Name $vmName -Force
    foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
}
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no letter'; exit 1 }
reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
foreach ($s in @('vmbus', 'storvsc')) {
    $val = 'System32\drivers\' + $s + '.sys'
    $out = reg add "HKLM\IS_GUEST_SYS\ControlSet001\Services\$s" /v ImagePath /t REG_EXPAND_SZ /d $val /f 2>&1
    Log "rel ImagePath $s exit=$LASTEXITCODE $($out -join ' | ')"
    $out = reg add "HKLM\IS_GUEST_SYS\ControlSet001\Services\$s" /v Start /t REG_DWORD /d 0 /f 2>&1
    Log "Start=0 $s exit=$LASTEXITCODE"
}
reg unload HKLM\IS_GUEST_SYS | Out-Null
# remove belt-and-braces SysWow64 copies (ctrl has none; keep combo pure)
foreach ($f in @('vmbus.sys', 'storvsc.sys')) {
    $p = "${g}:\Windows\SysWow64\drivers\$f"
    if (Test-Path $p) { Remove-Item $p -Force; Log "removed SysWow64 $f" }
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 120s...'
Start-Sleep -Seconds 100
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_o.png" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 20
Stop-VM -Name $vmName -Force
foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if ($g) {
    reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
    $kids = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' })
    Log "VMBUS children count=$([Math]::Max(0, $kids.Count - 1))"
    reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>&1 | Out-File $log -Append -Encoding utf8
    reg unload HKLM\IS_GUEST_SYS | Out-Null
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog7.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase32 done ==='
