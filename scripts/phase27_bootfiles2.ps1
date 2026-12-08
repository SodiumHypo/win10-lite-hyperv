# Phase 27: boot-file swap round 2 with ACL takeover + hash verification.
# phase26 copy of winload.exe silently failed (WRP/TrustedInstaller ACL; dest version unchanged).
# takeown + icacls (native) then copy donor bootmgr/winload.exe, verify SHA256 equality, boot, verify.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase27_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase27 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vmName = 'Win10LiteTest'
if ((Get-VM -Name $vmName).State -ne 'Off') {
    Stop-VM -Name $vmName -Force
    foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
}
$vc = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$dc = $vc | Get-Disk
$c = $null
foreach ($i in 1..20) {
    $c = ($dc | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($c) { break }; Start-Sleep -Seconds 2
}
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $c -or -not $g) { Log "FATAL letters c=$c g=$g"; exit 1 }

foreach ($pair in @(
    @("${c}:\bootmgr", "${g}:\bootmgr"),
    @("${c}:\Windows\System32\winload.exe", "${g}:\Windows\System32\winload.exe"))) {
    $src = $pair[0]; $dst = $pair[1]
    $out = & takeown /f $dst /a 2>&1
    Log "takeown exit=$LASTEXITCODE $($out -join ' | ')"
    $out = & icacls $dst /grant '*S-1-5-32-544:F' 2>&1
    Log "icacls exit=$LASTEXITCODE $($out -join ' | ')"
    if (Test-Path $dst) { (Get-Item $dst -Force).Attributes = 'Normal' }
    Copy-Item $src $dst -Force
    $h1 = (Get-FileHash $src).Hash; $h2 = (Get-FileHash $dst).Hash
    Log "copy $dst hashmatch=$($h1 -eq $h2) ver=$((Get-Item $dst -Force).VersionInfo.FileVersion)"
    if ($h1 -ne $h2) { Log 'FATAL copy mismatch'; Dismount-VHD -Path $vg.Path; Dismount-VHD -Path $vc.Path; exit 1 }
}
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 120s...'
Start-Sleep -Seconds 100
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_m.png" -Force -ErrorAction SilentlyContinue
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
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog5.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase27 done ==='
