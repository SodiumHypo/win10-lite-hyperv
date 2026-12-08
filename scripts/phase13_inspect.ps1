# Reliable offline guest inspection: wait for drive letter, validate, then check PnP state + pull logs.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase13_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase13 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vm = Get-VM -Name 'Win10LiteTest'
if ($vm.State -ne 'Off') { Stop-VM -Name 'Win10LiteTest' -Force; Start-Sleep -Seconds 8 }
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$disk = $vhd | Get-Disk
$d = $null
foreach ($i in 1..20) {
    $d = ($disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($d) { break }
    Start-Sleep -Seconds 2
}
if (-not $d) { Log 'FATAL: no drive letter after 40s'; Dismount-VHD -Path $vhdx; exit 1 }
Log "guest drive=${d}:"
Log "cdrom.sys: $(if (Test-Path "${d}:\Windows\System32\drivers\cdrom.sys") {'OK'} else {'MISSING'})"
Log "vmbus.sys: $(if (Test-Path "${d}:\Windows\System32\drivers\vmbus.sys") {'OK'} else {'MISSING'})"
Log "setupapi.dev.log on disk: $(Test-Path "${d}:\Windows\INF\setupapi.dev.log")"
Copy-Item "${d}:\Windows\INF\setupapi.dev.log" "$root\work\guest_setupapi4.dev.log" -Force -ErrorAction SilentlyContinue
Copy-Item "${d}:\Windows\System32\winevt\Logs\System.evtx" "$root\work\guest_System4.evtx" -Force -ErrorAction SilentlyContinue
Log "logs copied: setupapi=$(Test-Path "$root\work\guest_setupapi4.dev.log") system=$(Test-Path "$root\work\guest_System4.evtx")"
reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
Log "reg load exit=$LASTEXITCODE"
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' >$null 2>&1
Log "Enum\VMBUS: $(if ($LASTEXITCODE -eq 0) {'PRESENT'} else {'absent'})"
Log '--- Enum\VMBUS /s ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\VMBUS' /s 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- Services\cdrom ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\cdrom' /v Start 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- Services\vmbus\Parameters ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\vmbus\Parameters' /s 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path $vhdx
Log "=== Phase13 done $(Get-Date -Format s) ==="
