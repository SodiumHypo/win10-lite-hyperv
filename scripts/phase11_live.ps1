# Live screen capture at +20s and +45s of boot to see BSOD vs logo vs desktop.
$root = 'D:\Programs\IsoMaker'
$vmName = 'Win10LiteTest'
if ((Get-VM -Name $vmName).State -ne 'Off') { Stop-VM -Name $vmName -Force; Start-Sleep -Seconds 5 }
Start-VM -Name $vmName
Start-Sleep -Seconds 20
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_a.png" -Force
Start-Sleep -Seconds 25
& "$root\scripts\vm_thumb.ps1"
Copy-Item "$root\work\vm_screen.png" "$root\work\screen_b.png" -Force
Stop-VM -Name $vmName -Force
'done' | Out-File "$root\work\phase11_log.txt" -Encoding utf8
