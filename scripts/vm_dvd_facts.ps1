# Facts: DVD attachment + IDE layout of the test VM (setup-language screen => booting WinPE from CD).
$out = 'D:\Programs\IsoMaker\work\vm_dvd_facts.txt'
"=== $(Get-Date -Format s) ===" | Out-File $out -Encoding utf8
Get-VMDvdDrive -VMName 'Win10LiteTest' | ForEach-Object {
    "dvd: IDE#$($_.ControllerNumber) loc=$($_.ControllerLocation) path=$($_.Path)"
} | Out-File $out -Append -Encoding utf8
Get-VMHardDiskDrive -VMName 'Win10LiteTest' | ForEach-Object {
    "hdd: IDE#$($_.ControllerNumber) loc=$($_.ControllerLocation) path=$($_.Path)"
} | Out-File $out -Append -Encoding utf8
$b = Get-VMBios -VMName 'Win10LiteTest'
"startup: $($b.StartupOrder -join ',')" | Out-File $out -Append -Encoding utf8
