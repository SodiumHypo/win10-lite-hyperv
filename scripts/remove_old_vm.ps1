# User-authorized complete removal of the old-image VM Win10LiteHV (config + disk + folder).
$out = 'D:\Programs\DSHUReverse\IsoMaker\work\remove_old_vm.txt'
"=== $(Get-Date -Format s) ===" | Out-File $out -Encoding utf8
$vm = Get-VM -Name 'Win10LiteHV' -ErrorAction SilentlyContinue
if ($vm) {
    if ($vm.State -ne 'Off') { Stop-VM -Name 'Win10LiteHV' -Force; Start-Sleep -Seconds 5 }
    Remove-VM -Name 'Win10LiteHV' -Force
    'VM removed' | Out-File $out -Append -Encoding utf8
} else { 'VM not present' | Out-File $out -Append -Encoding utf8 }
$p = 'D:\HyperVs\Win10LiteHV'
if (Test-Path $p) {
    Remove-Item $p -Recurse -Force
    "folder removed exists=$(Test-Path $p)" | Out-File $out -Append -Encoding utf8
}
Get-VM | ForEach-Object { "remaining VM: $($_.Name)" } | Out-File $out -Append -Encoding utf8
