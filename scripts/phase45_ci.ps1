# Phase 45: locate the hash-blacklist hook.
# Boot 1: bcdedit nointegritychecks on (skips CI check path) + sc start vmbus at logon.
#         If RUNNING -> hook lives in CI check path.
# Boot 2: nointegritychecks off + swap guest CI.dll to pristine donor 18363 (hash-verified)
#         + sc start vmbus -> if RUNNING with checks on -> clean fix = donor CI.dll.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase45_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase45 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vmName = 'Win10LiteTest'
function Wait-Off {
    foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
}
function Boot-Diag([string]$tag, [int]$secs) {
    Start-VM -Name $vmName
    Log "$tag booting ${secs}s..."
    Start-Sleep -Seconds $secs
    Stop-VM -Name $vmName -Force
    Wait-Off
    $vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru
    $dg = $vg | Get-Disk
    $g = $null
    foreach ($i in 1..20) {
        $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
        if ($g) { break }; Start-Sleep -Seconds 2
    }
    if ($g) {
        Copy-Item "${g}:\vmbusdiag6.txt" "$root\work\guest_vmbusdiag6_$tag.txt" -Force -ErrorAction SilentlyContinue
        reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
        $kids = @(reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\' })
        Log "$tag VMBUS children count=$([Math]::Max(0, $kids.Count - 1))"
        reg unload HKLM\IS_GUEST_SYS | Out-Null
        Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog_$tag.txt" -Force -ErrorAction SilentlyContinue
    }
    Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
}
if ((Get-VM -Name $vmName).State -ne 'Off') { Stop-VM -Name $vmName -Force; Wait-Off }
$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no letter'; exit 1 }
$cmdContent = @'
@echo off
sc start vmbus > C:\vmbusdiag6.txt 2>&1
sc query vmbus >> C:\vmbusdiag6.txt 2>&1
sc start storvsc >> C:\vmbusdiag6.txt 2>&1
sc query storvsc >> C:\vmbusdiag6.txt 2>&1
'@
Set-Content -Path "${g}:\vmbusdiag.cmd" -Value $cmdContent -Encoding ASCII
$out = bcdedit /store "${g}:\Boot\BCD" /set '{default}' nointegritychecks on 2>&1
Log "nointegritychecks on exit=$LASTEXITCODE"
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Boot-Diag 'nointeg' 150

# boot 2: checks back on + donor CI.dll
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
Log "guest CI.dll ver=$((Get-Item "${g}:\Windows\System32\CI.dll").VersionInfo.FileVersion) sha=$((Get-FileHash "${g}:\Windows\System32\CI.dll").Hash.Substring(0,16))"
Log "ctrl  CI.dll ver=$((Get-Item "${c}:\Windows\System32\CI.dll").VersionInfo.FileVersion) sha=$((Get-FileHash "${c}:\Windows\System32\CI.dll").Hash.Substring(0,16))"
$gp = "${g}:\Windows\System32\CI.dll"; $cp = "${c}:\Windows\System32\CI.dll"
& takeown /f $gp /a 2>&1 | Out-Null
& icacls $gp /grant '*S-1-5-32-544:F' 2>&1 | Out-Null
(Get-Item $gp -Force).Attributes = 'Normal'
Copy-Item $cp $gp -Force
Log "CI swap hashmatch=$((Get-FileHash $cp).Hash -eq (Get-FileHash $gp).Hash)"
$out = bcdedit /store "${g}:\Boot\BCD" /set '{default}' nointegritychecks off 2>&1
Log "nointegritychecks off exit=$LASTEXITCODE"
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Boot-Diag 'donorci' 150
Log '=== Phase45 done ==='
