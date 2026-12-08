# Pause-point hygiene check: VM states, mounted VHDXs, mounted WIMs.
$out = 'D:\Programs\IsoMaker\work\pause_state.txt'
"=== pause check $(Get-Date -Format s) ===" | Out-File $out -Encoding utf8
Get-VM | ForEach-Object { "VM $($_.Name): $($_.State)" } | Out-File $out -Append -Encoding utf8
Get-VHD -Path 'D:\Programs\IsoMaker\work\*.vhdx' -ErrorAction SilentlyContinue |
    ForEach-Object { "VHD $($_.Path): Attached=$($_.Attached)" } | Out-File $out -Append -Encoding utf8
dism /English /Get-MountedWimInfo | Out-File $out -Append -Encoding utf8
