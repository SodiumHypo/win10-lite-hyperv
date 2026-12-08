# Copy Lite author's setup scripts + unattend + setupact.log from guest disk for review.
$root = 'D:\Programs\IsoMaker'
$vhdx = "$root\work\Win10LiteTest.vhdx"
$vhd = Mount-VHD -Path $vhdx -ReadOnly -Passthru
$d = ($vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
foreach ($p in 'Windows\Setup\Scripts\SetupComplete.cmd', 'Windows\Setup\Scripts\computername.cmd', 'Windows\Setup\Scripts\hklm.cmd', 'Windows\Panther\unattend.xml', 'Windows\Panther\setupact.log', 'Windows\Panther\setuperr.log') {
    $src = "${d}:\$p"
    if (Test-Path $src) {
        Copy-Item $src "$root\work\guest_$(Split-Path $p -Leaf)" -Force
    }
}
Dismount-VHD -Path $vhdx
'done' | Out-File "$root\work\phase5k_log.txt" -Encoding utf8
