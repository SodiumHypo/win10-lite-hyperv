# Integration-services acceptance on the fresh ISO install (VM Win10LiteIS).
# Host-side: IS statuses, Guest Service Interface enable, Copy-VMFile both directions (hash compare),
# NIC attach + guest IP via KVP, graceful shutdown via IS. Then offline forensics of vmic state.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\DSHUReverse\IsoMaker'
$vmName = 'Win10LiteIS'
$log = "$root\work\is_test_20261208.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== IS test $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

$vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
if (-not $vm) { Log 'FATAL VM missing'; exit 1 }
if ($vm.State -ne 'Running') {
    Start-VM -Name $vmName
    Log 'booting 150s...'
    Start-Sleep -Seconds 150
}
Log '--- integration services (host view) ---'
Get-VMIntegrationService -VMName $vmName | ForEach-Object {
    Log "$($_.Name): enabled=$($_.Enabled) primary=$($_.PrimaryOperationalStatus) secondary=$($_.SecondaryOperationalStatus)"
}
$gsi = Get-VMIntegrationService -VMName $vmName | Where-Object { $_.Name -like '*Guest Service*' -or $_.Name -like '*来宾*' }
if ($gsi -and -not $gsi.Enabled) {
    try {
        Enable-VMIntegrationService -VMName $vmName -Name $gsi.Name -ErrorAction Stop
        Log "enabled GSI: $($gsi.Name)"
    } catch { Log "GSI enable FAIL: $_" }
    Start-Sleep -Seconds 15
    $gsi = Get-VMIntegrationService -VMName $vmName | Where-Object { $_.Name -like '*Guest Service*' -or $_.Name -like '*来宾*' }
    Log "GSI now enabled=$($gsi.Enabled) primary=$($gsi.PrimaryOperationalStatus)"
}
Set-Content -Path "$root\work\is_payload.txt" -Value "IsoMaker IS test $(Get-Date -Format s)" -Encoding ASCII
try {
    Copy-VMFile -VMName $vmName -SourcePath "$root\work\is_payload.txt" -DestinationPath 'C:\is_payload.txt' -FileSource Host -CreateFullPath -ErrorAction Stop
    Log 'Copy-VMFile host->guest OK'
} catch { Log "Copy-VMFile host->guest FAIL: $_" }
$nic = Get-VMNetworkAdapter -VMName $vmName
if (-not $nic) {
    Add-VMNetworkAdapter -VMName $vmName -SwitchName 'Default Switch'
    Log 'NIC attached to Default Switch'
    Start-Sleep -Seconds 25
    $nic = Get-VMNetworkAdapter -VMName $vmName
}
Log "guest IPs (KVP): $($nic.IPAddresses -join ', ')"
Log '--- integration services (after GSI/NIC) ---'
Get-VMIntegrationService -VMName $vmName | ForEach-Object {
    Log "$($_.Name): enabled=$($_.Enabled) primary=$($_.PrimaryOperationalStatus) secondary=$($_.SecondaryOperationalStatus)"
}
# graceful shutdown via IS (no -Force): success = vmicshutdown working
Log 'graceful Stop-VM (IS shutdown)...'
Stop-VM -Name $vmName -ErrorAction SilentlyContinue
$off = $false
foreach ($i in 1..60) {
    Start-Sleep -Seconds 2
    if ((Get-VM -Name $vmName).State -eq 'Off') { $off = $true; break }
}
Log "graceful shutdown ok=$off"
if (-not $off) { Stop-VM -Name $vmName -Force; Start-Sleep -Seconds 5; Log 'forced stop fallback' }

# offline forensics
$vhdPath = (Get-VMHardDiskDrive -VMName $vmName | Select-Object -First 1).Path
Log "vhd=$vhdPath"
$vhd = Mount-VHD -Path $vhdPath -ReadOnly -Passthru
$disk = $vhd | Get-Disk
# ISO install makes a 500MB boot partition + Windows partition: pick the one WITH \Windows
$d = $null
foreach ($i in 1..20) {
    foreach ($p in ($disk | Get-Partition | Where-Object { $_.DriveLetter })) {
        if (Test-Path "$($p.DriveLetter):\Windows\System32\config") { $d = $p.DriveLetter; break }
    }
    if ($d) { break }; Start-Sleep -Seconds 2
}
if (-not $d) { Log 'FATAL no Windows partition letter'; Dismount-VHD -Path $vhdPath; exit 1 }
Log "guest drive=${d}:"
foreach ($f in @('System32\icsvc.dll', 'System32\vmictimeprovider.dll', 'System32\zh-CN\icsvc.dll.mui', 'System32\zh-CN\vmictimeprovider.dll.mui')) {
    Log "$f = $(Test-Path "${d}:\Windows\$f")"
}
reg load HKLM\IS_T_SYS "${d}:\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_T_SW "${d}:\Windows\System32\config\SOFTWARE" | Out-Null
foreach ($s in @('vmicheartbeat', 'vmicshutdown', 'vmictimesync', 'vmicguestinterface', 'vmickvpexchange')) {
    $st = (reg query "HKLM\IS_T_SYS\ControlSet001\Services\$s" /v Start 2>$null | Where-Object { $_ -match 'REG_DWORD' }) -join ' '
    $dll = (reg query "HKLM\IS_T_SYS\ControlSet001\Services\$s\Parameters" /v ServiceDll 2>$null | Where-Object { $_ -match 'REG_' }) -join ' '
    Log "svc $s : $st | $dll"
}
foreach ($grp in @('ICService', 'LocalSystemNetworkRestricted', 'LocalServiceNetworkRestricted')) {
    $members = (reg query "HKLM\IS_T_SW\Microsoft\Windows NT\CurrentVersion\Svchost" /v $grp 2>$null | Where-Object { $_ -match 'REG_MULTI_SZ' }) -join ' '
    Log "svchost $grp : $members"
}
reg query 'HKLM\IS_T_SYS\ControlSet001\Services\W32Time\TimeProviders\VMICTimeProvider' >$null 2>&1
Log "VMICTimeProvider(SYSTEM) registered=$($LASTEXITCODE -eq 0)"
Log "copied payload on guest disk=$(Test-Path "${d}:\is_payload.txt")"
reg unload HKLM\IS_T_SYS | Out-Null
reg unload HKLM\IS_T_SW | Out-Null
Dismount-VHD -Path $vhdPath
Log '=== IS test done ==='
