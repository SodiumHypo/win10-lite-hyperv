# Check guest crash dumps + boot sessions; list all System.evtx events (32).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase5e_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5e start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
Log '--- crash dump artifacts ---'
foreach ($p in 'Windows\MEMORY.DMP', 'Windows\Minidump', 'Windows\LiveKernelReports') {
    if (Test-Path "${d}:\$p") {
        Log "$p EXISTS"
        Get-ChildItem "${d}:\$p" -Recurse -File -ErrorAction SilentlyContinue |
            ForEach-Object { Log "   $($_.FullName.Substring(3)) $($_.Length) $($_.LastWriteTime)" }
    } else { Log "$p absent" }
}
Log '--- setupapi boot sessions ---'
Select-String -Path "$root\work\guest_setupapi.dev.log" -Pattern 'Boot Session' -Encoding utf8 |
    ForEach-Object { Log $_.Line }
Dismount-VHD -Path $vhdx
Log '--- all System.evtx events ---'
Get-WinEvent -Path "$root\work\guest_System.evtx" -Oldest -ErrorAction SilentlyContinue | ForEach-Object {
    $msg = ($_.Message -replace "`r`n", ' ')
    if ($msg.Length -gt 150) { $msg = $msg.Substring(0, 150) }
    Log "$($_.TimeCreated.ToString('HH:mm:ss')) L$($_.Level) $($_.ProviderName) #$($_.Id): $msg"
}
Log "=== Phase5e done $(Get-Date -Format s) ==="
