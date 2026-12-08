# Phase 2b (Stage B): re-apply updated WIM to the existing TEST VHDX, restart VM,
# enable host-side integration services, verify heartbeat + Copy-VMFile channel.
# Only touches the disposable test VHDX/VM created by phase34. Log: work\phase2b_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$wim  = "$root\work\install.wim"
$vhdx = "$root\work\Win10LiteTest.vhdx"
$vmName = 'Win10LiteTest'
$log  = "$root\work\phase2b_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase2b start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

if (-not (Test-Path $vhdx)) { Log 'FATAL: test VHDX missing'; exit 1 }
$vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
if (-not $vm) { Log 'FATAL: test VM missing'; exit 1 }
if ($vm.State -ne 'Off') { Stop-VM -Name $vmName -Force; Log 'VM stopped' }

# --- 1. re-apply image to test VHDX ---
$vhd = Mount-VHD -Path $vhdx -Passthru
$part = $vhd | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1
$drive = $part.DriveLetter
Format-Volume -DriveLetter $drive -FileSystem NTFS -NewFileSystemLabel 'System' -Confirm:$false | Out-Null
Log "reformatted ${drive}:"
dism /English /Apply-Image /ImageFile:"$wim" /Index:1 /ApplyDir:"${drive}:\" | Out-File $log -Append -Encoding utf8
Log "apply exit=$LASTEXITCODE"
if ($LASTEXITCODE -ne 0) { Dismount-VHD -Path $vhdx; Log 'FATAL: apply failed'; exit 1 }
bcdboot "${drive}:\Windows" /s "${drive}:" /f BIOS | Out-File $log -Append -Encoding utf8
Log "bcdboot exit=$LASTEXITCODE"
Dismount-VHD -Path $vhdx

# --- 2. host-side: enable all integration services (guest decides availability) ---
Get-VMIntegrationService -VMName $vmName | Enable-VMIntegrationService
Log 'host integration services enabled'

# --- 3. start + wait for heartbeat ---
Start-VM -Name $vmName
Log 'VM started, waiting up to 180s for heartbeat...'
$hbOk = $false
foreach ($i in 1..18) {
    Start-Sleep -Seconds 10
    $hb = Get-VMIntegrationService -VMName $vmName | Where-Object { $_.Name -match 'Heartbeat|心跳|检测信号' }
    if ($hb -and $hb.PrimaryStatusDescription -match '^(OK|确定)$') { $hbOk = $true; break }
}
Log "heartbeat OK: $hbOk (after $($i*10)s)"
Get-VMIntegrationService -VMName $vmName | Out-String | Out-File $log -Append -Encoding utf8

# --- 4. Copy-VMFile probe (Guest Interface channel) ---
$probe = "$root\work\probe.txt"
'IsoMaker Copy-VMFile probe' | Out-File $probe -Encoding ascii
Copy-VMFile -Name $vmName -SourcePath $probe -DestinationPath 'C:\probe.txt' -CreateFullPath -FileSource Host -ErrorAction SilentlyContinue
Log "Copy-VMFile exit=$LASTEXITCODE err=$($Error[0])"
Log "=== Phase2b done $(Get-Date -Format s) ==="
