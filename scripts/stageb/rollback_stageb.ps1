# rollback_stageb.ps1 -- undo apply_stageb.ps1 from its backup manifest.
#
# Restores the image to the state recorded before Stage B: deleted keys (services that
# did not exist before), imported keys (.reg exports), exact svchost membership snapshots,
# and the file level (delete files that did not exist, copy back the ones that did).
#
# Idempotent: running it twice is a no-op the second time.  Reads only the backup dir.
# Requires an elevated session (reg load / reg unload).

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BackupDir,
    [string]$MountDir,
    [string]$SystemHive,
    [string]$SoftwareHive,
    [string]$HivePrefix = 'IS_STAGEB_RB',
    [switch]$SkipRegistry,
    [switch]$SkipFiles,
    [switch]$DryRun,
    [string]$OutFile
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'stageb_common.ps1')

$RepoRoot = Get-RepoRoot -ScriptRoot $PSScriptRoot
$RegPrivCs = Join-Path $RepoRoot 'scripts\regpriv.cs'
if (-not (Test-Path -LiteralPath $RegPrivCs)) { $RegPrivCs = Join-Path $PSScriptRoot 'lib\regpriv.cs' }
$RegCopyPs1 = Join-Path $RepoRoot 'scripts\regcopy.ps1'
if (-not (Test-Path -LiteralPath $RegCopyPs1)) { $RegCopyPs1 = Join-Path $PSScriptRoot 'lib\regcopy.ps1' }

$actions = New-Object System.Collections.Generic.List[object]
$counts = @{ undone = 0; skipped = 0; failed = 0 }

function Record([string]$Status, [string]$What, [string]$Detail) {
    $actions.Add([ordered]@{ status = $Status; what = $What; detail = $Detail }) | Out-Null
    $counts[$Status] = [int]$counts[$Status] + 1
    Write-Host ('  [{0}] {1,-42} {2}' -f $Status, $What, $Detail)
}

Write-Host ''
Write-Host ('=== rollback_stageb  backup={0} dryrun={1}' -f $BackupDir, [bool]$DryRun)
Write-Host ''

$manifestPath = Join-Path $BackupDir 'backup_manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath)) {
    Write-Host ("FATAL: no backup manifest at {0}" -f $manifestPath)
    exit 3
}
$bak = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

if (-not $MountDir) {
    if ($bak.PSObject.Properties.Name -contains 'mount_dir' -and $bak.mount_dir) { $MountDir = [string]$bak.mount_dir }
    else { Write-Host 'FATAL: -MountDir required (backup manifest has no mount_dir)'; exit 3 }
}
$volume = $MountDir.TrimEnd('\')
if (-not $SystemHive) { $SystemHive = Join-VolumePath $volume 'Windows\System32\config\SYSTEM' }
if (-not $SoftwareHive) { $SoftwareHive = Join-VolumePath $volume 'Windows\System32\config\SOFTWARE' }
if (-not $OutFile) { $OutFile = Join-Path $BackupDir 'rollback_report.json' }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $DryRun) {
    Write-Host 'FATAL: rollback needs an elevated session (reg load/reg unload).'
    exit 3
}

$sysRoot = 'HKLM\' + $HivePrefix + '_SYS'
$swRoot = 'HKLM\' + $HivePrefix + '_SW'
$loaded = New-Object System.Collections.Generic.List[string]

function Unload-RbHives {
    foreach ($h in @($loaded)) {
        [gc]::Collect(); [gc]::WaitForPendingFinalizers()
        $r = Invoke-RegExe -Arguments @('unload', $h) -What "unload $h"
        if ($r.rc -ne 0) { Start-Sleep -Milliseconds 300; $r = Invoke-RegExe -Arguments @('unload', $h) -What 'unload retry' }
        if ($r.rc -ne 0) { Write-Host ("  WARN  could not unload {0}: {1}" -f $h, $r.output) }
    }
    $loaded.Clear()
}

trap {
    try { Unload-RbHives } catch { }
    Write-Host ('rollback_stageb: unhandled error: ' + $_.Exception.Message)
    exit 1
}

# ---------------------------------------------------------------- registry

if (-not $SkipRegistry) {
    if ($DryRun) {
        foreach ($e in @($bak.registry)) {
            if ($e.key -like 'Microsoft\Windows NT\CurrentVersion\Svchost*') {
                Record 'skipped' ('registry:' + $e.key) 'would restore members from the exact svchost snapshot'
                continue
            }
            if ($e.existed_before) { Record 'skipped' ('registry:' + $e.key) ('would import from ' + $(if ($e.export) { Split-Path ([string]$e.export) -Leaf } else { '(no export!)' })) }
            else { Record 'skipped' ('registry:' + $e.key) 'did not exist before -> would delete' }
        }
    } else {
        $r = Invoke-RegExe -Arguments @('load', $sysRoot, $SystemHive) -What 'load SYSTEM'
        if ($r.rc -ne 0) { Record 'failed' 'hive_load:SYSTEM' $r.output; Unload-RbHives; exit 1 }
        [void]$loaded.Add($sysRoot)
        $r = Invoke-RegExe -Arguments @('load', $swRoot, $SoftwareHive) -What 'load SOFTWARE'
        if ($r.rc -ne 0) { Record 'failed' 'hive_load:SOFTWARE' $r.output; Unload-RbHives; exit 1 }
        [void]$loaded.Add($swRoot)

        # 1) service keys / subtrees: delete-then-import, or delete when they did not exist
        foreach ($e in @($bak.registry)) {
            $keyRel = [string]$e.key
            if (-not $keyRel) { continue }
            if ($keyRel -like 'Microsoft\Windows NT\CurrentVersion\Svchost*') {
                # Never delete-and-reimport the whole Svchost key: the exact per-group value
                # snapshot below is both narrower and safer.
                Record 'skipped' ('registry:' + $keyRel) 'handled by the exact svchost value snapshot'
                continue
            }
            $full = if ($keyRel -like 'Microsoft\*') { $swRoot + '\' + $keyRel } else { $sysRoot + '\' + $keyRel }

            if (-not $e.existed_before) {
                $k = Open-RegKeyRO -FullPath $full -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
                $present = [bool]$k
                if ($k) { $k.Close() }
                if (-not $present) { Record 'skipped' ('registry:' + $keyRel) 'already absent'; continue }
                $rm = Remove-RegTree -FullPath $full -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
                if ($rm.ok) { Record 'undone' ('registry:' + $keyRel) 'deleted (did not exist before)' }
                else { Record 'failed' ('registry:' + $keyRel) ('delete failed: ' + $rm.error) }
                continue
            }
            if (-not $e.export -or -not (Test-Path -LiteralPath ([string]$e.export))) {
                Record 'failed' ('registry:' + $keyRel) 'existed before but no .reg export is available'
                continue
            }
            $rm = Remove-RegTree -FullPath $full -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
            if (-not $rm.ok) { Record 'failed' ('registry:' + $keyRel) ('could not clear before import: ' + $rm.error); continue }
            $imp = Invoke-RegExe -Arguments @('import', [string]$e.export) -What "import $keyRel"
            if ($imp.rc -eq 0) { Record 'undone' ('registry:' + $keyRel) ('restored from ' + (Split-Path ([string]$e.export) -Leaf)) }
            else { Record 'failed' ('registry:' + $keyRel) $imp.output }
        }

        # 2) svchost values exactly as snapshotted (null = value did not exist)
        $svchostPath = $swRoot + '\Microsoft\Windows NT\CurrentVersion\Svchost'
        foreach ($p in (Get-SpecPairs -Object $bak.svchost_snapshot)) {
            $gname = [string]$p.Name
            $before = $p.Value
            $usedPriv = $false
            $k = Open-RegKeyRW -FullPath $svchostPath -Create -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 -UsedPriv ([ref]$usedPriv)
            if (-not $k) { Record 'failed' ('svchost:' + $gname) 'could not open Svchost key'; continue }
            try {
                if ($null -eq $before) {
                    $has = @($k.GetValueNames()) -contains $gname
                    if ($has) { $k.DeleteValue($gname, $false); Record 'undone' ('svchost:' + $gname) 'value deleted (was absent before)' }
                    else { Record 'skipped' ('svchost:' + $gname) 'value already absent' }
                } else {
                    $arr = @($before)
                    Set-RegMultiSz -Key $k -Name $gname -Members $arr | Out-Null
                    $back = Get-RegMultiSz -Key $k -Name $gname
                    $cmp = Compare-MemberList -Actual @($back) -Expected @($arr)
                    if ($cmp.ok) { Record 'undone' ('svchost:' + $gname) ('restored {0} members' -f @($arr).Count) }
                    else { Record 'failed' ('svchost:' + $gname) ('read-back mismatch: ' + ($cmp.missing -join ',')) }
                }
            } catch { Record 'failed' ('svchost:' + $gname) $_.Exception.Message } finally { $k.Close() }
        }

        # 3) explicit time provider key named in the backup, when the export exists
        Unload-RbHives
    }
}

# ---------------------------------------------------------------- files

if (-not $SkipFiles) {
    foreach ($fe in @($bak.files)) {
        if (-not $fe -or -not $fe.rel) { continue }
        $target = Join-VolumePath $volume ([string]$fe.rel)
        if ($fe.existed_before) {
            if (-not $fe.backup -or -not (Test-Path -LiteralPath ([string]$fe.backup))) {
                Record 'failed' ('file:' + $fe.rel) 'existed before but no backup copy'
                continue
            }
            if ($DryRun) { Record 'skipped' ('file:' + $fe.rel) ('would restore from ' + $fe.backup); continue }
            try {
                if (Test-Path -LiteralPath $target) {
                    $it = Get-Item -LiteralPath $target -Force
                    if ($it.IsReadOnly) { $it.IsReadOnly = $false }
                }
                [IO.File]::Copy([string]$fe.backup, $target, $true)
                $ok = (Get-Sha256 $target) -eq ([string]$fe.sha256_before)
                if ($ok) { Record 'undone' ('file:' + $fe.rel) 'restored (hash matches pre-apply)' }
                else { Record 'failed' ('file:' + $fe.rel) 'restored file hash differs from pre-apply hash' }
            } catch { Record 'failed' ('file:' + $fe.rel) $_.Exception.Message }
        } else {
            if (-not (Test-Path -LiteralPath $target)) { Record 'skipped' ('file:' + $fe.rel) 'already absent'; continue }
            if ($DryRun) { Record 'skipped' ('file:' + $fe.rel) 'would delete (did not exist before)'; continue }
            try {
                $it = Get-Item -LiteralPath $target -Force
                if ($it.IsReadOnly) { $it.IsReadOnly = $false }
                Remove-Item -LiteralPath $target -Force -ErrorAction Stop
                Record 'undone' ('file:' + $fe.rel) 'deleted (did not exist before)'
            } catch { Record 'failed' ('file:' + $fe.rel) $_.Exception.Message }
        }
    }
}

Unload-RbHives

# ---------------------------------------------------------------- catalogs added by apply

foreach ($ce in @($bak.catalogs_added)) {
    if (-not $ce -or -not $ce.target) { continue }
    $target = [string]$ce.target
    try {
        $exists = Test-Path -LiteralPath $target
    } catch {
        Record 'failed' ('cat:' + [string]$ce.name) ('invalid path in backup manifest: ' + $target)
        continue
    }
    if (-not $exists) { Record 'skipped' ('cat:' + [string]$ce.name) 'already absent'; continue }
    if ($DryRun) { Record 'skipped' ('cat:' + [string]$ce.name) 'would delete (added by apply)'; continue }
    try {
        $it = Get-Item -LiteralPath $target -Force
        if ($it.IsReadOnly) { $it.IsReadOnly = $false }
        Remove-Item -LiteralPath $target -Force -ErrorAction Stop
        Record 'undone' ('cat:' + [string]$ce.name) 'deleted (added by apply)'
    } catch { Record 'failed' ('cat:' + [string]$ce.name) $_.Exception.Message }
}

# ---------------------------------------------------------------- report

$status = 'DONE'
if ($counts.failed -gt 0) { $status = 'PARTIAL' }
if ($DryRun) { $status = 'DRYRUN' }
$report = [ordered]@{
    tool = 'rollback_stageb.ps1'
    schema = 'isomaker.stageb.rollback/1'
    generated = (Get-Date).ToString('o')
    backup_dir = $BackupDir
    mount_dir = $volume
    dry_run = [bool]$DryRun
    counts = $counts
    verdict = $status
    actions = $actions.ToArray()
}
$report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $OutFile -Encoding UTF8

Write-Host ''
Write-Host ('=== {0}  undone={1} skipped={2} failed={3}' -f $status, $counts.undone, $counts.skipped, $counts.failed)
Write-Host ('report: ' + $OutFile)
if ($counts.failed -gt 0) { exit 1 }
exit 0
