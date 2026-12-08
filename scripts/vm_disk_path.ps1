# Fact: which VHDX does the test VM actually boot from?
$out = 'D:\Programs\IsoMaker\work\vm_disk_path.txt'
"=== $(Get-Date -Format s) ===" | Out-File $out -Encoding utf8
Get-VM -Name 'Win10LiteTest' | Get-VMHardDiskDrive |
    ForEach-Object { "controller=$($_.ControllerType)#$($_.ControllerNumber) loc=$($_.ControllerLocation) path=$($_.Path)" } |
    Out-File $out -Append -Encoding utf8
$bios = Get-VMBios -VMName 'Win10LiteTest'
"startup order: $($bios.StartupOrder -join ',')" | Out-File $out -Append -Encoding utf8
