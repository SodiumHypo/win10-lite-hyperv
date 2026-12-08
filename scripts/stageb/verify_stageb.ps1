# verify_stageb.ps1 -- offline verification of the Stage B registry/file state.
#
# Reads the image hives (reg load/reg unload; no writes to image content, but the hives
# must not be held by another process) and answers one question: would the five vmic
# services start, and is the W32Time VMIC provider registered?
#
# Every check prints PASS/FAIL/WARN plus the value it actually saw, so a failure is
# diagnosable without re-running apply.  Exit code 0 = all PASS, 1 = at least one FAIL.
#
# Requires an elevated session (reg load needs SeRestorePrivilege).

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$MountDir,
    [string]$SystemHive,
    [string]$SoftwareHive,
    [string]$Manifest,
    [string[]]$Services,
    [string]$HivePrefix = 'IS_STAGEB_V',
    [string]$SystemDrive = 'C:',
    [string]$OutFile,
    [switch]$SkipCatalogScan
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'stageb_common.ps1')

$RepoRoot = Get-RepoRoot -ScriptRoot $PSScriptRoot
$RegPrivCs = Join-Path $RepoRoot 'scripts\regpriv.cs'
if (-not (Test-Path -LiteralPath $RegPrivCs)) { $RegPrivCs = Join-Path $PSScriptRoot 'lib\regpriv.cs' }
$RegCopyPs1 = Join-Path $RepoRoot 'scripts\regcopy.ps1'
if (-not (Test-Path -LiteralPath $RegCopyPs1)) { $RegCopyPs1 = Join-Path $PSScriptRoot 'lib\regcopy.ps1' }

$AllServices = @('vmicheartbeat', 'vmicshutdown', 'vmictimesync', 'vmicguestinterface', 'vmickvpexchange')
if (-not $Services -or $Services.Count -eq 0) { $Services = $AllServices }
if (-not $Manifest) { $Manifest = Join-Path $RepoRoot 'work\assets\stageB\manifest.pending.json' }
if (-not $SystemHive) { $SystemHive = Join-VolumePath $MountDir 'Windows\System32\config\SYSTEM' }
if (-not $SoftwareHive) { $SoftwareHive = Join-VolumePath $MountDir 'Windows\System32\config\SOFTWARE' }
if (-not $OutFile) {
    $dir = Join-Path $RepoRoot 'work\stageb'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $OutFile = Join-Path $dir ('verify_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.json')
}

$rows = New-Object System.Collections.Generic.List[object]
$counts = @{ PASS = 0; FAIL = 0; WARN = 0; INFO = 0 }

function Add-Row([string]$Status, [string]$Check, [string]$Detail) {
    $rows.Add([ordered]@{ status = $Status; check = $Check; detail = $Detail }) | Out-Null
    $counts[$Status] = [int]$counts[$Status] + 1
    $line = '  [{0}] {1,-46} {2}' -f $Status, $Check, $Detail
    Write-Host $line
}
function Pass([string]$c, [string]$d) { Add-Row 'PASS' $c $d }
function Fail([string]$c, [string]$d) { Add-Row 'FAIL' $c $d }
function Warn([string]$c, [string]$d) { Add-Row 'WARN' $c $d }
function Info([string]$c, [string]$d) { Add-Row 'INFO' $c $d }

Write-Host ''
Write-Host ('=== verify_stageb  mount={0}' -f $MountDir)
Write-Host ''

# ---------------------------------------------------------------- environment

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdmin) { Pass 'elevated' 'administrator token' } else { Fail 'elevated' 'reg load needs SeRestorePrivilege; run in the elevated deploy session' }

$volume = $MountDir.TrimEnd('\')
$sysCheck = Test-HiveFile $SystemHive
$swCheck = Test-HiveFile $SoftwareHive
if ($sysCheck.ok) { Pass 'system_hive' $SystemHive } else { Fail 'system_hive' ("$SystemHive " + $sysCheck.reason) }
if ($swCheck.ok) { Pass 'software_hive' $SoftwareHive } else { Fail 'software_hive' ("$SoftwareHive " + $swCheck.reason) }

if (-not (Test-Path -LiteralPath $Manifest)) {
    Fail 'manifest' "missing: $Manifest"
    Write-Host ''
    Write-Host 'cannot continue without a manifest'
    exit 1
}
$mf = Get-Content -LiteralPath $Manifest -Raw -Encoding UTF8 | ConvertFrom-Json
Info 'manifest' $Manifest

# ---------------------------------------------------------------- static files

foreach ($f in @($mf.files)) {
    if (-not $f -or -not $f.rel) { continue }
    $rel = [string]$f.rel
    if ($f.skip) { Info ('file:' + $rel) 'skipped by manifest (out of scope)'; continue }
    $path = Join-VolumePath $volume $rel
    $id = Get-FileIdentity $path
    if (-not $id.exists) {
        if ($f.required) { Fail ('file:' + $rel) 'MISSING (required)' }
        else { Warn ('file:' + $rel) 'absent (optional)' }
        continue
    }
    $pinned = [string]$f.sha256
    $detail = ('size={0} ver={1} sha256={2}' -f $id.size, $id.file_version, $id.sha256)
    if ($pinned) {
        if ($id.sha256 -eq $pinned) { Pass ('file:' + $rel) ($detail + ' (matches manifest)') }
        else { Fail ('file:' + $rel) ($detail + " != manifest $pinned") }
    } else {
        Warn ('file:' + $rel) ($detail + ' (manifest hash unpinned; run apply_stageb.ps1 -PinManifest)')
    }
    if ($f.expect_version_prefix -and $id.file_version -and -not ($id.file_version -like ($f.expect_version_prefix + '*'))) {
        Warn ('file_version:' + $rel) ("$($id.file_version) does not start with $($f.expect_version_prefix)")
    }
}

$hardRel = 'Windows\System32\vmbuspipe.dll'
if ($mf.hard_dependency -and $mf.hard_dependency.rel) { $hardRel = [string]$mf.hard_dependency.rel }
$hardId = Get-FileIdentity (Join-VolumePath $volume $hardRel)
if ($hardId.exists) { Pass ('file:' + $hardRel) ('present ' + $hardId.file_version + ' (icsvc.dll hard dependency)') }
else { Fail ('file:' + $hardRel) 'MISSING: icsvc.dll cannot load without it' }

# ---------------------------------------------------------------- catalogs

if (-not $SkipCatalogScan) {
    $catRootRel = [string]$mf.catroot_dir
    if (-not $catRootRel) { $catRootRel = 'Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}' }
    $catRootDir = Join-VolumePath $volume $catRootRel
    if (-not (Test-Path -LiteralPath $catRootDir)) {
        Fail 'catroot' ("missing: $catRootDir")
    } else {
        $imageCats = @(Get-ChildItem -LiteralPath $catRootDir -Filter *.cat -File -ErrorAction SilentlyContinue)
        Info 'catroot' ('{0} catalogs in image' -f $imageCats.Count)
        foreach ($c in @($mf.catalogs)) {
            if (-not $c -or -not $c.name) { continue }
            $hit = $imageCats | Where-Object { $_.Name -ieq [string]$c.name } | Select-Object -First 1
            if ($hit) { Pass ('cat:' + $c.name) 'present' } else { Fail ('cat:' + $c.name) 'MISSING from CatRoot' }
        }
        foreach ($rel in @(@($mf.files) | Where-Object { $_ -and $_.required -and -not $_.skip } | ForEach-Object { [string]$_.rel })) {
            $p = Join-VolumePath $volume $rel
            if (-not (Test-Path -LiteralPath $p)) { continue }
            $digest = $null
            try { $digest = Get-AuthenticodeSha256 -Path $p } catch { }
            if (-not $digest) { continue }
            $cover = Find-CoveringCat -DigestHex $digest -CatPaths @($imageCats | ForEach-Object { $_.FullName })
            if ($cover) { Pass ('cat_coverage:' + $rel) ('covered by ' + (Split-Path $cover -Leaf)) }
            else { Warn ('cat_coverage:' + $rel) 'no catalog in the image carries this Authenticode digest (fine for user-mode DLLs unless UMCI/SAC is enforced)' }
        }
    }
}

# ---------------------------------------------------------------- registry

$sysRoot = 'HKLM\' + $HivePrefix + '_SYS'
$swRoot = 'HKLM\' + $HivePrefix + '_SW'
$loaded = New-Object System.Collections.Generic.List[string]

function Unload-VerifyHives {
    foreach ($h in @($loaded)) {
        [gc]::Collect(); [gc]::WaitForPendingFinalizers()
        $r = Invoke-RegExe -Arguments @('unload', $h) -What "unload $h"
        if ($r.rc -ne 0) { Start-Sleep -Milliseconds 300; $r = Invoke-RegExe -Arguments @('unload', $h) -What 'unload retry' }
        if ($r.rc -ne 0) { Warn 'hive_unload' ("$h : " + $r.output) }
    }
    $loaded.Clear()
}

trap {
    try { Unload-VerifyHives } catch { }
    Write-Host ('verify_stageb: unhandled error: ' + $_.Exception.Message)
    exit 1
}

if (-not ($sysCheck.ok -and $swCheck.ok -and $isAdmin)) {
    Write-Host ''
    Write-Host 'registry checks need readable hives and elevation; skipping them.'
    $summary = [ordered]@{
        tool = 'verify_stageb.ps1'; generated = (Get-Date).ToString('o'); mount_dir = $MountDir
        counts = $counts; checks = $rows.ToArray(); verdict = $(if ($counts.FAIL -gt 0) { 'FAIL' } else { 'INCOMPLETE' })
    }
    $summary | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $OutFile -Encoding UTF8
    Write-Host ('report: ' + $OutFile)
    exit 1
}

$r = Invoke-RegExe -Arguments @('load', $sysRoot, $SystemHive) -What 'load SYSTEM'
if ($r.rc -ne 0) { Fail 'hive_load:SYSTEM' $r.output; Unload-VerifyHives; exit 1 }
[void]$loaded.Add($sysRoot)
$r = Invoke-RegExe -Arguments @('load', $swRoot, $SoftwareHive) -What 'load SOFTWARE'
if ($r.rc -ne 0) { Fail 'hive_load:SOFTWARE' $r.output; Unload-VerifyHives; exit 1 }
[void]$loaded.Add($swRoot)
Pass 'hive_load' 'SYSTEM + SOFTWARE loaded'

$ctl = Get-ControlSetName -SystemHiveRoot $sysRoot -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 -Logger $null
if ($ctl) { Pass 'control_set' $ctl } else { Fail 'control_set' 'could not resolve Select\Current'; Unload-VerifyHives; exit 1 }
$servicesPath = '{0}\{1}\Services' -f $sysRoot, $ctl

# prerequisites
$vmbusKey = Open-RegKeyRO -FullPath ('{0}\vmbus' -f $servicesPath) -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
if ($vmbusKey) { $vmbusKey.Close(); Pass 'prereq:vmbus_service' 'present' }
else { Fail 'prereq:vmbus_service' 'absent: Stage B channels cannot work without the VMBus bus driver service' }

$vmgidKey = Open-RegKeyRO -FullPath ('{0}\vmgid' -f $servicesPath) -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
if ($vmgidKey) { $vmgidKey.Close(); Pass 'prereq:vmgid_service' 'present (vmictimesync DependOnService=VmGid)' }
else {
    if (@($Services) -contains 'vmictimesync') { Fail 'prereq:vmgid_service' 'absent: vmictimesync will fail with 1075 (dependency not found)' }
    else { Warn 'prereq:vmgid_service' 'absent' }
}

# services
foreach ($svc in @($Services)) {
    $tpl = @($mf.services) | Where-Object { $_.name -eq $svc } | Select-Object -First 1
    if (-not $tpl) { Fail ('service:' + $svc) 'no template in manifest'; continue }
    $expect = @{
        name = $svc; start = [int]$tpl.start; type = [int]$tpl.type
        svchost_group = [string]$tpl.svchost_group; object_name = [string]$tpl.object_name
        service_dll = [string]$tpl.service_dll; service_main = [string]$tpl.service_main
    }
    $checks = Test-ServiceKeyState -ServicesRoot $servicesPath -Expect $expect -VolumeRoot $volume -SystemDrive $SystemDrive -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    foreach ($c in $checks) {
        $name = ('{0}:{1}' -f $svc, $c.check)
        if ($c.ok) { Pass $name $c.detail } else { Fail $name $c.detail }
    }
    # DependOnService must resolve (case-insensitive) inside Services
    $k = Open-RegKeyRO -FullPath ('{0}\{1}' -f $servicesPath, $svc) -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    if ($k) {
        $deps = Get-RegMultiSz -Key $k -Name 'DependOnService'
        if ($null -ne $deps -and @($deps).Count -gt 0) {
            foreach ($d in @($deps)) {
                $depKey = Open-RegKeyRO -FullPath ('{0}\{1}' -f $servicesPath, $d) -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
                if ($depKey) { $depKey.Close(); Pass ('{0}:depend_on_service' -f $svc) ("$d present") }
                else { Fail ('{0}:depend_on_service' -f $svc) ("$d MISSING") }
            }
        }
        $k.Close()
    }
}

# svchost membership (expected final state from the manifest baseline, filtered by $Services)
$svchostPath = '{0}\Microsoft\Windows NT\CurrentVersion\Svchost' -f $swRoot
$sk = Open-RegKeyRO -FullPath $svchostPath -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
if (-not $sk) {
    Fail 'svchost' 'Svchost key missing'
} else {
    foreach ($g in (Get-SpecPairs -Object $mf.svchost)) {
        $gname = [string]$g.Name
        $expected = @(@($g.Value.members) | Where-Object { @($Services) -contains $_ })
        $actual = Get-RegMultiSz -Key $sk -Name $gname
        if ($null -eq $actual) {
            if ($expected.Count -eq 0) { Info ('svchost:' + $gname) 'absent, no selected member needs it' }
            else { Fail ('svchost:' + $gname) ('absent, expected members: ' + ($expected -join ',')) }
            continue
        }
        if ($expected.Count -eq 0) { Info ('svchost:' + $gname) ('{0} members, untouched by this stage' -f @($actual).Count); continue }
        $cmp = Compare-MemberList -Actual @($actual) -Expected $expected
        if ($cmp.ok) { Pass ('svchost:' + $gname) ('{0} members, contains {1}' -f @($actual).Count, ($expected -join ',')) }
        else { Fail ('svchost:' + $gname) ('missing ' + ($cmp.missing -join ',') + " (now: " + (@($actual) -join ',') + ')') }
        # duplicate check: SCM tolerates it, but a dupe means a bad merge
        $dupes = @($actual | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
        if ($dupes.Count -gt 0) { Warn ('svchost_dupes:' + $gname) ($dupes -join ',') }
    }
    $sk.Close()
}

# time provider
$tpKeyRel = [string]$mf.time_provider.key
if (-not $tpKeyRel) { $tpKeyRel = 'ControlSet001\Services\W32Time\TimeProviders\VMICTimeProvider' }
$tpKeyRel = ($tpKeyRel -replace '^ControlSet\d{3}\\', ($ctl + '\'))
$tpFull = '{0}\{1}' -f $sysRoot, $tpKeyRel
$tk = Open-RegKeyRO -FullPath $tpFull -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
if (-not $tk) {
    Fail 'time_provider' ("absent: $tpKeyRel")
} else {
    $dll = [string](Get-RegValueRaw -Key $tk -Name 'DllName')
    $en = Get-RegValueRaw -Key $tk -Name 'Enabled'
    $inp = Get-RegValueRaw -Key $tk -Name 'InputProvider'
    $dllRel = Resolve-DllValuePath -Value $dll -SystemDrive $SystemDrive
    $leaf = ''
    if ($dllRel) { $leaf = Split-Path $dllRel -Leaf }
    if ($leaf -ieq 'vmictimeprovider.dll') { Pass 'time_provider:DllName' $dll } else { Fail 'time_provider:DllName' ("'$dll' does not name vmictimeprovider.dll") }
    if ($null -ne $en -and [int]$en -eq 1) { Pass 'time_provider:Enabled' '1' } else { Fail 'time_provider:Enabled' ("$en") }
    if ($null -ne $inp -and [int]$inp -eq 1) { Pass 'time_provider:InputProvider' '1' }
    else { Warn 'time_provider:InputProvider' ("$inp (1 marks the provider as a time source)") }
    if ($dllRel -and (Test-Path -LiteralPath (Join-VolumePath $volume $dllRel))) { Pass 'time_provider:dll_present' $dllRel }
    else { Fail 'time_provider:dll_present' ("$dllRel not in image") }
    if (Get-RegValueKind -Key $tk -Name 'DllHash') { Info 'time_provider:DllHash' 'present (copied from donor); must equal sha256 of the installed DLL' }
    $tk.Close()
}

Unload-VerifyHives

# ---------------------------------------------------------------- verdict

$status = 'PASS'
if ($counts.FAIL -gt 0) { $status = 'FAIL' }
$summary = [ordered]@{
    tool = 'verify_stageb.ps1'
    schema = 'isomaker.stageb.verify/1'
    generated = (Get-Date).ToString('o')
    mount_dir = $MountDir
    system_hive = $SystemHive
    software_hive = $SoftwareHive
    manifest = $Manifest
    services = @($Services)
    counts = $counts
    verdict = $status
    checks = $rows.ToArray()
}
$summary | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $OutFile -Encoding UTF8

Write-Host ''
Write-Host ('=== {0}  PASS={1} FAIL={2} WARN={3}' -f $status, $counts.PASS, $counts.FAIL, $counts.WARN)
Write-Host ('report: ' + $OutFile)
if ($status -eq 'PASS') { exit 0 }
exit 1
