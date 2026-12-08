# Remove the leftover experimental VM Win10LiteVer9 (its disk is being cleaned up).
$out = 'D:\Programs\IsoMaker\work\remove_ver9.txt'
$vm = Get-VM -Name 'Win10LiteVer9' -ErrorAction SilentlyContinue
if ($vm) {
    if ($vm.State -ne 'Off') { Stop-VM -Name 'Win10LiteVer9' -Force; Start-Sleep -Seconds 5 }
    Remove-VM -Name 'Win10LiteVer9' -Force
    "removed VM Win10LiteVer9" | Out-File $out -Encoding utf8
} else { "VM Win10LiteVer9 not present" | Out-File $out -Encoding utf8 }
