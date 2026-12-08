$root = 'D:\Programs\IsoMaker'
$img = Mount-DiskImage -ImagePath 'D:\Downloads\vmguest.iso' -PassThru
$d = ($img | Get-Volume).DriveLetter
Copy-Item "${d}:\support\amd64\Windows6.2-HyperVIntegrationServices-x64.cab" "$root\work\vmguest\" -Force
Copy-Item "${d}:\support\amd64\Windows6.x-HyperVIntegrationServices-x64.cab" "$root\work\vmguest\" -Force
Dismount-DiskImage -ImagePath 'D:\Downloads\vmguest.iso'
"copied cabs" | Out-File "$root\work\phase50_log.txt" -Encoding utf8
