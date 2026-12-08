# Phase 25: vmbus boot-load fix round 2.
# phase24: absolute-ImagePath reg add failed (PS argument-mode concatenation split args).
# New suspect: Select\Current may point to another ControlSet (all edits so far in 001);
# vmgencounter service query came back empty although its driver loaded.
# Actions: dump Select + control sets + vm* service names; write absolute ImagePath for
# boot-start vmbus/storvsc in EVERY control set; also place x64 vmbus/storvsc in SysWow64\drivers
# (belt-and-braces for the observed SysWow64 load path); boot 120s; verify children + ntbtlog.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase25_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase25 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
reg unload HKLM\IS_GUEST_SYS 2>$null | Out-Null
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
Log '--- Select ---'
reg query 'HKLM\IS_GUEST_SYS\Select' 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- control sets ---'
reg query 'HKLM\IS_GUEST_SYS' 2>&1 | Where-Object { $_ -match 'ControlSet' } | Out-File $log -Append -Encoding utf8
Log '--- vm* services ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services' 2>&1 | Where-Object { $_ -match '\\vm' } | Out-File $log -Append -Encoding utf8

$sets = @(reg query 'HKLM\IS_GUEST_SYS' 2>$null | Where-Object { $_ -match '^HKEY_LOCAL_MACHINE\\IS_GUEST_SYS\\ControlSet\d+$' } | ForEach-Object { ($_ -split '\\')[-1] })
Log "control sets found: $($sets -join ',')"
foreach ($cs in $sets) {
    foreach ($s in @('vmbus', 'storvsc')) {
        $val = '\SystemRoot\System32\drivers\' + $s + '.sys'
        $out = reg add "HKLM\IS_GUEST_SYS\$cs\Services\$s" /v ImagePath /t REG_EXPAND_SZ /d $val /f 2>&1
        Log "abs ImagePath $cs\$s exit=$LASTEXITCODE $($out -join ' | ')"
    }
}
reg unload HKLM\IS_GUEST_SYS | Out-Null

# belt-and-braces: satisfy the observed SysWow64 load path with the x64 files
New-Item -Path "${g}:\Windows\SysWow64\drivers" -ItemType Directory -Force | Out-Null
foreach ($f in @('vmbus.sys', 'storvsc.sys')) {
    Copy-Item "${g}:\Windows\System32\drivers\$f" "${g}:\Windows\SysWow64\drivers\$f" -Force
    Log "SysWow64 copy $f exists=$(Test-Path "${g}:\Windows\SysWow64\drivers\$f")"
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 120s...'
Start-Sleep -Seconds 100
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_k.png" -Force -ErrorAction SilentlyContinue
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
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog3.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase25 done ==='
