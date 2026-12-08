# Host-side Hyper-V logs during guest boot window (14:12-14:18), all HV log names present.
$out = 'D:\Programs\IsoMaker\work\host_hv_events.txt'
$names = Get-WinEvent -ListLog '*Hyper*' -ErrorAction SilentlyContinue | Where-Object { $_.RecordCount -gt 0 } | Select-Object -ExpandProperty LogName
"logs with records: $($names -join ', ')" | Out-File $out -Encoding utf8
foreach ($n in $names) {
    $ev = Get-WinEvent -LogName $n -ErrorAction SilentlyContinue |
        Where-Object { $_.TimeCreated -ge [datetime]'2026-12-07 14:12:00' -and $_.TimeCreated -le [datetime]'2026-12-07 14:18:00' }
    foreach ($e in $ev) {
        $msg = ($e.Message -replace "`r`n", ' ')
        if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
        "$($e.TimeCreated.ToString('HH:mm:ss')) [$n] L$($e.Level) #$($e.Id): $msg" | Out-File $out -Append -Encoding utf8
    }
}
'done' | Out-File $out -Append -Encoding utf8
