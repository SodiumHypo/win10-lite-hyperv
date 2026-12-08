# probe_env.ps1 - read-only environment probe for the cycle harness (elevated).
# Writes work\harness\probe_env.txt. No mutation of VM/disk state.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\DSHUReverse\IsoMaker'
$outDir = "$root\work\harness"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$log = "$outDir\probe_env.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== probe $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
Log "admin=$(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators'))"
Import-Module Hyper-V -ErrorAction SilentlyContinue
Log "hv module=$((Get-Module Hyper-V).Version)"

try {
    foreach ($vm in @(Get-VM)) {
        Log "VM $($vm.Name) state=$($vm.State) gen=$($vm.Generation) ver=$($vm.Version) path=$($vm.Path)"
        Log "   autocheckpoints=$($vm.AutomaticCheckpointsEnabled) integrationServicesEnabled=$($vm.IntegrationServicesEnabled)"
        foreach ($hd in @(Get-VMHardDiskDrive -VMName $vm.Name)) {
            Log "   HD ctrl=$($hd.ControllerType)$($hd.ControllerNumber):$($hd.ControllerLocation) path=$($hd.Path) exists=$(Test-Path $hd.Path)"
        }
        foreach ($dvd in @(Get-VMDvdDrive -VMName $vm.Name)) {
            Log "   DVD ctrl=$($dvd.ControllerType)$($dvd.ControllerNumber):$($dvd.ControllerLocation) path='$($dvd.Path)'"
        }
        $snaps = @(Get-VMSnapshot -VMName $vm.Name -ErrorAction SilentlyContinue)
        Log "   snapshots=$($snaps.Count)$(if ($snaps.Count) { ' -> ' + (($snaps | ForEach-Object { $_.Name }) -join ',') })"
        try { Log "   bios startup=$(($(Get-VMBios -VMName $vm.Name).StartupOrder) -join ',')" } catch { Log "   bios read failed: $($_.Exception.Message)" }
        try { Log "   memory=$([math]::Round((Get-VMMemory -VMName $vm.Name).Startup/1MB))MB" } catch { }
        try { Log "   processors=$((Get-VMProcessor -VMName $vm.Name).Count)" } catch { }
        try {
            foreach ($is in @(Get-VMIntegrationService -VMName $vm.Name)) {
                Log "   IS $($is.Name): enabled=$($is.Enabled) status='$($is.PrimaryStatusDescription)'"
            }
        } catch { Log "   IS read failed: $($_.Exception.Message)" }
    }
} catch { Log "Get-VM failed: $($_.Exception.Message)" }

Log '--- files ---'
foreach ($f in @(
    "$root\work\install.wim",
    "$root\work\Win10LiteTest.vhdx",
    "$root\work\DonorCtrl.vhdx",
    "$root\images\Win10Lite.esd"
)) { Log "file $f exists=$(Test-Path $f) size=$(if (Test-Path $f) { (Get-Item $f).Length })" }

Log '--- stray avhdx / disks ---'
Get-ChildItem "$root\work\*.avhdx" -ErrorAction SilentlyContinue | ForEach-Object { Log "stray $($_.FullName) size=$($_.Length)" }
Get-ChildItem "$root\work\*.vhdx" -ErrorAction SilentlyContinue | ForEach-Object {
    try {
        $v = Get-VHD -Path $_.FullName -ErrorAction Stop
        Log "vhdx $($_.Name) attached=$($v.Attached) type=$($v.VhdType) size=$([math]::Round($v.Size/1GB,1))GB filesize=$([math]::Round($_.Length/1GB,2))GB parent='$($v.ParentPath)'"
    } catch { Log "vhdx $($_.Name) unreadable: $($_.Exception.Message)" }
}

Log '--- mounted wims ---'
dism /English /Get-MountedWimInfo 2>&1 | Out-File $log -Append -Encoding utf8
Log '--- free space ---'
Get-PSDrive D | ForEach-Object { Log "D: used=$([math]::Round($_.Used/1GB,1))GB free=$([math]::Round($_.Free/1GB,1))GB" }
Log '--- old-root references in config ---'
foreach ($vm in @(Get-VM -ErrorAction SilentlyContinue)) {
    $txt = @(Get-VMHardDiskDrive -VMName $vm.Name -ErrorAction SilentlyContinue | ForEach-Object { $_.Path }) +
           @(Get-VMDvdDrive -VMName $vm.Name -ErrorAction SilentlyContinue | ForEach-Object { $_.Path }) +
           @($vm.Path)
    foreach ($t in $txt) { if ($t -match 'IsoMaker' -and $t -notmatch 'DSHUReverse') { Log "OLDROOT $($vm.Name): $t" } }
}
Log '=== probe done ==='