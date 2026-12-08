$out = 'D:\Programs\DSHUReverse\IsoMaker\work\proc_check.txt'
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | ForEach-Object {
    "pid=$($_.ProcessId) mem=$([math]::Round($_.WorkingSetSize/1MB))MB cmd=$($_.CommandLine)"
} | Out-File $out -Encoding utf8
Get-VHD -Path 'D:\Programs\DSHUReverse\IsoMaker\work\harness\disks\*.vhdx' -ErrorAction SilentlyContinue |
    ForEach-Object { "vhd attached=$($_.Attached) path=$($_.Path)" } | Out-File $out -Append -Encoding utf8
