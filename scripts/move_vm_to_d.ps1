# Relocate Win10LiteIS (config + disk) to D:\HyperVs\Win10LiteIS per project convention.
$out = 'D:\Programs\DSHUReverse\IsoMaker\work\move_vm.txt'
"=== $(Get-Date -Format s) ===" | Out-File $out -Encoding utf8
$vm = Get-VM -Name 'Win10LiteIS'
if ($vm.State -ne 'Off') { Stop-VM -Name 'Win10LiteIS' -Force; Start-Sleep -Seconds 5 }
Move-VMStorage -VMName 'Win10LiteIS' -DestinationStoragePath 'D:\HyperVs\Win10LiteIS'
"move exit=$LASTEXITCODE" | Out-File $out -Append -Encoding utf8
$v = Get-VM -Name 'Win10LiteIS'
"path=$($v.Path)" | Out-File $out -Append -Encoding utf8
(Get-VMHardDiskDrive -VMName 'Win10LiteIS' | ForEach-Object { "vhd=$($_.Path)" }) | Out-File $out -Append -Encoding utf8
