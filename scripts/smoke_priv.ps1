# Smoke test the RegPriv mechanism on a disposable offline hive (backup_lite_SYSTEM).
# Validates: C# compile, privilege assignment (1300 check), backup-read / restore-write
# DACL rewrite. No WIM mounts, no live registry touched.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\smoke_priv.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== smoke $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
Add-Type -TypeDefinition (Get-Content "$root\scripts\regpriv.cs" -Raw) -ErrorAction Stop
Log 'compile OK'
foreach ($p in 'SeBackupPrivilege','SeRestorePrivilege','SeTakeOwnershipPrivilege') {
    try { [RegPriv]::Enable($p); Log "enable $p OK" } catch { Log "enable $p FAIL: $_" }
}
Copy-Item "$root\work\backup_lite_SYSTEM" "$root\work\smoke_test.hiv" -Force
$out = reg load HKLM\IS_TEST_SYS "$root\work\smoke_test.hiv" 2>&1
Log "load exit=$LASTEXITCODE $($out -join ' | ')"
if ($LASTEXITCODE -ne 0) { exit 1 }

$admin = New-Object Security.Principal.NTAccount('BUILTIN\Administrators')
$rule = New-Object Security.AccessControl.RegistryAccessRule($admin, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
$path = 'IS_TEST_SYS\ControlSet001\Control'
try {
    [RegPriv]::Enable('SeBackupPrivilege'); [RegPriv]::Disable('SeRestorePrivilege')
    $rk = [RegPriv]::OpenRestore($path)
    $ac = $rk.GetAccessControl()
    Log "backup-read DACL OK, owner=$($ac.Owner)"
    $rk.Close()
    [RegPriv]::Disable('SeBackupPrivilege'); [RegPriv]::Enable('SeRestorePrivilege')
    $rk = [RegPriv]::OpenRestore($path)
    $ac.AddAccessRule($rule)
    $rk.SetAccessControl($ac)
    Log 'restore-write DACL OK'
    $rk.Close()
    # verify via normal .NET open (no privileges) that Administrators now has FullControl
    $rk = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($path, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [System.Security.AccessControl.RegistryRights]::ChangePermissions)
    Log 'normal ChangePermissions open OK (DACL rewrite effective)'
    $rk.Close()
} catch { Log "MECHANISM FAIL: $_" }
[GC]::Collect(); [GC]::WaitForPendingFinalizers()
$out = reg unload HKLM\IS_TEST_SYS 2>&1
Log "unload exit=$LASTEXITCODE $($out -join ' | ')"
Log '=== smoke done ==='
