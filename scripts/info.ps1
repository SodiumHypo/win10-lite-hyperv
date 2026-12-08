$ErrorActionPreference = 'Continue'
$out = 'D:\Programs\IsoMaker\scripts\info_out.txt'
$esd = 'D:\Programs\IsoMaker\images\Win10Lite.esd'
$donor = 'D:\Programs\IsoMaker\images\cn_windows_10_business_editions_version_1909_x64_dvd_0ca83907.iso'

"=== Win10Lite.esd info ===" | Out-File $out -Encoding utf8
dism /English /Get-WimInfo /WimFile:"$esd" | Out-File $out -Append -Encoding utf8

"`n=== Donor ISO sources ===" | Out-File $out -Append -Encoding utf8
$di = Mount-DiskImage -ImagePath $donor -PassThru
Start-Sleep -Milliseconds 800
$dl = ($di | Get-Volume).DriveLetter
"DriveLetter=$dl" | Out-File $out -Append -Encoding utf8
Get-ChildItem "${dl}:\sources" -Filter "install.*" | Select-Object Name,Length | Out-String | Out-File $out -Append -Encoding utf8
$inst = if (Test-Path "${dl}:\sources\install.wim") { "${dl}:\sources\install.wim" } else { "${dl}:\sources\install.esd" }
"InstallImage=$inst" | Out-File $out -Append -Encoding utf8
dism /English /Get-WimInfo /WimFile:"$inst" | Select-String -Pattern "Index|Name|Version|ServicePack|Build" | Out-String | Out-File $out -Append -Encoding utf8
Dismount-DiskImage -ImagePath $donor | Out-Null
"DONE" | Out-File $out -Append -Encoding utf8
