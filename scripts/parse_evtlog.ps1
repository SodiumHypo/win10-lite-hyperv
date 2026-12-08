# Parse guest System.evtx offline: boot-window errors/warnings + SCM/vmbus/Hyper-V events.
$ev = Get-WinEvent -Path 'D:\Programs\IsoMaker\work\guest_System.evtx' -Oldest -ErrorAction SilentlyContinue
$out = 'D:\Programs\IsoMaker\work\guest_system_events.txt'
$ev | Where-Object {
    $_.TimeCreated -ge [datetime]'2026-12-07 14:12:00' -and $_.TimeCreated -le [datetime]'2026-12-07 14:18:00' -and
    ($_.Level -le 3 -or $_.ProviderName -match 'Service Control Manager|vmbus|Hyper|CodeIntegrity|Kernel-PnP|disk')
} | ForEach-Object {
    $msg = ($_.Message -replace "`r`n", ' ')
    if ($msg.Length -gt 220) { $msg = $msg.Substring(0, 220) }
    "$($_.TimeCreated.ToString('HH:mm:ss')) L$($_.Level) $($_.ProviderName) #$($_.Id): $msg"
} | Out-File $out -Encoding utf8
"total events in file: $($ev.Count)" | Out-File $out -Append -Encoding utf8
