# Host worker events 14:56-15:02 (did guest boot at all in last verify run?)
$out = 'D:\Programs\IsoMaker\work\host_worker_recent.txt'
Get-WinEvent -LogName 'Microsoft-Windows-Hyper-V-Worker-Admin' -ErrorAction SilentlyContinue |
    Where-Object { $_.TimeCreated -ge [datetime]'2026-12-07 14:56:00' -and $_.TimeCreated -le [datetime]'2026-12-07 15:02:00' } |
    ForEach-Object {
        $msg = ($_.Message -replace "`r`n", ' ')
        if ($msg.Length -gt 110) { $msg = $msg.Substring(0, 110) }
        "$($_.TimeCreated.ToString('HH:mm:ss')) #$($_.Id): $msg"
    } | Out-File $out -Encoding utf8
'done' | Out-File $out -Append -Encoding utf8
