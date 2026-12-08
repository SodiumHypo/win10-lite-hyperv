# Phase 24: vmbus boot-load path fix, tested directly on the test VHDX (WIM untouched).
# Hypothesis: Gen1 BIOS 32-bit boot loader resolves relative ImagePath "System32\..." to the
# 32-bit system dir (SysWow64). Full donor image may ship SysWow64\drivers\vmbus.sys.
# Branch: donor has it -> copy same files to guest SysWow64\drivers;
#         else -> rewrite boot-start injected services' ImagePath to absolute \SystemRoot\System32\...
# Also: driver node 0019 InfPath/strings -> inbox; copy ctrl WDF Device Parameters subtree.
# Then boot 120s, offline check Enum\VMBUS children + ntbtlog + screen.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase24_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase24 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
foreach ($h in 'IS_GUEST_SYS','IS_CTRL_SYS') { reg unload "HKLM\$h" 2>$null | Out-Null }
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

Log "donor SysWow64 drivers list: $((Get-ChildItem "${c}:\Windows\SysWow64\drivers" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name) -join ', ')"
$donorHas = Test-Path "${c}:\Windows\SysWow64\drivers\vmbus.sys"
Log "donor SysWow64 vmbus.sys present=$donorHas"

reg load HKLM\IS_GUEST_SYS "${g}:\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_CTRL_SYS "${c}:\Windows\System32\config\SYSTEM" | Out-Null

# boot-start injected services: name -> file
$bootSvc = @('vmbus', 'storvsc', 'vmgid', 'vmgencounter')
foreach ($s in $bootSvc) {
    $st = (reg query "HKLM\IS_GUEST_SYS\ControlSet001\Services\$s" /v Start 2>$null | Where-Object { $_ -match 'REG_DWORD' }) -join ' '
    $ip = (reg query "HKLM\IS_GUEST_SYS\ControlSet001\Services\$s" /v ImagePath 2>$null | Where-Object { $_ -match 'REG_' }) -join ' '
    Log "svc $s : $st | $ip"
}

if ($donorHas) {
    New-Item -Path "${g}:\Windows\SysWow64\drivers" -ItemType Directory -Force | Out-Null
    foreach ($f in @('vmbus.sys', 'storvsc.sys')) {
        if (Test-Path "${c}:\Windows\SysWow64\drivers\$f") {
            Copy-Item "${c}:\Windows\SysWow64\drivers\$f" "${g}:\Windows\SysWow64\drivers\$f" -Force
            Log "copied SysWow64 $f"
        }
    }
} else {
    foreach ($s in @('vmbus', 'storvsc')) {
        $out = reg add "HKLM\IS_GUEST_SYS\ControlSet001\Services\$s" /v ImagePath /t REG_EXPAND_SZ /d '\SystemRoot\System32\drivers\'$s'.sys' /f 2>&1
        Log "abs ImagePath $s exit=$LASTEXITCODE $($out -join ' | ')"
    }
}

# driver node 0019: inbox InfPath + strings (phase8 missed this node)
$out = reg add 'HKLM\IS_GUEST_SYS\ControlSet001\Control\Class\{4d36e97d-e325-11ce-bfc1-08002be10318}\0019' /v InfPath /t REG_SZ /d wvmbus.inf /f 2>&1
Log "node InfPath exit=$LASTEXITCODE"
$out = reg add 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\ACPI\VMBus\0' /v DeviceDesc /t REG_SZ /d '@wvmbus.inf,%vmbus.devicedesc%;Microsoft Hyper-V Virtual Machine Bus' /f 2>&1
Log "devnode DeviceDesc exit=$LASTEXITCODE"
$out = reg add 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\ACPI\VMBus\0' /v Mfg /t REG_SZ /d '@wvmbus.inf,%stdmfg%;Microsoft' /f 2>&1
Log "devnode Mfg exit=$LASTEXITCODE"
# WDF Device Parameters subtree from ctrl (KMDF install state)
$out = reg copy 'HKLM\IS_CTRL_SYS\ControlSet001\Enum\ACPI\VMBus\0\Device Parameters\WDF' 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\ACPI\VMBus\0\Device Parameters\WDF' /s /f 2>&1
Log "WDF params copy exit=$LASTEXITCODE $($out -join ' | ')"

reg unload HKLM\IS_GUEST_SYS | Out-Null
reg unload HKLM\IS_CTRL_SYS | Out-Null
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"

Start-VM -Name $vmName
Log 'booting 120s...'
Start-Sleep -Seconds 100
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_j.png" -Force -ErrorAction SilentlyContinue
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
    Copy-Item "${g}:\Windows\ntbtlog.txt" "$root\work\guest_ntbtlog2.txt" -Force -ErrorAction SilentlyContinue
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
Log '=== Phase24 done ==='
