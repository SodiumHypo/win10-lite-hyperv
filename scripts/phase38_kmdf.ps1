# Phase 38: KMDF runtime pair hypothesis. Failure set = KMDF clients (vmbus/storvsc/VMBusHID);
# success set = WDM (cdrom/volmgr/swenum/vmgencounter). Compare Wdf01000.sys/WDFLDR.SYS versions
# guest vs ctrl; if guest pair differs from ctrl's consistent pair, swap both (hash-verified),
# boot 150s, verify children + ntbtlog + screen.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase38_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase38 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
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
foreach ($f in @('Wdf01000.sys', 'WDFLDR.SYS')) {
    $gv = (Get-Item "${g}:\Windows\System32\drivers\$f" -ErrorAction SilentlyContinue).VersionInfo.FileVersion
    $cv = (Get-Item "${c}:\Windows\System32\drivers\$f" -ErrorAction SilentlyContinue).VersionInfo.FileVersion
    Log "$f guest=$gv ctrl=$cv"
}
$swap = $false
foreach ($f in @('Wdf01000.sys', 'WDFLDR.SYS')) {
    $gp = "${g}:\Windows\System32\drivers\$f"; $cp = "${c}:\Windows\System32\drivers\$f"
    if ((Get-FileHash $gp).Hash -ne (Get-FileHash $cp).Hash) { $swap = $true }
}
Log "swap needed=$swap"
if ($swap) {
    foreach ($f in @('Wdf01000.sys', 'WDFLDR.SYS')) {
        $gp = "${g}:\Windows\System32\drivers\$f"; $cp = "${c}:\Windows\System32\drivers\$f"
        & takeown /f $gp /a 2>&1 | Out-Null
        & icacls $gp /grant '*S-1-5-32-544:F' 2>&1 | Out-Null
        (Get-Item $gp -Force).Attributes = 'Normal'
        Copy-Item $cp $gp -Force
        $ok = (Get-FileHash $cp).Hash -eq (Get-FileHash $gp).Hash
        Log "swap $f hashmatch=$ok ver=$((Get-Item $gp).VersionInfo.FileVersion)"
        if (-not $ok) { Log 'FATAL swap mismatch'; Dismount-VHD -Path $vg.Path; Dismount-VHD -Path $vc.Path; exit 1 }
    }
}
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 150s...'
Start-Sleep -Seconds 130
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_r.png" -Force -ErrorAction SilentlyContinue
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
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog10.txt" -Force -ErrorAction SilentlyContinue
    Copy-Item "${g}:\vmbusdiag.txt" "$root\work\guest_vmbusdiag2.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase38 done ==='
