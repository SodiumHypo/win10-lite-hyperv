# Precise privilege-grant diagnosis on naturally protected keys (DonorCtrl runtime hive COPY).
# Facts wanted: actual GrantedAccess mask per privilege state; whether DACL-only
# RegSetKeySecurity succeeds where .NET SetAccessControl (owner+DACL) fails.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\diag_priv2.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== diag2 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
Add-Type -TypeDefinition (Get-Content "$root\scripts\regpriv.cs" -Raw) -ErrorAction Stop

$vhd = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
$disk = $vhd | Get-Disk
$d = $null
foreach ($i in 1..20) {
    $d = ($disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($d) { break }
    Start-Sleep -Seconds 2
}
if (-not $d) { Log 'FATAL no letter'; exit 1 }
Copy-Item "${d}:\Windows\System32\config\SYSTEM" "$root\work\ctrl_test.hiv" -Force
Dismount-VHD -Path "$root\work\DonorCtrl.vhdx"
$out = reg load HKLM\IS_T "$root\work\ctrl_test.hiv" 2>&1
Log "load exit=$LASTEXITCODE $($out -join ' | ')"
if ($LASTEXITCODE -ne 0) { exit 1 }

$admin = New-Object Security.Principal.NTAccount('BUILTIN\Administrators')
$rule = New-Object Security.AccessControl.RegistryAccessRule($admin, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
$k = 'IS_T\DriverDatabase\DriverPackages\wvmbus.inf_amd64_6d3d752d31d60f91'

function Probe($path, $state) {
    Log "--- probe $state : $path"
    switch ($state) {
        'backup'  { [RegPriv]::Enable('SeBackupPrivilege');  [RegPriv]::Disable('SeRestorePrivilege') }
        'restore' { [RegPriv]::Disable('SeBackupPrivilege'); [RegPriv]::Enable('SeRestorePrivilege') }
        'both'    { [RegPriv]::Enable('SeBackupPrivilege');  [RegPriv]::Enable('SeRestorePrivilege') }
    }
    try {
        $rk = [RegPriv]::OpenRestore($path)
        $ga = [RegPriv]::GrantedAccess($rk.Handle.DangerousGetHandle())
        Log ("  GrantedAccess=0x{0:X8}" -f $ga)
        $ac = $null
        try { $ac = $rk.GetAccessControl(); Log '  GetAccessControl OK' } catch { Log "  GetAccessControl FAIL: $($_.Exception.Message)" }
        if ($state -ne 'backup') {
            try { $rk.SetValue('DiagTest', 1); Log '  SetValue OK'; $rk.DeleteValue('DiagTest', $false) } catch { Log "  SetValue FAIL: $($_.Exception.Message)" }
        }
        if ($ac) {
            $ac.AddAccessRule($rule)
            try { $rk.SetAccessControl($ac); Log '  SetAccessControl(owner+DACL) OK' } catch { Log "  SetAccessControl FAIL: $($_.Exception.Message)" }
            $rc = [RegPriv]::SetDacl($rk.Handle.DangerousGetHandle(), $ac)
            Log "  SetDacl(DACL-only) rc=$rc"
        }
        $rk.Close()
    } catch { Log "  OPEN FAIL: $($_.Exception.Message)" }
}

Probe $k 'backup'
Probe $k 'restore'
Probe $k 'both'
# after DACL-only write: does a normal (no-privilege) admin write work now?
[RegPriv]::Disable('SeBackupPrivilege'); [RegPriv]::Disable('SeRestorePrivilege')
$out = reg add "HKLM\$k" /v DiagTest2 /t REG_DWORD /d 1 /f 2>&1
Log "normal reg add exit=$LASTEXITCODE $($out -join ' | ')"
$out = reg delete "HKLM\$k" /v DiagTest2 /f 2>&1
Log "normal reg delete exit=$LASTEXITCODE $($out -join ' | ')"
# SYSTEM-only Properties key read test (find one)
$prop = "$k\Configurations\VMBus_Device_Child.NT\Properties"
reg query "HKLM\$prop" >$null 2>&1
if ($LASTEXITCODE -eq 0) { Probe $prop 'backup' } else { Log "no Properties key at $prop" }

[GC]::Collect(); [GC]::WaitForPendingFinalizers()
$out = reg unload HKLM\IS_T 2>&1
Log "unload exit=$LASTEXITCODE $($out -join ' | ')"
Log '=== diag2 done ==='
