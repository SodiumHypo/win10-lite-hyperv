$out = 'D:\Programs\DSHUReverse\IsoMaker\work\kill_and_move.txt'
"=== $(Get-Date -Format s) ===" | Out-File $out -Encoding utf8
Stop-Process -Id 4896 -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 3
"killed 4896 alive=$([bool](Get-Process -Id 4896 -ErrorAction SilentlyContinue))" | Out-File $out -Append -Encoding utf8
$vm = Get-VM -Name 'Win10LiteIS'
if ($vm.State -ne 'Off') { Stop-VM -Name 'Win10LiteIS' -Force; Start-Sleep -Seconds 5 }
Move-VMStorage -VMName 'Win10LiteIS' -DestinationStoragePath 'D:\HyperVs\Win10LiteIS'
"move exit=$LASTEXITCODE" | Out-File $out -Append -Encoding utf8
$v = Get-VM -Name 'Win10LiteIS'
"path=$($v.Path)" | Out-File $out -Append -Encoding utf8
(Get-VMHardDiskDrive -VMName 'Win10LiteIS' | ForEach-Object { "vhd=$($_.Path)" }) | Out-File $out -Append -Encoding utf8
