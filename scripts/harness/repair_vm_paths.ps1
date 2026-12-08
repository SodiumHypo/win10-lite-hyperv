# repair_vm_paths.ps1 - verify and repair VM storage paths broken by the project directory rename
# (D:\Programs\IsoMaker -> D:\Programs\DSHUReverse\IsoMaker). Idempotent, non-destructive:
# it only re-points a disk whose configured path does not exist but whose file exists under
# work\, and only detaches DVD media that no longer resolves. Nothing is deleted.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\DSHUReverse\IsoMaker'
$outDir = "$root\work\harness"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$log = "$outDir\repair_vm_paths.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
Import-Module Hyper-V -ErrorAction SilentlyContinue
"=== repair_vm_paths $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
Log "admin=$(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators'))"

function Find-RealFile([string]$configured) {
    if (-not $configured) { return $null }
    $leaf = Split-Path $configured -Leaf
    $candidates = @(
        (Join-Path "$root\work" $leaf),
        (Join-Path "$root\work\harness\disks" $leaf),
        (Join-Path "$root\work\harness\disks\disks" $leaf)
    )
    foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
    return $null
}

foreach ($vm in @(Get-VM -ErrorAction SilentlyContinue)) {
    Log "VM $($vm.Name) state=$($vm.State) gen=$($vm.Generation) autockpt=$($vm.AutomaticCheckpointsEnabled) snaps=$((@(Get-VMSnapshot -VMName $vm.Name -ErrorAction SilentlyContinue)).Count)"
    foreach ($hd in @(Get-VMHardDiskDrive -VMName $vm.Name)) {
        $p = $hd.Path
        if (-not $p) { Log "  HD ctrl=$($hd.ControllerType)$($hd.ControllerNumber):$($hd.ControllerLocation) path=<none> -> nothing to do"; continue }
        if (Test-Path -LiteralPath $p) { Log "  HD OK $p"; continue }
        $real = Find-RealFile $p
        if ($real) {
            Log "  HD BROKEN $p -> repoint to $real"
            try {
                Set-VMHardDiskDrive -VMName $vm.Name -ControllerType $hd.ControllerType -ControllerNumber $hd.ControllerNumber `
                    -ControllerLocation $hd.ControllerLocation -Path $real -ErrorAction Stop
                $now = (Get-VMHardDiskDrive -VMName $vm.Name | Where-Object {
                        $_.ControllerType -eq $hd.ControllerType -and $_.ControllerNumber -eq $hd.ControllerNumber -and
                        $_.ControllerLocation -eq $hd.ControllerLocation }).Path
                Log "  HD repointed -> $now exists=$(Test-Path -LiteralPath $now)"
            } catch { Log "  HD repoint FAILED: $($_.Exception.Message)" }
        } else {
            Log "  HD BROKEN $p -> no candidate under work\ (left untouched)"
        }
    }
    foreach ($dvd in @(Get-VMDvdDrive -VMName $vm.Name)) {
        if (-not $dvd.Path) { Log "  DVD empty media (good)"; continue }
        if (Test-Path -LiteralPath $dvd.Path) { Log "  DVD media OK $($dvd.Path)"; continue }
        Log "  DVD media dangling '$($dvd.Path)' -> detaching"
        try { Set-VMDvdDrive -VMName $vm.Name -ControllerNumber $dvd.ControllerNumber -ControllerLocation $dvd.ControllerLocation -Path $null -ErrorAction Stop } catch { Log "   detach failed: $($_.Exception.Message)" }
    }
}

Log '--- final state ---'
foreach ($vm in @(Get-VM -ErrorAction SilentlyContinue)) {
    foreach ($hd in @(Get-VMHardDiskDrive -VMName $vm.Name)) { Log "$($vm.Name) HD $($hd.Path) exists=$(Test-Path -LiteralPath $hd.Path)" }
    foreach ($dvd in @(Get-VMDvdDrive -VMName $vm.Name)) { Log "$($vm.Name) DVD '$($dvd.Path)'" }
    Log "$($vm.Name) startup=$((@(Get-VMBios -VMName $vm.Name).StartupOrder) -join ',')"
}
Log '=== done ==='