# Root-cause guest self-shutdown: host worker events 14:34-14:37 + guest setup scripts/RunOnce.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase5j_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5j start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
Log '--- host worker events 14:34-14:37 ---'
Get-WinEvent -LogName 'Microsoft-Windows-Hyper-V-Worker-Admin' -ErrorAction SilentlyContinue |
    Where-Object { $_.TimeCreated -ge [datetime]'2026-12-07 14:34:00' -and $_.TimeCreated -le [datetime]'2026-12-07 14:37:30' } |
    ForEach-Object {
        $msg = ($_.Message -replace "`r`n", ' ')
        if ($msg.Length -gt 120) { $msg = $msg.Substring(0, 120) }
        Log "$($_.TimeCreated.ToString('HH:mm:ss')) #$($_.Id): $msg"
    }

$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
Log '--- guest setup scripts / panther ---'
foreach ($p in 'Windows\Setup\Scripts', 'Windows\Panther', 'Windows\System32\Tasks') {
    if (Test-Path "${d}:\$p") {
        Get-ChildItem "${d}:\$p" -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 25 |
            ForEach-Object { Log "   $($_.FullName.Substring(3))" }
    } else { Log "   $p absent" }
}
reg load HKLM\IS_GUEST_SW "${d}:\Windows\System32\config\SOFTWARE" | Out-Null
foreach ($k in 'Microsoft\Windows\CurrentVersion\RunOnce', 'Microsoft\Windows\CurrentVersion\Run', 'Microsoft\Windows NT\CurrentVersion\Winlogon') {
    Log "--- SW $k ---"
    reg query "HKLM\IS_GUEST_SW\$k" 2>&1 | Out-File $log -Append -Encoding utf8
}
reg unload HKLM\IS_GUEST_SW | Out-Null
Dismount-VHD -Path $vhdx
Log "=== Phase5j done $(Get-Date -Format s) ==="
