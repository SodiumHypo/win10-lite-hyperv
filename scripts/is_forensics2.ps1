# Corrected offline forensics: VMICTimeProvider under SYSTEM\W32Time\TimeProviders; icsvc MUI check.
$root = 'D:\Programs\DSHUReverse\IsoMaker'
$log = "$root\work\is_forensics2.txt"
"=== $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vhdPath = (Get-VMHardDiskDrive -VMName 'Win10LiteIS' | Select-Object -First 1).Path
$vhd = Mount-VHD -Path $vhdPath -ReadOnly -Passthru
$disk = $vhd | Get-Disk
$d = $null
foreach ($i in 1..20) {
    foreach ($p in ($disk | Get-Partition | Where-Object { $_.DriveLetter })) {
        if (Test-Path "$($p.DriveLetter):\Windows\System32\config") { $d = $p.DriveLetter; break }
    }
    if ($d) { break }; Start-Sleep -Seconds 2
}
if (-not $d) { 'FATAL no letter' | Out-File $log -Append -Encoding utf8; exit 1 }
reg load HKLM\IS_T_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
reg query 'HKLM\IS_T_SYS\ControlSet001\Services\W32Time\TimeProviders\VMICTimeProvider' 2>&1 | Out-File $log -Append -Encoding utf8
"VMICTimeProvider(SYSTEM) exit=$LASTEXITCODE" | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_T_SYS | Out-Null
Get-ChildItem "${d}:\Windows\System32\zh-CN\icsvc*" -ErrorAction SilentlyContinue | ForEach-Object { "mui: $($_.Name)" } | Out-File $log -Append -Encoding utf8
Get-ChildItem "${d}:\Windows\System32\icsvc*" -ErrorAction SilentlyContinue | ForEach-Object { "sys32: $($_.Name)" } | Out-File $log -Append -Encoding utf8
"payload copy exists=$(Test-Path "${d}:\is_payload.txt")" | Out-File $log -Append -Encoding utf8
Dismount-VHD -Path $vhdPath
