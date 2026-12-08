# probe_seal.ps1 - is the seal run alive? are dism/vhdx locks involved?
$ErrorActionPreference = 'Continue'
$out = 'D:\Programs\DSHUReverse\IsoMaker\work\harness\probe_seal.txt'
"=== probe seal $(Get-Date -Format s) ===" | Out-File $out -Encoding UTF8
Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='dism.exe' OR Name='dismhost.exe' OR Name='python.exe'" |
    ForEach-Object { "pid=$($_.ProcessId) name=$($_.Name) started=$($_.CreationDate) cmd=$($_.CommandLine)".Substring(0, [Math]::Min(300, "pid=$($_.ProcessId) name=$($_.Name) started=$($_.CreationDate) cmd=$($_.CommandLine)".Length)) } | Out-File $out -Append -Encoding UTF8
'--- files ---' | Out-File $out -Append -Encoding UTF8
foreach ($p in @(
    'D:\Programs\DSHUReverse\IsoMaker\work\install.wim',
    'D:\Programs\DSHUReverse\IsoMaker\work\install_preStageA.wim',
    'D:\Programs\DSHUReverse\IsoMaker\work\mount_seal\Windows',
    'D:\Programs\DSHUReverse\IsoMaker\work\harness\stageA_seal.json'
)) { "path=$p exists=$(Test-Path -LiteralPath $p) size=$(if (Test-Path -LiteralPath $p) { (Get-Item -LiteralPath $p).Length })" | Out-File $out -Append -Encoding UTF8 }
'--- mounted wims ---' | Out-File $out -Append -Encoding UTF8
& dism /English /Get-MountedWimInfo 2>&1 | Out-File $out -Append -Encoding UTF8
'--- free space ---' | Out-File $out -Append -Encoding UTF8
Get-PSDrive D | ForEach-Object { "D: free=$([math]::Round($_.Free/1GB,1))GB" } | Out-File $out -Append -Encoding UTF8
'--- done ---' | Out-File $out -Append -Encoding UTF8