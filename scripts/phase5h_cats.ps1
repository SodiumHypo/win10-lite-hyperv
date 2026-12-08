# Check guest DriverStore repos for our INFs: .cat presence; and CatRoot oem catalogs.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$log  = "$root\work\phase5h_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase5h start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
$fr = "${d}:\Windows\System32\DriverStore\FileRepository"
Log '--- guest repos for our INFs ---'
Get-ChildItem $fr -Directory | Where-Object { $_.Name -match '^(wvmbus|wvmbushid|whyperkbd|wstorvsc|wvmgid|wgencounter|cdrom)\.' } | ForEach-Object {
    Log "$($_.Name): $((Get-ChildItem $_.FullName -File | Select-Object -ExpandProperty Name) -join ', ')"
}
Log '--- guest CatRoot oem catalogs ---'
Get-ChildItem "${d}:\Windows\System32\CatRoot" -Recurse -File -Filter 'oem*.cat' -ErrorAction SilentlyContinue |
    ForEach-Object { Log $_.Name }
Log '--- guest INF oem*.inf ---'
Get-ChildItem "${d}:\Windows\INF" -File -Filter 'oem*.inf' | ForEach-Object { Log $_.Name }
Dismount-VHD -Path $vhdx
Log "=== Phase5h done $(Get-Date -Format s) ==="
