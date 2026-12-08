# Post-fix boot inspection: cats deployed? VMBus instance ProblemCode? new setupapi/System events?
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase5i_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5i start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
Log '--- guest CatRoot our cats ---'
$cr = "${d}:\Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}"
foreach ($c in 'Microsoft-Windows-Client-Features-Package04~31bf3856ad364e35~amd64~~10.0.18362.387.cat', 'Microsoft-Windows-Client-Desktop-Required-Package0110~31bf3856ad364e35~amd64~~10.0.18362.418.cat') {
    Log "$c : $(if (Test-Path "$cr\$c") {'OK'} else {'MISSING'})"
}
Copy-Item "${d}:\Windows\INF\setupapi.dev.log" "$root\work\guest_setupapi2.dev.log" -Force
Copy-Item "${d}:\Windows\System32\winevt\Logs\System.evtx" "$root\work\guest_System2.evtx" -Force
Log 'logs copied'
reg load HKLM\IS_GUEST_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
Log '--- Enum\ACPI\VMBus /s ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Enum\ACPI\VMBus' /s 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- Services\vmbus /s ---'
reg query 'HKLM\IS_GUEST_SYS\ControlSet001\Services\vmbus' /s 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_GUEST_SYS | Out-Null
Dismount-VHD -Path $vhdx
Log '--- new System.evtx events ---'
Get-WinEvent -Path "$root\work\guest_System2.evtx" -Oldest -ErrorAction SilentlyContinue | ForEach-Object {
    $msg = ($_.Message -replace "`r`n", ' ')
    if ($msg.Length -gt 160) { $msg = $msg.Substring(0, 160) }
    Log "$($_.TimeCreated.ToString('HH:mm:ss')) L$($_.Level) $($_.ProviderName) #$($_.Id): $msg"
}
Log "=== Phase5i done $(Get-Date -Format s) ==="
