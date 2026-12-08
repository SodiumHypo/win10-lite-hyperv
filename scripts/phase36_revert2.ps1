# Phase 36: revert boot files round 2. WIM has no \bootmgr (bcdboot writes it); take Lite bootmgr
# from the old Lite deployment Win10LiteVer9.vhdx. winload.exe already extracted from WIM (19041.2728).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase36_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase36 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vmName = 'Win10LiteTest'
if ((Get-VM -Name $vmName).State -ne 'Off') {
    Stop-VM -Name $vmName -Force
    foreach ($i in 1..30) { Start-Sleep -Seconds 2; if ((Get-VM -Name $vmName).State -eq 'Off') { break } }
}
$v9 = Mount-VHD -Path "$root\work\Win10LiteVer9.vhdx" -ReadOnly -Passthru
$d9 = $v9 | Get-Disk
$n = $null
foreach ($i in 1..20) {
    $n = ($d9 | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($n) { break }; Start-Sleep -Seconds 2
}
if (-not $n) { Log 'FATAL no ver9 letter'; exit 1 }
Copy-Item "${n}:\bootmgr" "$root\work\lite_bootfiles\bootmgr" -Force
Log "ver9 bootmgr size=$((Get-Item "$root\work\lite_bootfiles\bootmgr").Length) sha=$((Get-FileHash "$root\work\lite_bootfiles\bootmgr").Hash.Substring(0,16))"
Dismount-VHD -Path "$root\work\Win10LiteVer9.vhdx"

$vg = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -Passthru
$dg = $vg | Get-Disk
$g = $null
foreach ($i in 1..20) {
    $g = ($dg | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($g) { break }; Start-Sleep -Seconds 2
}
if (-not $g) { Log 'FATAL no letter'; exit 1 }
foreach ($pair in @(
    @("$root\work\lite_bootfiles\bootmgr", "${g}:\bootmgr"),
    @("$root\work\lite_bootfiles\winload.exe", "${g}:\Windows\System32\winload.exe"))) {
    $src = $pair[0]; $dst = $pair[1]
    & takeown /f $dst /a 2>&1 | Out-Null
    & icacls $dst /grant '*S-1-5-32-544:F' 2>&1 | Out-Null
    (Get-Item $dst -Force).Attributes = 'Normal'
    Copy-Item $src $dst -Force
    $ok = (Get-FileHash $src).Hash -eq (Get-FileHash $dst).Hash
    Log "restore $dst hashmatch=$ok ver=$((Get-Item $dst -Force).VersionInfo.FileVersion)"
    if (-not $ok) { Log 'FATAL restore mismatch'; Dismount-VHD -Path $vg.Path; exit 1 }
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 120s (verbose setupapi)...'
Start-Sleep -Seconds 100
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_q.png" -Force -ErrorAction SilentlyContinue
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
    reg unload HKLM\IS_GUEST_SYS | Out-Null
    Copy-Item "${g}:\Windows\INF\setupapi.dev.log" "$root\work\guest_setupapi9.dev.log" -Force -ErrorAction SilentlyContinue
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog8.txt" -Force -ErrorAction SilentlyContinue
    Log "setupapi9 size=$((Get-Item "$root\work\guest_setupapi9.dev.log" -ErrorAction SilentlyContinue).Length)"
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase36 done ==='
