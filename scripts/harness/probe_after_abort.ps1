# probe_after_abort.ps1 - who is alive and what state is the VM in, after the cycle aborted.
$ErrorActionPreference = 'Continue'
$out = 'D:\Programs\DSHUReverse\IsoMaker\work\harness\probe_abort.txt'
"=== probe abort $(Get-Date -Format s) ===" | Out-File $out -Encoding UTF8
Import-Module Hyper-V -ErrorAction SilentlyContinue
foreach ($vm in @(Get-VM -ErrorAction SilentlyContinue)) {
    "VM $($vm.Name) state=$($vm.State) uptime=$($vm.Uptime) autockpt=$($vm.AutomaticCheckpointsEnabled)" | Out-File $out -Append -Encoding UTF8
    foreach ($hd in @(Get-VMHardDiskDrive -VMName $vm.Name)) { "   hd $($hd.Path) exists=$(Test-Path $hd.Path)" | Out-File $out -Append -Encoding UTF8 }
}
'--- processes ---' | Out-File $out -Append -Encoding UTF8
Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='python.exe' OR Name='dism.exe'" |
    Where-Object { $_.CommandLine -match 'harness|cycle|run_elevated' } |
    ForEach-Object { "pid=$($_.ProcessId) started=$($_.CreationDate) cmd=$($_.CommandLine)" | Out-File $out -Append -Encoding UTF8 }
'--- recent application/system errors ---' | Out-File $out -Append -Encoding UTF8
Get-WinEvent -FilterHashtable @{LogName='Application','System'; Level=1,2,3; StartTime=(Get-Date).AddMinutes(-15)} -MaxEvents 25 -ErrorAction SilentlyContinue |
    ForEach-Object { "$($_.TimeCreated) [$($_.LogName)] $($_.ProviderName) id=$($_.Id) :: $((($_.Message -split "`n")[0]))" } | Out-File $out -Append -Encoding UTF8
'--- mounted ---' | Out-File $out -Append -Encoding UTF8
Get-ChildItem 'D:\Programs\DSHUReverse\IsoMaker\work\harness\disks\*.vhdx' -ErrorAction SilentlyContinue | ForEach-Object {
    try { $v = Get-VHD -Path $_.FullName -ErrorAction Stop; "vhdx $($_.Name) attached=$($v.Attached)" | Out-File $out -Append -Encoding UTF8 } catch { "vhdx $($_.Name) err" | Out-File $out -Append -Encoding UTF8 }
}
'=== done ===' | Out-File $out -Append -Encoding UTF8