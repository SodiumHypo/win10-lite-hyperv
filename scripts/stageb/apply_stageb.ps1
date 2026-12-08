# apply_stageb.ps1 -- Stage B: install the five Hyper-V integration services into an
# OFFLINE image (a mounted WIM directory, or a mounted VHDX volume) and register the
# W32Time VMIC provider.
#
# Nothing here touches a running VM, DISM or a disk image: the caller hands us a mount
# point.  All paths derive from $PSScriptRoot, so the project may live anywhere.
#
# Exit codes: 0 = applied and verified, 2 = assertion/verification failure,
#             3 = preflight/environment failure, 4 = DryRun finished, 1 = unexpected error.
#
# Registry writes go through the plain .NET API first; only when the hive refuses
# (UnauthorizedAccessException) do we re-open the key with REG_OPTION_BACKUP_RESTORE via
# scripts\regpriv.cs + scripts\regcopy.ps1 (the phase16 mechanism), and the report records
# which items needed that path.  See README.md for the operational recipe.

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$MountDir,

    # Default: <MountDir>\Windows\System32\config\SYSTEM / SOFTWARE.
    [string]$SystemHive,
    [string]$SoftwareHive,

    # Overlay-shaped payload (Windows\System32\...).  Default: work\assets\stageB\payload
    [string]$PayloadDir,

    # Default: work\stageb\backup_<timestamp>
    [string]$BackupDir,

    # Default: work\assets\stageB\manifest.pending.json
    [string]$Manifest,

    # Optional donor SYSTEM hive (loaded read-only in spirit) for an authoritative
    # whole-key copy.  Without it the manifest's value templates are used.
    [string]$DonorSystemHive,

    # Optional directory holding donor .cat files; used to find which catalog covers
    # icsvc.dll / vmictimeprovider.dll when the image's CatRoot does not already cover them.
    [string]$DonorCatRoot,

    # Subset of the five services (CHECKLIST section F asks for incremental rollout).
    [string[]]$Services,

    [switch]$SkipTimeProvider,
    [switch]$SkipFileCopy,
    [switch]$SkipRegistry,
    [switch]$DryRun,

    # Write the measured payload hashes back into the manifest (first run pinning).
    [switch]$PinManifest,

    # Create the empty Svchost\ICService subkey the 1909 donor carries.
    [switch]$CreateGroupSubkey,

    # Missing catalog for a user-mode DLL is a warning by default (user-mode images are not
    # subject to boot-time CI); -RequireCats turns it into a failure.
    [switch]$RequireCats,

    [string]$SystemDrive = 'C:',
    [string]$HivePrefix = 'IS_STAGEB',
    [string]$ReportPath,
    [switch]$SelfTest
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
foreach ($s in $Services) {
    if ($AllServices -notcontains $s) {
        Write-Host ("unknown service '{0}'; valid: {1}" -f $s, ($AllServices -join ', '))
        exit 3
    }
}

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
if (-not $Manifest) { $Manifest = Join-Path $RepoRoot 'work\assets\stageB\manifest.pending.json' }
if (-not $PayloadDir) { $PayloadDir = Join-Path $RepoRoot 'work\assets\stageB\payload' }
if (-not $BackupDir) { $BackupDir = Join-Path $RepoRoot ('work\stageb\backup_' + $stamp) }
if (-not $ReportPath) { $ReportPath = Join-Path $BackupDir 'apply_report.json' }
if (-not $SystemHive) { $SystemHive = Join-VolumePath $MountDir 'Windows\System32\config\SYSTEM' }
if (-not $SoftwareHive) { $SoftwareHive = Join-VolumePath $MountDir 'Windows\System32\config\SOFTWARE' }

# -SelfTest must not leave a backup dir behind in the repo.
if ($SelfTest) {
    if (-not $PSBoundParameters.ContainsKey('BackupDir')) { $BackupDir = Join-Path $env:TEMP ('stageb_selftest_' + $stamp) }
    if (-not $PSBoundParameters.ContainsKey('ReportPath')) { $ReportPath = Join-Path $BackupDir 'apply_report.json' }
}

$report = [ordered]@{
    tool = 'apply_stageb.ps1'
    schema = 'isomaker.stageb.apply/1'
    started = (Get-Date).ToString('o')
    mode = $(if ($DryRun) { 'dryrun' } else { 'apply' })
    inputs = [ordered]@{
        mount_dir = $MountDir; system_hive = $SystemHive; software_hive = $SoftwareHive
        payload_dir = $PayloadDir; backup_dir = $BackupDir; manifest = $Manifest
        donor_system_hive = $DonorSystemHive; donor_cat_root = $DonorCatRoot
        services = @($Services); skip_file_copy = [bool]$SkipFileCopy
        skip_registry = [bool]$SkipRegistry; create_group_subkey = [bool]$CreateGroupSubkey
        system_drive = $SystemDrive; hive_prefix = $HivePrefix
    }
    preflight = [ordered]@{ ok = $false; checks = @() }
    files = @()
    catalogs = @()
    registry = [ordered]@{ control_set = $null; services = @(); svchost = @(); time_provider = $null }
    assertions = @()
    backup = $null
    verdict = [ordered]@{ status = 'PENDING'; reason_codes = @() }
}

$reason = New-Object System.Collections.Generic.List[string]
function Add-Reason([string]$Code) { if (-not $reason.Contains($Code)) { [void]$reason.Add($Code) } }
$logger = New-Logger -Path (Join-Path (Split-Path -Parent $ReportPath) 'apply_stageb.log')

# A loaded hive that never gets unloaded blocks every later run (and the deploy agent's
# next mount), so any terminating error funnels through here.
trap {
    $msg = $_.Exception.Message
    try { Write-Log $logger ("unhandled error: {0}`n{1}" -f $msg, $_.InvocationInfo.PositionMessage) 'FAIL' } catch { Write-Host $msg }
    try { if (Get-Command Unload-AllHives -ErrorAction SilentlyContinue) { Unload-AllHives } } catch { }
    try {
        if ($report) { $report.verdict.status = 'FAIL'; Add-Reason 'UNHANDLED_ERROR'; Save-Report }
    } catch { }
    exit 1
}

function Save-Report {
    $report.finished = (Get-Date).ToString('o')
    $report.verdict.reason_codes = @($reason)
    $dir = Split-Path -Parent $ReportPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    try {
        $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ReportPath -Encoding UTF8
        Write-Log $logger ("report: {0}" -f $ReportPath) 'OK'
    } catch {
        Write-Log $logger ("could not write report {0}: {1}" -f $ReportPath, $_.Exception.Message) 'WARN'
    }
}

function Fail-Preflight([string]$Message) {
    Write-Log $logger $Message 'FAIL'
    $report.preflight.checks += [ordered]@{ check = 'preflight'; ok = $false; detail = $Message }
    $report.verdict.status = 'FAIL'
    Add-Reason 'PREFLIGHT_FAILED'
    Save-Report
    exit 3
}

# ---------------------------------------------------------------- self test

function Invoke-SelfTest {
    $results = New-Object System.Collections.Generic.List[object]
    function T([string]$name, [bool]$ok, [string]$detail) {
        $results.Add([ordered]@{ test = $name; ok = $ok; detail = $detail }) | Out-Null
    }

    $m = Merge-MemberList -Existing @('a', 'B', 'c') -Add @('b', 'd', 'A')
    T 'merge_dedupe_case_insensitive' (($m -join ',') -eq 'a,B,c,d') ('result=' + ($m -join ','))

    $m2 = Merge-MemberList -Existing $null -Add @('x', '', 'x ')
    T 'merge_skips_empty' (($m2 -join ',') -eq 'x') ('result=' + ($m2 -join ','))

    $g1 = Get-ImagePathGroup '%systemroot%\system32\svchost.exe -k ICService -p'
    $g2 = Get-ImagePathGroup 'C:\Windows\system32\svchost.exe -k LocalSystemNetworkRestricted -p'
    $g3 = Get-ImagePathGroup 'svchost.exe -k "netsvcs"'
    $g4 = Get-ImagePathGroup 'C:\Windows\System32\svchost.exe'
    T 'imagepath_group_parse' (($g1 -eq 'ICService') -and ($g2 -eq 'LocalSystemNetworkRestricted') -and ($g3 -eq 'netsvcs') -and ($null -eq $g4)) (
        "g1=$g1 g2=$g2 g3=$g3 g4=$g4")

    $p1 = Resolve-DllValuePath '%SystemRoot%\System32\icsvc.dll'
    $p2 = Resolve-DllValuePath 'vmictimeprovider.dll'
    $p3 = Resolve-DllValuePath 'C:\Windows\System32\icsvc.dll'
    T 'dll_value_resolution' (($p1 -eq 'Windows\System32\icsvc.dll') -and ($p2 -eq 'Windows\System32\vmictimeprovider.dll') -and ($p3 -eq 'Windows\System32\icsvc.dll')) (
        "p1=$p1 p2=$p2 p3=$p3")

    # Live registry round-trip of the exact writer used in production, on HKCU (no admin).
    $scratch = 'Software\IsoMakerStageBSelfTest'
    try {
        $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($scratch, $true)
        try {
            $written = Set-RegMultiSz -Key $k -Name 'Group' -Members @('one', 'two', 'ONE', '')
            $back = Get-RegMultiSz -Key $k -Name 'Group'
            $kind = Get-RegValueKind -Key $k -Name 'Group'
            Set-RegDword -Key $k -Name 'Num' -Value 32
            Set-RegBinaryHex -Key $k -Name 'Blob' -Hex '10 0E 00 00'
            $num = Get-RegValueRaw -Key $k -Name 'Num'
            $blob = Get-RegValueRaw -Key $k -Name 'Blob'
            T 'multisz_roundtrip' ((($back -join ',') -eq 'one,two') -and ($kind -eq 'MultiString')) (
                'back=' + ($back -join ',') + " kind=$kind")
            T 'dword_roundtrip' ([int]$num -eq 32) ("Num=$num")
            T 'binary_roundtrip' (($blob.Length -eq 4) -and ($blob[0] -eq 0x10) -and ($blob[1] -eq 0x0E)) (
                'Blob=' + (($blob | ForEach-Object { $_.ToString('x2') }) -join ' '))
        } finally { $k.Close() }
    } catch {
        T 'multisz_roundtrip' $false $_.Exception.Message
    } finally {
        try { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($scratch, $false) } catch { }
    }

    # Manifest must parse and carry the sections the script consumes.
    try {
        $mf = Get-Content -LiteralPath $Manifest -Raw -Encoding UTF8 | ConvertFrom-Json
        $need = @('files', 'services', 'svchost', 'time_provider', 'catroot_dir')
        $miss = @()
        foreach ($n in $need) { if (-not ($mf.PSObject.Properties.Name -contains $n)) { $miss += $n } }
        T 'manifest_schema' ($miss.Count -eq 0) ('file=' + $Manifest + ' missing=' + ($miss -join ','))
        $svcCount = @($mf.services).Count
        T 'manifest_has_5_services' ($svcCount -eq 5) ("services=$svcCount")
    } catch {
        T 'manifest_schema' $false $_.Exception.Message
    }

    # Authenticode digest helper: shape check on a real signed binary of this machine.
    $probe = Join-Path $env:SystemRoot 'System32\notepad.exe'
    if (Test-Path -LiteralPath $probe) {
        $d = Get-AuthenticodeSha256 -Path $probe
        T 'authenticode_digest_shape' ($d -match '^[0-9a-f]{64}$') ("sha256=$d")
        $cat = Find-CoveringCat -DigestHex $d -CatPaths (Get-ChildItem (Join-Path $env:SystemRoot 'System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}') -Filter *.cat -ErrorAction SilentlyContinue | Select-Object -First 400 | ForEach-Object { $_.FullName })
        T 'cat_coverage_search_runs' ($true) ("cover=" + $(if ($cat) { Split-Path $cat -Leaf } else { '(none in first 400)' }))
    }

    $bad = @($results | Where-Object { -not $_.ok })
    foreach ($r in $results) {
        $lvl = 'OK'; if (-not $r.ok) { $lvl = 'FAIL' }
        Write-Host ('  [{0}] {1,-32} {2}' -f $lvl, $r.test, $r.detail)
    }
    Write-Host ''
    Write-Host ('SelfTest: {0}/{1} passed' -f ($results.Count - $bad.Count), $results.Count)
    if ($bad.Count -gt 0) { exit 2 }
    exit 0
}

if ($SelfTest) { Invoke-SelfTest }

# ---------------------------------------------------------------- preflight

$volume = $MountDir.TrimEnd('\')
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

function Add-PreflightCheck([string]$Name, [bool]$Ok, [string]$Detail) {
    $report.preflight.checks += [ordered]@{ check = $Name; ok = $Ok; detail = $Detail }
    $lvl = 'OK'; if (-not $Ok) { $lvl = 'FAIL' }
    Write-Log $logger ("preflight {0,-28} {1} {2}" -f $Name, $lvl, $Detail) $lvl
    return $Ok
}

Write-Log $logger ("=== apply_stageb {0} mount={1} dryrun={2}" -f $stamp, $volume, [bool]$DryRun) 'INFO'

if (-not (Test-Path -LiteralPath $volume)) { Fail-Preflight "mount point does not exist: $volume" }
if (-not $DryRun -and -not $isAdmin) {
    Fail-Preflight 'not elevated: reg load/reg unload need SeRestorePrivilege. Hand this off to the elevated deploy session (scripts\run_elevated.py pattern) or use -DryRun for the plan.'
}
if ($isAdmin) { Add-PreflightCheck 'elevated' $true 'administrator token' | Out-Null }
else { Add-PreflightCheck 'elevated' $true 'not elevated, DryRun only' | Out-Null }

$sysHiveCheck = Test-HiveFile $SystemHive
$swHiveCheck = Test-HiveFile $SoftwareHive
Add-PreflightCheck 'system_hive' $sysHiveCheck.ok ("$SystemHive " + $sysHiveCheck.reason) | Out-Null
Add-PreflightCheck 'software_hive' $swHiveCheck.ok ("$SoftwareHive " + $swHiveCheck.reason) | Out-Null
if (-not $sysHiveCheck.ok -or -not $swHiveCheck.ok) {
    Fail-Preflight 'image hives are not readable REGF files; is the image still mounted (and not held by another agent)?'
}

# Refuse to operate on the running OS by accident.
$liveConfig = Join-Path $env:SystemRoot 'System32\config'
try {
    $liveSys = [IO.Path]::GetFullPath((Join-Path $liveConfig 'SYSTEM'))
    $targetSys = [IO.Path]::GetFullPath($SystemHive)
    if ($liveSys -ieq $targetSys) { Fail-Preflight "refusing to modify the live OS hive ($targetSys)" }
} catch { }

if (-not (Test-Path -LiteralPath (Join-VolumePath $volume 'Windows\System32'))) {
    Fail-Preflight ("mount point has no Windows\System32: {0}" -f (Join-VolumePath $volume 'Windows\System32'))
}

$kernel = Join-VolumePath $volume 'Windows\System32\ntoskrnl.exe'
$kvi = Get-FileIdentity $kernel
if ($kvi.exists) { Add-PreflightCheck 'image_kernel' $true ("ntoskrnl " + $kvi.file_version) | Out-Null }
elseif ($DryRun) { Write-Log $logger 'preflight image_kernel: ntoskrnl not readable (dryrun/partial mount; not fatal)' 'INFO' }
else { Fail-Preflight ("no Windows\System32\ntoskrnl.exe under {0}: this is not a Windows volume" -f $volume) }

# Control-set label used by DryRun plan lines when the hive is not read live.
$ctlHint = 'ControlSet001'
$preCtl = [string]$mf.precheck.control_set.observed_in_lite
if ($preCtl -match 'ControlSet\d{3}') { $ctlHint = $Matches[0] }

$report.preflight.ok = $true
Add-Reason 'PREFLIGHT_OK'

# ---------------------------------------------------------------- manifest

if (-not (Test-Path -LiteralPath $Manifest)) { Fail-Preflight "manifest missing: $Manifest" }
$mf = Get-Content -LiteralPath $Manifest -Raw -Encoding UTF8 | ConvertFrom-Json
$mfChanged = $false

# ---------------------------------------------------------------- files

$catRootRel = [string]$mf.catroot_dir
if (-not $catRootRel) { $catRootRel = 'Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}' }
$catRootDir = Join-VolumePath $volume $catRootRel

$fileRows = New-Object System.Collections.Generic.List[object]
$fileFailure = $false

function Copy-IntoImage([string]$src, [string]$dst, [string]$rel) {
    $row = [ordered]@{ rel = $rel; ok = $false; error = $null; acl_unlocked = $false }
    if (Test-Path -LiteralPath $dst) {
        try {
            $it = Get-Item -LiteralPath $dst -Force
            if ($it.IsReadOnly) { $it.IsReadOnly = $false }
        } catch { }
    }
    $dir = Split-Path -Parent $dst
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    try {
        [IO.File]::Copy($src, $dst, $true)
        $row.ok = $true
        return $row
    } catch { $first = $_.Exception.Message }
    # ACL-protected system files: unlock, copy, restore.
    $sddl = $null
    try { $sddl = (Get-Acl -LiteralPath $dst).Sddl } catch { }
    & takeown.exe /f $dst 2>$null | Out-Null
    & icacls.exe $dst /grant '*S-1-5-32-544:F' 2>$null | Out-Null
    try {
        $it = Get-Item -LiteralPath $dst -Force
        if ($it.IsReadOnly) { $it.IsReadOnly = $false }
    } catch { }
    try {
        [IO.File]::Copy($src, $dst, $true)
        $row.ok = $true
        $row.acl_unlocked = $true
        if ($sddl) { try { $fs = New-Object System.Security.AccessControl.FileSecurity; $fs.SetSecurityDescriptorSddlForm($sddl); Set-Acl -LiteralPath $dst -AclObject $fs } catch { } }
    } catch { $row.error = $_.Exception.Message; $row.first_error = $first }
    return $row
}

foreach ($f in @($mf.files)) {
    if (-not $f) { continue }
    if (-not $f.required) { continue }
    $rel = [string]$f.rel
    $payloadRel = [string]$f.payload_rel
    if (-not $payloadRel) { $payloadRel = $rel }
    $target = Join-VolumePath $volume $rel
    $payload = Join-VolumePath $PayloadDir $payloadRel
    $pinned = [string]$f.sha256
    $row = [ordered]@{
        id = $f.id; rel = $rel; target = $target; payload = $payload
        pinned_sha256 = $(if ($pinned) { $pinned } else { $null })
        state = 'unknown'; action = 'none'; ok = $false
        sha256_before = $null; sha256_after = $null; file_version = $null; note = $null
    }

    $curId = Get-FileIdentity $target
    if ($curId.exists) { $row.sha256_before = $curId.sha256 }
    $payId = Get-FileIdentity $payload

    if ($pinned -and $payId.exists -and $payId.sha256 -ne $pinned) {
        $row.state = 'payload_hash_mismatch'; $row.ok = $false
        $row.note = ("payload sha256 {0} != manifest {1}" -f $payId.sha256, $pinned)
        $fileFailure = $true
        $fileRows.Add($row) | Out-Null
        Write-Log $logger ("file {0}: {1}" -f $rel, $row.note) 'FAIL'
        continue
    }
    if (-not $pinned -and $payId.exists -and $PinManifest) {
        $f.sha256 = $payId.sha256
        $f.size = $payId.size
        $f.version = $payId.file_version
        $f | Add-Member -NotePropertyName pinned_at -NotePropertyValue ((Get-Date).ToString('o')) -Force
        $mfChanged = $true
        Write-Log $logger ("file {0}: pinned payload sha256={1}" -f $rel, $payId.sha256) 'OK'
    }

    if ($curId.exists -and $pinned -and $curId.sha256 -eq $pinned) {
        $row.state = 'present_identical'; $row.action = 'none'; $row.ok = $true
        $row.sha256_after = $curId.sha256; $row.file_version = $curId.file_version
        $fileRows.Add($row) | Out-Null
        Write-Log $logger ("file {0}: already identical ({1})" -f $rel, $curId.file_version) 'OK'
        continue
    }
    if ($curId.exists -and -not $pinned) {
        $row.state = 'present_unpinned'; $row.action = 'none'; $row.ok = $true
        $row.sha256_after = $curId.sha256; $row.file_version = $curId.file_version
        $row.note = 'present but manifest has no pinned hash; provenance unverified'
        $fileRows.Add($row) | Out-Null
        Write-Log $logger ("file {0}: present (unpinned, {1})" -f $rel, $curId.file_version) 'WARN'
        continue
    }
    if ($curId.exists -and $pinned -and $curId.sha256 -ne $pinned) {
        $row.state = 'present_conflict'; $row.ok = $false
        $row.note = ("image already has sha256 {0}, manifest expects {1}" -f $curId.sha256, $pinned)
        $fileFailure = $true
        $fileRows.Add($row) | Out-Null
        Write-Log $logger ("file {0}: {1}" -f $rel, $row.note) 'FAIL'
        continue
    }

    # absent in image
    if ($SkipFileCopy) {
        $row.state = 'absent_skip_copy'; $row.ok = $false; $row.note = '-SkipFileCopy given'
        $fileFailure = $true
        $fileRows.Add($row) | Out-Null
        Write-Log $logger ("file {0}: absent, copy skipped" -f $rel) 'FAIL'
        continue
    }
    if (-not $payId.exists) {
        $row.state = 'absent_no_payload'; $row.ok = $false
        $row.note = ("payload missing: {0}" -f $payload)
        $fileFailure = $true
        $fileRows.Add($row) | Out-Null
        Write-Log $logger ("file {0}: absent and payload missing ({1})" -f $rel, $payload) 'FAIL'
        continue
    }
    if ($DryRun) {
        $row.state = 'would_copy'; $row.action = 'copy'; $row.ok = $true
        $row.sha256_after = $payId.sha256; $row.file_version = $payId.file_version
        $fileRows.Add($row) | Out-Null
        $ver = ''
        if ($payId.file_version) { $ver = ' ' + $payId.file_version }
        Write-Log $logger ("file {0}: would copy {1} bytes{2}" -f $rel, $payId.size, $ver) 'PLAN'
        continue
    }

    $cp = Copy-IntoImage -src $payload -dst $target -rel $rel
    if (-not $cp.ok) {
        $row.state = 'copy_failed'; $row.ok = $false; $row.note = $cp.error
        $fileFailure = $true
        $fileRows.Add($row) | Out-Null
        Write-Log $logger ("file {0}: copy failed {1}" -f $rel, $cp.error) 'FAIL'
        continue
    }
    $newId = Get-FileIdentity $target
    $row.action = 'copy'; $row.sha256_after = $newId.sha256; $row.file_version = $newId.file_version
    if (-not $pinned -or $newId.sha256 -eq $pinned) {
        $row.state = 'copied_verified'; $row.ok = $true
        Write-Log $logger ("file {0}: copied, read-back sha256 ok ({1})" -f $rel, $newId.file_version) 'OK'
    } else {
        $row.state = 'copied_hash_mismatch'; $row.ok = $false
        $row.note = ("read-back {0} != manifest {1}" -f $newId.sha256, $pinned)
        $fileFailure = $true
        Write-Log $logger ("file {0}: {1}" -f $rel, $row.note) 'FAIL'
    }
    $fileRows.Add($row) | Out-Null
}

# Hard dependency: icsvc.dll links against vmbuspipe.dll (Stage A installed it via wvmbus.inf).
$hardDep = 'Windows\System32\vmbuspipe.dll'
if ($mf.hard_dependency -and $mf.hard_dependency.rel) { $hardDep = [string]$mf.hard_dependency.rel }
$depId = Get-FileIdentity (Join-VolumePath $volume $hardDep)
$report['hard_dependency'] = [ordered]@{ rel = $hardDep; exists = $depId.exists; sha256 = $depId.sha256; file_version = $depId.file_version }
if (-not $depId.exists) {
    Write-Log $logger ("hard dependency missing: {0} (icsvc.dll will fail to load)" -f $hardDep) 'FAIL'
    Add-Reason 'HARDDEP_MISSING'
    $fileFailure = $true
} else {
    Write-Log $logger ("hard dependency {0}: present {1}" -f $hardDep, $depId.file_version) 'OK'
}
$report.files = $fileRows.ToArray()
if ($fileFailure) { Add-Reason 'FILES_FAILED' } elseif (@($fileRows | Where-Object { $_.action -eq 'copy' }).Count -gt 0) { Add-Reason 'FILES_COPIED' } else { Add-Reason 'FILES_OK' }

# ---------------------------------------------------------------- catalogs

$catRows = New-Object System.Collections.Generic.List[object]
$catsAdded = New-Object System.Collections.Generic.List[object]
if (-not (Test-Path -LiteralPath $catRootDir)) {
    Write-Log $logger ("CatRoot absent in image: {0}" -f $catRootDir) 'WARN'
    Add-Reason 'CATROOT_ABSENT'
} else {
    $imageCats = @(Get-ChildItem -LiteralPath $catRootDir -Filter *.cat -File -ErrorAction SilentlyContinue)
    Write-Log $logger ("image CatRoot: {0} catalogs" -f $imageCats.Count) 'INFO'
    $catNames = @{}
    foreach ($c in $imageCats) { $catNames[$c.Name.ToLower()] = $c.FullName }

    # Explicitly named catalogs from the manifest must be present.
    foreach ($c in @($mf.catalogs)) {
        if (-not $c -or -not $c.name) { continue }
        $nm = [string]$c.name
        $exists = $catNames.ContainsKey($nm.ToLower())
        $catRows.Add([ordered]@{ name = $nm; state = $(if ($exists) { 'present' } else { 'missing' }); source = 'manifest'; cover = ($c.covers -join ',') }) | Out-Null
        if ($exists) { Write-Log $logger ("cat {0}: present" -f $nm) 'OK' }
        else {
            Write-Log $logger ("cat {0}: missing from image CatRoot" -f $nm) 'WARN'
            Add-Reason 'CAT_MISSING'
            if ($RequireCats) { $fileFailure = $true }
        }
    }

    # Auto coverage check for the user-mode DLLs: does any cat already in the image carry
    # their Authenticode digest?  Otherwise look for a covering cat in -DonorCatRoot.
    $probeTargets = @(@($mf.files) | Where-Object { $_ -and $_.required } | ForEach-Object { [string]$_.rel })
    $donorCats = @()
    if ($DonorCatRoot -and (Test-Path -LiteralPath $DonorCatRoot)) {
        $donorCats = @(Get-ChildItem -LiteralPath $DonorCatRoot -Filter *.cat -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        Write-Log $logger ("donor CatRoot candidates: {0}" -f $donorCats.Count) 'INFO'
    }
    foreach ($rel in $probeTargets) {
        $p = Join-VolumePath $volume $rel
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $digest = $null
        try { $digest = Get-AuthenticodeSha256 -Path $p } catch { }
        if (-not $digest) { continue }
        $cover = Find-CoveringCat -DigestHex $digest -CatPaths @($imageCats | ForEach-Object { $_.FullName })
        if ($cover) {
            $catRows.Add([ordered]@{ name = (Split-Path $cover -Leaf); state = 'covers'; source = 'image'; cover = $rel }) | Out-Null
            Write-Log $logger ("catalog coverage {0} <- {1} (already in image)" -f $rel, (Split-Path $cover -Leaf)) 'OK'
            Add-Reason 'CAT_PRESENT'
            continue
        }
        if ($donorCats.Count -gt 0) {
            $donorCover = Find-CoveringCat -DigestHex $digest -CatPaths $donorCats
            if ($donorCover) {
                $nm = Split-Path $donorCover -Leaf
                if ($DryRun) {
                    $catRows.Add([ordered]@{ name = $nm; state = 'would_add'; source = 'donor'; cover = $rel }) | Out-Null
                    Write-Log $logger ("catalog {0} would be added for {1}" -f $nm, $rel) 'PLAN'
                } else {
                    $dst = Join-Path $catRootDir $nm
                    try {
                        [IO.File]::Copy($donorCover, $dst, $true)
                        $okCat = (Get-Sha256 $dst) -eq (Get-Sha256 $donorCover)
                        $catRows.Add([ordered]@{ name = $nm; state = $(if ($okCat) { 'added' } else { 'add_failed' }); source = 'donor'; cover = $rel }) | Out-Null
                        Write-Log $logger ("catalog {0} added for {1} (read-back {2})" -f $nm, $rel, $okCat) $(if ($okCat) { 'OK' } else { 'FAIL' })
                        if ($okCat) { Add-Reason 'CAT_ADDED'; $catsAdded.Add([ordered]@{ target = $dst; name = $nm; sha256 = (Get-Sha256 $dst) }) | Out-Null }
                        else { Add-Reason 'CAT_ADD_FAILED' }
                    } catch {
                        $catRows.Add([ordered]@{ name = $nm; state = 'add_error'; source = 'donor'; cover = $rel; error = $_.Exception.Message }) | Out-Null
                        Write-Log $logger ("catalog {0} copy failed: {1}" -f $nm, $_.Exception.Message) 'FAIL'
                        Add-Reason 'CAT_ADD_FAILED'
                    }
                }
                continue
            }
        }
        $catRows.Add([ordered]@{ name = $null; state = 'no_coverage'; source = 'none'; cover = $rel }) | Out-Null
        Write-Log $logger ("no covering catalog found for {0}: pass -DonorCatRoot or pin manifest.catalogs (user-mode DLL, not fatal by default)" -f $rel) 'WARN'
        Add-Reason 'CAT_NO_COVERAGE'
        if ($RequireCats) { $fileFailure = $true }
    }

    # A payload may ship catalogs itself (overlay shape: payload\CatRoot\*.cat).
    $payCatDir = Join-Path $PayloadDir 'CatRoot'
    if ((Test-Path -LiteralPath $payCatDir) -and -not $SkipFileCopy) {
        foreach ($pc in @(Get-ChildItem -LiteralPath $payCatDir -Filter *.cat -File -ErrorAction SilentlyContinue)) {
            $dst = Join-Path $catRootDir $pc.Name
            if ((Get-Sha256 $dst) -eq (Get-Sha256 $pc.FullName)) {
                $catRows.Add([ordered]@{ name = $pc.Name; state = 'present'; source = 'payload'; cover = $null }) | Out-Null
                continue
            }
            if ($DryRun) {
                $catRows.Add([ordered]@{ name = $pc.Name; state = 'would_add'; source = 'payload'; cover = $null }) | Out-Null
                continue
            }
            try {
                [IO.File]::Copy($pc.FullName, $dst, $true)
                $okCat = (Get-Sha256 $dst) -eq (Get-Sha256 $pc.FullName)
                $catRows.Add([ordered]@{ name = $pc.Name; state = $(if ($okCat) { 'added' } else { 'add_failed' }); source = 'payload'; cover = $null }) | Out-Null
                if ($okCat) { Add-Reason 'CAT_ADDED'; $catsAdded.Add([ordered]@{ target = $dst; name = $pc.Name; sha256 = (Get-Sha256 $dst) }) | Out-Null }
            } catch {
                $catRows.Add([ordered]@{ name = $pc.Name; state = 'add_error'; source = 'payload'; error = $_.Exception.Message }) | Out-Null
                Add-Reason 'CAT_ADD_FAILED'
            }
        }
    }
}
$report.catalogs = $catRows.ToArray()

# ---------------------------------------------------------------- registry

$sysRoot = 'HKLM\' + $HivePrefix + '_SYS'
$swRoot = 'HKLM\' + $HivePrefix + '_SW'
$donorRoot = 'HKLM\' + $HivePrefix + '_DON'
$loaded = New-Object System.Collections.Generic.List[string]
$ctl = $null

function Load-HiveFile([string]$fullPath, [string]$loadTarget) {
    if (Test-Path -LiteralPath ('Registry::HKEY_LOCAL_MACHINE\' + (Get-RegRelativePath $loadTarget))) {
        Write-Log $logger ("stale hive already loaded at {0}; unloading first" -f $loadTarget) 'WARN'
        & reg.exe unload $loadTarget 2>$null | Out-Null
    }
    $r = Invoke-RegExe -Arguments @('load', $loadTarget, $fullPath) -What "load $loadTarget"
    if ($r.rc -ne 0) {
        Write-Log $logger ("reg load {0} <- {1} failed rc={2}: {3}" -f $loadTarget, $fullPath, $r.rc, $r.output) 'FAIL'
        return $false
    }
    return $true
}

function Unload-AllHives {
    foreach ($h in @($loaded)) {
        [gc]::Collect(); [gc]::WaitForPendingFinalizers()
        $r = Invoke-RegExe -Arguments @('unload', $h) -What "unload $h"
        if ($r.rc -ne 0) {
            Start-Sleep -Milliseconds 400
            [gc]::Collect()
            $r = Invoke-RegExe -Arguments @('unload', $h) -What "unload $h retry"
        }
        if ($r.rc -eq 0) { Write-Log $logger ("hive unloaded: {0}" -f $h) 'OK' }
        else { Write-Log $logger ("reg unload {0} failed rc={1}: {2}" -f $h, $r.rc, $r.output) 'FAIL'; Add-Reason 'HIVE_UNLOAD_FAILED' }
    }
    $loaded.Clear()
}

function Test-ServiceSelected([string]$name) { return (@($Services) -contains $name) }

function Set-ManifestValues {
    param($Key, $Values)
    $written = New-Object System.Collections.Generic.List[string]
    foreach ($p in (Get-SpecPairs -Object $Values)) {
        $vn = [string]$p.Name
        $spec = $p.Value
        $t = ([string]$spec.type).ToLower()
        $d = $spec.data
        switch ($t) {
            'dword' { Set-RegDword -Key $Key -Name $vn -Value ([int]$d); $written.Add("$vn=dword:$d") | Out-Null }
            'sz' { Set-RegString -Key $Key -Name $vn -Value ([string]$d) -Expand $false; $written.Add("$vn=sz") | Out-Null }
            'expand_sz' { Set-RegString -Key $Key -Name $vn -Value ([string]$d) -Expand $true; $written.Add("$vn=expand") | Out-Null }
            'multi_sz' { Set-RegMultiSz -Key $Key -Name $vn -Members @($d) | Out-Null; $written.Add("$vn=multi:" + (@($d) -join '|')) | Out-Null }
            'binary' { Set-RegBinaryHex -Key $Key -Name $vn -Hex ([string]$d); $written.Add("$vn=binary") | Out-Null }
            default { Write-Log $logger ("unsupported value type '{0}' for {1}" -f $t, $vn) 'WARN' }
        }
    }
    return $written
}

function New-ServiceKeyFromTemplate {
    param([string]$ServiceName, $Tpl, [string]$ServicesRootPath, [string]$DonorCtlPath)
    $target = ('{0}\{1}' -f $ServicesRootPath, $ServiceName)
    $out = [ordered]@{ name = $ServiceName; source = 'template'; ok = $false; wrote = @(); error = $null }

    $rm = Remove-RegTree -FullPath $target -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    if (-not $rm.ok) { $out.error = "could not remove existing key: $($rm.error)"; return $out }

    $usedPriv = $false
    $k = Open-RegKeyRW -FullPath $target -Create -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 -UsedPriv ([ref]$usedPriv)
    if (-not $k) { $out.error = 'could not create key'; return $out }
    try {
        $w = Set-ManifestValues -Key $k -Values $Tpl.values
        $out.wrote += @($w)
        if ($Tpl.parameters) {
            $p = $k.CreateSubKey('Parameters', $true)
            try { $out.wrote += @(Set-ManifestValues -Key $p -Values $Tpl.parameters) } finally { $p.Close() }
        }
        if ($Tpl.triggers) {
            $ti = $k.CreateSubKey('TriggerInfo', $true)
            try {
                foreach ($tp in $Tpl.triggers.PSObject.Properties) {
                    $sub = $ti.CreateSubKey($tp.Name, $true)
                    try { $out.wrote += @(Set-ManifestValues -Key $sub -Values $tp.Value) } finally { $sub.Close() }
                }
            } finally { $ti.Close() }
        }
    } catch {
        $out.error = $_.Exception.Message
    } finally { $k.Close() }
    $out.ok = (-not $out.error)
    $out.used_privileged_write = $usedPriv
    return $out
}

function Copy-ServiceKeyFromDonor {
    param([string]$ServiceName, [string]$ServicesRootPath, [string]$DonorCtlPath)
    $src = ('{0}\{1}' -f $DonorCtlPath, $ServiceName)
    $dst = ('{0}\{1}' -f $ServicesRootPath, $ServiceName)
    $out = [ordered]@{ name = $ServiceName; source = 'donor'; ok = $false; error = $null; used_privileged_write = $false }

    $srcKey = Open-RegKeyRO -FullPath $src -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    if (-not $srcKey) { $out.error = "donor key absent: $src"; return $out }
    $srcKey.Close()

    $rm = Remove-RegTree -FullPath $dst -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    if (-not $rm.ok) { $out.error = "could not remove existing key: $($rm.error)"; return $out }

    $r = Invoke-RegExe -Arguments @('copy', $src, $dst, '/s', '/f') -What "reg copy $ServiceName"
    if ($r.rc -ne 0) {
        Write-Log $logger ("reg copy {0} refused (rc={1}, {2}); retrying in-process with backup semantics" -f $ServiceName, $r.rc, $r.output) 'WARN'
        try {
            Enable-RegPriv -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 | Out-Null
            CopyTree $src $dst
            $out.used_privileged_write = $true
            $out.ok = $true
        } catch {
            $out.error = $_.Exception.Message
            return $out
        }
    } else { $out.ok = $true }
    return $out
}

function Remove-KeyIfPresent([string]$Path, [string]$What) {
    $k = Open-RegKeyRO -FullPath $Path -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    $existed = [bool]$k
    if ($k) { $k.Close() }
    if (-not $existed) { return [ordered]@{ existed = $false; removed = $false } }
    if ($DryRun) { Write-Log $logger ("would delete {0}" -f $Path) 'PLAN'; return [ordered]@{ existed = $true; removed = $false } }
    $rm = Remove-RegTree -FullPath $Path -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    if ($rm.ok) { Write-Log $logger ("deleted {0} ({1})" -f $Path, $What) 'OK' }
    else { Write-Log $logger ("delete {0} failed: {1}" -f $Path, $rm.error) 'FAIL' }
    return [ordered]@{ existed = $true; removed = $rm.ok; error = $rm.error }
}

$svcRows = New-Object System.Collections.Generic.List[object]
$svchostRows = New-Object System.Collections.Generic.List[object]
$timeProviderRow = $null
$assertRows = New-Object System.Collections.Generic.List[object]
$assertFailed = $false

$needRegistry = (-not $SkipRegistry)
if ($needRegistry) {
    if (-not $DryRun) {
        if (-not (Test-Path -LiteralPath $BackupDir)) { New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null }
        New-Item -ItemType Directory -Path (Join-Path $BackupDir 'registry') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $BackupDir 'files') -Force | Out-Null
    }
    $sysShaBefore = Get-Sha256 $SystemHive
    $swShaBefore = Get-Sha256 $SoftwareHive

    $loadedOk = $true
    if (-not $DryRun) {
        $loadedOk = Load-HiveFile -fullPath $SystemHive -loadTarget $sysRoot
        if ($loadedOk) { [void]$loaded.Add($sysRoot) }
        if ($loadedOk) {
            $loadedOk = Load-HiveFile -fullPath $SoftwareHive -loadTarget $swRoot
            if ($loadedOk) { [void]$loaded.Add($swRoot) }
        }
        if ($loadedOk -and $DonorSystemHive) {
            if (Test-Path -LiteralPath $DonorSystemHive) {
                $donorOk = Load-HiveFile -fullPath $DonorSystemHive -loadTarget $donorRoot
                if ($donorOk) { [void]$loaded.Add($donorRoot) } else { Write-Log $logger 'donor hive could not be loaded; using manifest templates' 'WARN' }
            } else {
                Write-Log $logger ("donor SYSTEM hive not found: {0}" -f $DonorSystemHive) 'WARN'
            }
        }
        if (-not $loadedOk) {
            Unload-AllHives
            Fail-Preflight 'reg load failed (hive busy, already loaded, or not elevated). Another agent may hold the image.'
        }
    }

    # ---- live hive reads (also used by DryRun when elevated) ----
    $liveRead = $false
    if ($DryRun -and $isAdmin) {
        $t1 = Load-HiveFile -fullPath $SystemHive -loadTarget $sysRoot
        if ($t1) { [void]$loaded.Add($sysRoot) }
        $t2 = Load-HiveFile -fullPath $SoftwareHive -loadTarget $swRoot
        if ($t2) { [void]$loaded.Add($swRoot) }
        $liveRead = ($t1 -and $t2)
    } elseif (-not $DryRun) { $liveRead = $true }

    if ($liveRead) {
        $ctl = Get-ControlSetName -SystemHiveRoot $sysRoot -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 -Logger $logger
        if (-not $ctl) { Fail-Preflight 'could not determine the control set inside the SYSTEM hive' }
        Write-Log $logger ("control set: {0}" -f $ctl) 'OK'
    }
    $report.registry.control_set = $ctl
    $ctlLabel = $(if ($ctl) { $ctl } else { $ctlHint })
    if (-not $ctl) { Write-Log $logger ("control set: {0} (assumed from manifest; hive not read in this DryRun)" -f $ctlLabel) 'INFO' }
    $servicesPath = if ($ctl) { '{0}\{1}\Services' -f $sysRoot, $ctl } else { $null }
    $donorServicesPath = if ($ctl) { '{0}\{1}\Services' -f $donorRoot, $ctl } else { $null }

    # ---- backup: export what we will change, plus exact svchost snapshots ----
    if (-not $DryRun) {
        $backup = [ordered]@{
            schema = 'isomaker.stageb.backup/1'
            created = (Get-Date).ToString('o')
            mount_dir = $volume
            system_hive = $SystemHive
            software_hive = $SoftwareHive
            system_hive_sha256_before = $sysShaBefore
            software_hive_sha256_before = $swShaBefore
            control_set = $ctl
            hive_prefix = $HivePrefix
            services = @($Services)
            registry = @()
            svchost_snapshot = [ordered]@{}
            files = @()
            catalogs_added = $catsAdded.ToArray()
            report = $ReportPath
        }
        foreach ($svc in @($Services)) {
            $path = '{0}\{1}' -f $servicesPath, $svc
            $k = Open-RegKeyRO -FullPath $path -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
            $existed = [bool]$k
            if ($k) { $k.Close() }
            $entry = [ordered]@{ key = ('{0}\Services\{1}' -f $ctl, $svc); existed_before = $existed; export = $null }
            if ($existed) {
                $exp = Join-Path $BackupDir ('registry\SYS_Services_{0}.reg' -f $svc)
                $r = Invoke-RegExe -Arguments @('export', $path, $exp, '/y') -What "export $svc"
                if ($r.rc -eq 0) { $entry.export = $exp } else { Write-Log $logger ("export {0} failed: {1}" -f $svc, $r.output) 'WARN' }
            }
            $backup.registry += $entry
        }
        # whole subtrees that we may touch
        $svchostPath = '{0}\Microsoft\Windows NT\CurrentVersion\Svchost' -f $swRoot
        $expSv = Join-Path $BackupDir 'registry\SW_Svchost.reg'
        $r = Invoke-RegExe -Arguments @('export', $svchostPath, $expSv, '/y') -What 'export Svchost'
        $backup.registry += [ordered]@{ key = 'Microsoft\Windows NT\CurrentVersion\Svchost'; existed_before = ($r.rc -eq 0); export = $(if ($r.rc -eq 0) { $expSv } else { $null }) }

        $w32Path = '{0}\{1}\Services\W32Time\TimeProviders' -f $sysRoot, $ctl
        $expW = Join-Path $BackupDir 'registry\SYS_W32Time_TimeProviders.reg'
        $r = Invoke-RegExe -Arguments @('export', $w32Path, $expW, '/y') -What 'export TimeProviders'
        $backup.registry += [ordered]@{ key = ('{0}\Services\W32Time\TimeProviders' -f $ctl); existed_before = ($r.rc -eq 0); export = $(if ($r.rc -eq 0) { $expW } else { $null }) }

        # svchost values exactly as they are now (rollback restores these verbatim)
        $sk = Open-RegKeyRO -FullPath $svchostPath -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
        if ($sk) {
            foreach ($g in (Get-SpecPairs -Object $mf.svchost)) {
                $cur = Get-RegMultiSz -Key $sk -Name ([string]$g.Name)
                $backup.svchost_snapshot[[string]$g.Name] = $(if ($null -eq $cur) { $null } else { @($cur) })
            }
            $sk.Close()
        }
        foreach ($fr in $fileRows.ToArray()) {
            $be = [ordered]@{ rel = $fr.rel; existed_before = ($null -ne $fr.sha256_before); backup = $null; sha256_before = $fr.sha256_before }
            if ($fr.sha256_before -and $fr.action -eq 'copy') {
                $safe = ($fr.rel -replace '[\\/:*?"<>|]', '_')
                $dst = Join-Path $BackupDir ('files\' + $safe)
                try { [IO.File]::Copy($fr.target, $dst, $true); $be.backup = $dst } catch { Write-Log $logger ("could not back up {0}: {1}" -f $fr.rel, $_.Exception.Message) 'WARN' }
            }
            $backup.files += $be
        }
        $report.backup = $backup
        $backupPath = Join-Path $BackupDir 'backup_manifest.json'
        try { $backup | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $backupPath -Encoding UTF8; Write-Log $logger ("backup manifest: {0}" -f $backupPath) 'OK' }
        catch { Write-Log $logger ("backup manifest write failed: {0}" -f $_.Exception.Message) 'FAIL'; Add-Reason 'BACKUP_FAILED' }
        Add-Reason 'BACKUP_WRITTEN'
    }

        # ---- service keys ----
        foreach ($svc in @($Services)) {
            $tpl = @($mf.services) | Where-Object { $_.name -eq $svc } | Select-Object -First 1
            if (-not $tpl) { Write-Log $logger ("manifest has no template for {0}; skipped" -f $svc) 'FAIL'; $assertFailed = $true; continue }
            $row = [ordered]@{
                name = $svc; source = $null; ok = $false; error = $null
                svchost_group = [string]$tpl.svchost_group
                service_dll = [string]$tpl.service_dll
                enum_stripped = $null; winsock_stripped = $null; used_privileged_write = $false
                winsock_present_before = $null; donor_service_dll = $null
            }

            if ($DryRun) {
                $row.source = $(if ($DonorSystemHive -and (Test-Path -LiteralPath $DonorSystemHive)) { 'donor' } else { 'template' })
                $row.ok = $true
                $row.note = 'would create key + values, strip Enum and Parameters\Winsock'
                $svcRows.Add($row) | Out-Null
                Write-Log $logger ("service {0}: would create {1} (source={2}, group={3})" -f $svc, ('{0}\Services\{1}' -f $ctlLabel, $svc), $row.source, $row.svchost_group) 'PLAN'
                continue
            }

            $copyRes = $null
            $donorProbe = $null
            if ($donorServicesPath) {
                $donorProbe = Open-RegKeyRO -FullPath ('{0}\{1}' -f $donorServicesPath, $svc) -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
            }
            if ($donorProbe) {
                $donorProbe.Close()
                $copyRes = Copy-ServiceKeyFromDonor -ServiceName $svc -ServicesRootPath $servicesPath -DonorCtlPath $donorServicesPath
                $row.source = 'donor'
                $row.used_privileged_write = [bool]$copyRes.used_privileged_write
            }
            if (-not $copyRes -or -not $copyRes.ok) {
                if ($copyRes -and $copyRes.error) { Write-Log $logger ("donor copy for {0} failed: {1}; falling back to template" -f $svc, $copyRes.error) 'WARN' }
                $tplRes = New-ServiceKeyFromTemplate -ServiceName $svc -Tpl $tpl -ServicesRootPath $servicesPath -DonorCtlPath $donorServicesPath
                $row.source = 'template'
                $row.used_privileged_write = [bool]$tplRes.used_privileged_write
                if (-not $tplRes.ok) { $row.error = $tplRes.error; $row.ok = $false; $svcRows.Add($row) | Out-Null; $assertFailed = $true; Write-Log $logger ("service {0}: create failed {1}" -f $svc, $tplRes.error) 'FAIL'; continue }
            }

        $target = '{0}\{1}' -f $servicesPath, $svc

        # Excluded subkey (Enum carries guest-side instance ids).
        $enumRes = Remove-KeyIfPresent -Path ('{0}\Enum' -f $target) -What 'Enum'
        $row.enum_stripped = -not $enumRes.existed

        # The login-hang regression: Parameters\Winsock -> HelperDllName=wshhyperv.dll, absent in Lite.
        $winPath = '{0}\Parameters\Winsock' -f $target
        $winKey = Open-RegKeyRO -FullPath $winPath -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
        $winExisted = [bool]$winKey
        if ($winKey) {
            $helper = [string](Get-RegValueRaw -Key $winKey -Name 'HelperDllName')
            $winKey.Close()
            Write-Log $logger ("ASSERT HIT: {0}\Parameters\Winsock exists (HelperDllName='{1}') -> removing" -f $svc, $helper) 'WARN'
            Add-Reason 'WINSOCK_STRIPPED'
        }
        $winRes = Remove-KeyIfPresent -Path $winPath -What 'Parameters\Winsock'
        $row.winsock_present_before = $winExisted
        $row.winsock_stripped = -not $winExisted

        # Normalise to the canonical values (assert, then fix; never leave a mismatch).
        $usedPriv = $false
        $k = Open-RegKeyRW -FullPath $target -Create -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 -UsedPriv ([ref]$usedPriv)
        if (-not $k) { $row.error = 'could not open key for normalisation'; $svcRows.Add($row) | Out-Null; $assertFailed = $true; continue }
        try {
            Set-RegDword -Key $k -Name 'Type' -Value ([int]$tpl.type)
            Set-RegDword -Key $k -Name 'Start' -Value ([int]$tpl.start)
            Set-RegString -Key $k -Name 'ObjectName' -Value ([string]$tpl.object_name)
            $imgPath = ('%systemroot%\system32\svchost.exe -k {0} -p' -f $tpl.svchost_group)
            Set-RegString -Key $k -Name 'ImagePath' -Value $imgPath -Expand $true
            $p = $k.CreateSubKey('Parameters', $true)
            try {
                # Assert the donated ServiceDll before overwriting it: every vmic service must
                # point at icsvc.dll; a different DLL here means the donor key was not the one
                # we think it is (see work\phase0_report.md fact 2).
                $donorSd = [string](Get-RegValueRaw -Key $p -Name 'ServiceDll')
                $row.donor_service_dll = $donorSd
                if ($donorSd -and ($donorSd -ine [string]$tpl.service_dll)) {
                    Write-Log $logger ("ASSERT: {0} arrived with ServiceDll='{1}' (expected '{2}'); normalising" -f $svc, $donorSd, $tpl.service_dll) 'WARN'
                    $assertRows.Add([ordered]@{ check = ($svc + ':donor_service_dll'); ok = $false; detail = ("'{0}' != '{1}'" -f $donorSd, $tpl.service_dll) }) | Out-Null
                    $assertFailed = $true
                    Add-Reason 'SERVICE_DLL_UNEXPECTED'
                }
                Set-RegString -Key $p -Name 'ServiceDll' -Value ([string]$tpl.service_dll) -Expand $true
                Set-RegString -Key $p -Name 'ServiceMain' -Value ([string]$tpl.service_main) -Expand $false
                Set-RegDword -Key $p -Name 'ServiceDllUnloadOnStop' -Value 1
                $leftover = @($p.GetSubKeyNames())
                foreach ($lt in $leftover) {
                    if ($lt -ieq 'Winsock') {
                        Write-Log $logger ("{0}\Parameters\Winsock reappeared; deleting again" -f $svc) 'WARN'
                        $p.DeleteSubKeyTree('Winsock', $false)
                        Add-Reason 'WINSOCK_STRIPPED'
                    }
                }
            } finally { $p.Close() }
        } catch {
            $row.error = $_.Exception.Message
        } finally { $k.Close() }
        if ($usedPriv) { $row.used_privileged_write = $true; Add-Reason 'DACL_FALLBACK_USED' }

        $row.ok = (-not $row.error)
        if (-not $row.ok) { $assertFailed = $true }
        $svcRows.Add($row) | Out-Null
        Write-Log $logger ("service {0}: {1} (source={2}, privileged={3})" -f $svc, $(if ($row.ok) { 'written' } else { 'FAILED' }), $row.source, $row.used_privileged_write) $(if ($row.ok) { 'OK' } else { 'FAIL' })
    }

    # ---- svchost groups ----
    $svchostPath = '{0}\Microsoft\Windows NT\CurrentVersion\Svchost' -f $swRoot
    $groupFinal = [ordered]@{}
    foreach ($g in (Get-SpecPairs -Object $mf.svchost)) {
        $gname = [string]$g.Name
        $spec = $g.Value
        $add = @(@($spec.members) | Where-Object { Test-ServiceSelected $_ })
        $row = [ordered]@{ group = $gname; mode = [string]$spec.mode; added = @($add); before = $null; after = @($add); ok = $false; note = $null }
        if ($add.Count -eq 0) {
            $row.ok = $true; $row.note = 'no selected service belongs to this group'
            $svchostRows.Add($row) | Out-Null
            $groupFinal[$gname] = @()
            continue
        }
        $before = $null
        $beforeSource = 'live'
        if ($liveRead) {
            $k = Open-RegKeyRO -FullPath $svchostPath -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
            if ($k) { $before = Get-RegMultiSz -Key $k -Name $gname; $k.Close() }
        }
        if ($null -eq $before -and -not $liveRead) {
            # DryRun without elevation: the manifest records the observed Lite baseline, which
            # is what the deploy agent needs to see in the plan.
            $beforeSource = 'manifest baseline'
            $bl = $null
            try { $bl = $mf.svchost_baseline.($gname) } catch { $bl = $null }
            if ($bl -and $bl.members) { $before = @($bl.members) }
        }
        if ($null -eq $before) { $before = @() }
        $row.before = @($before)
        $after = Merge-MemberList -Existing @($before) -Add $add
        $row.after = @($after)
        $row.before_source = $beforeSource
        $groupFinal[$gname] = @($after)

        if ($DryRun) {
            $row.ok = $true
            $row.note = "would write REG_MULTI_SZ ($($after.Count) members; before from $beforeSource)"
            $svchostRows.Add($row) | Out-Null
            Write-Log $logger ("svchost {0}: {1} + [{2}] -> {3} members (before from {4})" -f $gname, $(if (@($before).Count) { 'append' } else { 'create' }), ($add -join ','), $after.Count, $beforeSource) 'PLAN'
            continue
        }

        $usedPriv = $false
        $k = Open-RegKeyRW -FullPath $svchostPath -Create -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 -UsedPriv ([ref]$usedPriv)
        if (-not $k) { $row.note = 'could not open Svchost key'; $svchostRows.Add($row) | Out-Null; $assertFailed = $true; continue }
        try {
            $written = Set-RegMultiSz -Key $k -Name $gname -Members $after
            $back = Get-RegMultiSz -Key $k -Name $gname
            $row.after = @($back)
            $cmp = Compare-MemberList -Actual @($back) -Expected @($after)
            $row.ok = $cmp.ok
            if (-not $cmp.ok) { $row.note = 'read-back mismatch: missing=' + ($cmp.missing -join ',') }
            if ($CreateGroupSubkey -and -not $DryRun) {
                try { $null = $k.CreateSubKey($gname, $false) } catch { }
            }
        } catch {
            $row.note = $_.Exception.Message
        } finally { $k.Close() }
        if ($usedPriv) { Add-Reason 'DACL_FALLBACK_USED' }
        if (-not $row.ok) { $assertFailed = $true }
        $svchostRows.Add($row) | Out-Null
        Write-Log $logger ("svchost {0}: {1} members, read-back {2}" -f $gname, @($row.after).Count, $(if ($row.ok) { 'ok' } else { 'MISMATCH' })) $(if ($row.ok) { 'OK' } else { 'FAIL' })
    }

    # cross-check: every selected service's ImagePath group must list that service
    foreach ($svc in @($Services)) {
        $tpl = @($mf.services) | Where-Object { $_.name -eq $svc } | Select-Object -First 1
        if (-not $tpl) { continue }
        $g = [string]$tpl.svchost_group
        $members = @($groupFinal[$g])
        $ok = ($members -contains $svc)
        $assertRows.Add([ordered]@{ check = ("svchost_group_lists_" + $svc); ok = $ok; detail = ("group '$g' = " + ($members -join ',')) }) | Out-Null
        if (-not $ok) { $assertFailed = $true }
    }

    # ---- W32Time VMIC provider ----
    if (-not $SkipTimeProvider) {
        $tpKeyRel = [string]$mf.time_provider.key
        $tpParentRel = [string]$mf.time_provider.parent_required
        if (-not $tpKeyRel) { $tpKeyRel = 'ControlSet001\Services\W32Time\TimeProviders\VMICTimeProvider' }
        if ($ctl) { $tpKeyRel = ($tpKeyRel -replace '^ControlSet\d{3}\\', ($ctl + '\')) }
        if (-not $tpParentRel) { $tpParentRel = 'ControlSet001\Services\W32Time' }
        if ($ctl) { $tpParentRel = ($tpParentRel -replace '^ControlSet\d{3}\\', ($ctl + '\')) }
        $tpFull = '{0}\{1}' -f $sysRoot, $tpKeyRel
        $tpParentFull = '{0}\{1}' -f $sysRoot, $tpParentRel
        $row = [ordered]@{ key = $tpKeyRel; ok = $false; existed_before = $false; values_written = @(); note = $null; used_privileged_write = $false }
        $parent = $null
        if ($liveRead) {
            $parent = Open-RegKeyRO -FullPath $tpParentFull -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
        }
        if ($liveRead -and -not $parent) {
            $row.note = 'W32Time\TimeProviders absent (Lite stripped W32Time?) -> skipped'
            $row.ok = $true
            $row.skipped = $true
            Write-Log $logger ("time provider skipped: {0}" -f $row.note) 'WARN'
            Add-Reason 'TIMEPROVIDER_SKIPPED'
            $timeProviderRow = $row
        } else {
            if ($liveRead) {
                $ex = Open-RegKeyRO -FullPath $tpFull -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
                if ($ex) { $row.existed_before = $true; $ex.Close() }
            }
            $want = [ordered]@{}
            foreach ($v in (Get-SpecPairs -Object $mf.time_provider.values)) {
                $data = $v.Value.data
                if ($data -is [string]) { $data = $data.Replace('{SystemDrive}', $SystemDrive) }
                $want[[string]$v.Name] = [ordered]@{ type = [string]$v.Value.type; data = $data }
            }
            if ($DryRun) {
                $row.ok = $true
                $row.note = 'would create/refresh key with ' + ($want.Keys -join ',')
                if (-not $liveRead) { $row.note += ' (parent TimeProviders unverified: hive not read in this DryRun)' }
                Write-Log $logger ("time provider: would write {0} = {1}" -f $tpKeyRel, ($want.Keys -join ',')) 'PLAN'
            } else {
                $usedPriv = $false
                $k = Open-RegKeyRW -FullPath $tpFull -Create -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 -UsedPriv ([ref]$usedPriv)
                if (-not $k) { $row.note = 'could not create time provider key' }
                else {
                    try {
                        $row.values_written = @(Set-ManifestValues -Key $k -Values $want)
                        $back = [ordered]@{}
                        foreach ($n in $want.Keys) { $back[$n] = [string](Get-RegValueRaw -Key $k -Name $n) }
                        $row.read_back = $back
                        $okAll = $true
                        foreach ($n in $want.Keys) {
                            $exp = [string]$want[$n].data
                            if ([string]$back[$n] -ne $exp) { $okAll = $false; $row.note = "$n read-back '$($back[$n])' != '$exp'" }
                        }
                        $row.ok = $okAll
                    } catch { $row.note = $_.Exception.Message } finally { $k.Close() }
                }
                if ($usedPriv) { $row.used_privileged_write = $true; Add-Reason 'DACL_FALLBACK_USED' }
                if ($row.ok) { Write-Log $logger ("time provider: written {0}" -f $tpKeyRel) 'OK' }
                else { Write-Log $logger ("time provider FAILED: {0}" -f $row.note) 'FAIL'; $assertFailed = $true }
            }
            if ($parent) { $parent.Close() }
            $timeProviderRow = $row
        }
    } else {
        $timeProviderRow = [ordered]@{ key = $null; ok = $true; skipped = $true; note = '-SkipTimeProvider' }
        Add-Reason 'TIMEPROVIDER_SKIPPED'
    }

    # ---- read-back assertions on the written state ----
    if (-not $DryRun -and $ctl) {
        # Whole-tree value dump per service (in-process: reg query /s cannot open SYSTEM-only subkeys).
        $assertRows.Add([ordered]@{ check = 'control_set'; ok = [bool]$ctl; detail = [string]$ctl }) | Out-Null
        $vmbusKey = Open-RegKeyRO -FullPath ('{0}\{1}\Services\vmbus' -f $sysRoot, $ctl) -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
        $vmbusOk = [bool]$vmbusKey
        if ($vmbusKey) { $vmbusKey.Close() }
        $assertRows.Add([ordered]@{ check = 'prereq_vmbus_service'; ok = $vmbusOk; detail = 'Stage B channels need the VMBus bus driver service' }) | Out-Null
        if (-not $vmbusOk) { $assertFailed = $true; Add-Reason 'VMBUS_SERVICE_MISSING' }

        $vmgidKey = Open-RegKeyRO -FullPath ('{0}\{1}\Services\vmgid' -f $sysRoot, $ctl) -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
        $vmgidOk = [bool]$vmgidKey
        if ($vmgidKey) { $vmgidKey.Close() }
        $assertRows.Add([ordered]@{ check = 'prereq_vmgid_service'; ok = $vmgidOk; detail = 'vmictimesync DependOnService=VmGid (case-insensitive)' }) | Out-Null
        if (-not $vmgidOk -and (@($Services) -contains 'vmictimesync')) { Add-Reason 'VMGID_SERVICE_MISSING'; $assertFailed = $true }

        foreach ($svc in @($Services)) {
            $tpl = @($mf.services) | Where-Object { $_.name -eq $svc } | Select-Object -First 1
            if (-not $tpl) { continue }
            $expect = @{
                name = $svc; start = [int]$tpl.start; type = [int]$tpl.type
                svchost_group = [string]$tpl.svchost_group; object_name = [string]$tpl.object_name
                service_dll = [string]$tpl.service_dll; service_main = [string]$tpl.service_main
            }
            $checks = Test-ServiceKeyState -ServicesRoot $servicesPath -Expect $expect -VolumeRoot $volume -SystemDrive $SystemDrive -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
            foreach ($c in $checks) {
                $assertRows.Add([ordered]@{ check = ($svc + ':' + $c.check); ok = $c.ok; detail = $c.detail }) | Out-Null
                if (-not $c.ok) { $assertFailed = $true; Add-Reason 'SERVICE_ASSERT_FAIL' }
            }
        }
    }

    if (-not $DryRun) {
        Unload-AllHives
        $sysShaAfter = Get-Sha256 $SystemHive
        $swShaAfter = Get-Sha256 $SoftwareHive
        $report.registry['system_hive_sha256_after'] = $sysShaAfter
        $report.registry['software_hive_sha256_after'] = $swShaAfter
        $report.registry['system_hive_changed'] = ($sysShaAfter -ne $sysShaBefore)
        $report.registry['software_hive_changed'] = ($swShaAfter -ne $swShaBefore)
        if (-not $report.registry['system_hive_changed'] -and -not $report.registry['software_hive_changed']) {
            Write-Log $logger 'WARNING: neither hive file changed on disk; the write may not have been flushed' 'WARN'
            Add-Reason 'HIVE_UNCHANGED'
        }
        Add-Reason 'REG_APPLIED'
    } else {
        # DryRun may have loaded the hives to read the live state; always release them.
        Unload-AllHives
        Add-Reason 'REG_SKIPPED_DRYRUN'
    }
} else {
    Write-Log $logger 'registry stage skipped (-SkipRegistry)' 'WARN'
    Add-Reason 'REG_SKIPPED'
}

$report.registry.services = $svcRows.ToArray()
$report.registry.svchost = $svchostRows.ToArray()
$report.registry.time_provider = $timeProviderRow
$report.assertions = $assertRows.ToArray()

# ---------------------------------------------------------------- pin manifest

if ($PinManifest -and $mfChanged -and -not $DryRun) {
    try {
        $mf | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $Manifest -Encoding UTF8
        Write-Log $logger ("manifest pinned: {0}" -f $Manifest) 'OK'
        Add-Reason 'MANIFEST_PINNED'
    } catch { Write-Log $logger ("manifest pin failed: {0}" -f $_.Exception.Message) 'FAIL' }
}

# ---------------------------------------------------------------- verdict

if ($DryRun) {
    $report.verdict.status = 'DRYRUN'
    Add-Reason 'DRYRUN'
    $report.assertions = $assertRows.ToArray()
    Save-Report
    Write-Host ''
    Write-Log $logger 'DryRun complete: no image bytes were written.' 'OK'
    exit 4
}

if ($fileFailure -or $assertFailed) {
    $report.verdict.status = 'FAIL'
} else {
    $report.verdict.status = 'PASS'
    Add-Reason 'STAGEB_APPLIED'
}
Save-Report
Write-Host ''
Write-Log $logger ("verdict: {0} ({1})" -f $report.verdict.status, (@($reason) -join ',')) $(if ($report.verdict.status -eq 'PASS') { 'OK' } else { 'FAIL' })
Write-Host ("Next: unmount the image, then run verify_stageb.ps1 against the same mount point, then boot the test VM and check Get-VMIntegrationService heartbeats.")
if ($report.verdict.status -eq 'PASS') { exit 0 }
exit 2
