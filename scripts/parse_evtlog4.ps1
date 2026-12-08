# Parse guest_System4.evtx (phase12 boot): errors/warnings + SCM/service events in boot window.
$ev = Get-WinEvent -Path 'D:\Programs\IsoMaker\work\guest_System4.evtx' -Oldest -ErrorAction SilentlyContinue
$out = 'D:\Programs\IsoMaker\work\guest_system4_events.txt'
"total: $($ev.Count)" | Out-File $out -Encoding utf8
$ev | ForEach-Object {
    $msg = ($_.Message -replace "`r`n", ' ')
    if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
    "$($_.TimeCreated.ToString('HH:mm:ss')) L$($_.Level) $($_.ProviderName) #$($_.Id): $msg"
} | Out-File $out -Append -Encoding utf8
