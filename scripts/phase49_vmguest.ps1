# Phase 49: inspect user-provided vmguest.iso; extract driver binaries + catalogs for the
# alternate-version bypass test (blacklist discriminates content; old 6.3 hashes differ).
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase49_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== Phase49 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
$img = Mount-DiskImage -ImagePath 'D:\Downloads\vmguest.iso' -PassThru
$vol = $img | Get-Volume
$d = $vol.DriveLetter
Log "iso drive=${d}:"
Get-ChildItem "${d}:\" -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Extension -in '.sys', '.cab', '.cat', '.inf', '.exe', '.dll' } |
    ForEach-Object { Log "$($_.FullName.Substring(3)) size=$($_.Length) ver=$($_.VersionInfo.FileVersion)" }
New-Item -Path "$root\work\vmguest" -ItemType Directory -Force | Out-Null
Get-ChildItem "${d}:\" -Recurse -File -Include '*.sys', '*.cat' -ErrorAction SilentlyContinue | ForEach-Object {
    Copy-Item $_.FullName "$root\work\vmguest\$($_.Name)" -Force
}
Dismount-DiskImage -ImagePath 'D:\Downloads\vmguest.iso'
Log '=== Phase49 done ==='
