# Phase 16 (v6): unlock protected DriverDatabase/Class DACLs, then replace oem package keys
# v5: in-process CopyTree/KeyCountTree (backup/restore handles read SYSTEM-only source keys
# that reg.exe copy skips -> v4 left 3 one-key mismatches and discarded an otherwise good fix).
# v6: raw byte-level CopyValue (RegQueryValueEx/RegSetValueEx) — .NET GetValue returns null
# for REG_NONE/empty property values and SetValue threw (v5: 3 trees stopped at Properties).
# with inbox registration from DonorCtrl runtime hive + full CDROM class key from donor.
# Mechanism verified by diag_priv2 on naturally protected keys:
#  - REG_OPTION_BACKUP_RESTORE open grants GrantedAccess=0xFFFFFFFF (any priv state).
#  - RegSetKeySecurity DACL write requires SeRestore enabled; DACL-only write (no owner
#    section) succeeds with SeRestore on/SeBackup off (.NET SetAccessControl owner+DACL fails).
#  - After DACL-only unlock, normal reg.exe add/delete/copy work (Administrators FullControl).
#  - Enumeration via .NET GetSubKeyNames (reg query echoes the queried key -> v2 recursion bug).
# C# helper shared with smoke_priv.ps1 / diag_priv2.ps1: scripts\regpriv.cs
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$md   = "$root\work\mount_donor"
$log  = "$root\work\phase16_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
Start-Transcript -Path "$root\work\phase16_console.txt" -Force | Out-Null

Add-Type -TypeDefinition (Get-Content "$root\scripts\regpriv.cs" -Raw) -ErrorAction Stop
"=== Phase16v6 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
[RegPriv]::Enable('SeBackupPrivilege')
[RegPriv]::Enable('SeRestorePrivilege')
[RegPriv]::Enable('SeTakeOwnershipPrivilege')
Log 'privileges enabled OK'

function Cleanup([switch]$Commit) {
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    foreach ($h in 'IS_LITE_SYS','IS_CTRL_SYS','IS_DONOR_SYS') {
        $out = reg unload "HKLM\$h" 2>&1
        if ($LASTEXITCODE -ne 0) { Log "unload $h exit=$LASTEXITCODE $($out -join ' | ')" }
    }
    Dismount-VHD -Path "$root\work\DonorCtrl.vhdx" -ErrorAction SilentlyContinue
    $mode = if ($Commit) { '/Commit' } else { '/Discard' }
    dism /English /Unmount-Image /MountDir:"$ml" $mode | Out-File $log -Append -Encoding utf8
    Log "lite unmount $mode exit=$LASTEXITCODE"
    dism /English /Unmount-Image /MountDir:"$md" /Discard | Out-File $log -Append -Encoding utf8
    Log "donor unmount exit=$LASTEXITCODE"
}

if (-not (Test-Path "$ml\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\install.wim" /Index:1 /MountDir:"$ml" | Out-File $log -Append -Encoding utf8
    Log "mount lite exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { exit 1 }
}
if (-not (Test-Path "$md\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\donor_install.wim" /Index:2 /MountDir:"$md" /ReadOnly | Out-File $log -Append -Encoding utf8
    Log "mount donor exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { Cleanup; exit 1 }
}
$vhd = Mount-VHD -Path "$root\work\DonorCtrl.vhdx" -ReadOnly -Passthru
if (-not $vhd) { Log 'FATAL Mount-VHD'; Cleanup; exit 1 }
$disk = $vhd | Get-Disk
$d = $null
foreach ($i in 1..20) {
    $d = ($disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($d) { break }
    Start-Sleep -Seconds 2
}
if (-not $d) { Log 'FATAL no letter'; Cleanup; exit 1 }
foreach ($h in @(
    @('IS_LITE_SYS',  "$ml\Windows\System32\config\SYSTEM"),
    @('IS_CTRL_SYS',  "${d}:\Windows\System32\config\SYSTEM"),
    @('IS_DONOR_SYS', "$md\Windows\System32\config\SYSTEM"))) {
    $out = reg load "HKLM\$($h[0])" $h[1] 2>&1
    Log "load $($h[0]) exit=$LASTEXITCODE $($out -join ' | ')"
    if ($LASTEXITCODE -ne 0) { Cleanup; exit 1 }
}

$admin = New-Object Security.Principal.NTAccount('BUILTIN\Administrators')
$rule = New-Object Security.AccessControl.RegistryAccessRule($admin, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')

function Unlock($path) {
    try {
        # diag2 facts: handle GrantedAccess=0xFFFFFFFF in any priv state; RegSetKeySecurity
        # DACL write needs SeRestore enabled; owner-section write is unreliable -> DACL-only.
        [RegPriv]::Enable('SeBackupPrivilege'); [RegPriv]::Enable('SeRestorePrivilege')
        $rk = [RegPriv]::OpenRestore($path)
        $ac = $null
        try { $ac = $rk.GetAccessControl() } catch { Log "DACL read fail, synthetic $path : $($_.Exception.Message)" }
        if (-not $ac) {
            # SYSTEM-only key: rebuild canonical DACL (SYSTEM full + our admin rule)
            $ac = New-Object Security.AccessControl.RegistrySecurity
            $sys = New-Object Security.Principal.NTAccount('NT AUTHORITY\SYSTEM')
            $ac.AddAccessRule((New-Object Security.AccessControl.RegistryAccessRule($sys, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
        }
        $ac.AddAccessRule($rule)
        [RegPriv]::Disable('SeBackupPrivilege')
        $rc = [RegPriv]::SetDacl($rk.Handle.DangerousGetHandle(), $ac)
        $rk.Close()
        [RegPriv]::Enable('SeBackupPrivilege')
        if ($rc -ne 0) { Log "SETDACL FAIL $path rc=$rc"; return $false }
        return $true
    } catch { Log "UNLOCK FAIL $path : $_"; return $false }
}
function UnlockTree($path, $depth) {
    if ($depth -gt 12) { Log "DEPTH LIMIT $path"; return }
    Unlock $path | Out-Null
    $subs = @()
    try {
        [RegPriv]::Enable('SeBackupPrivilege'); [RegPriv]::Disable('SeRestorePrivilege')
        $rk = [RegPriv]::OpenRestore($path)
        $subs = @($rk.GetSubKeyNames())
        $rk.Close()
    } catch { Log "ENUM FAIL $path : $_" }
    foreach ($s in $subs) { UnlockTree "$path\$s" ($depth + 1) }
}
# In-process copy/count helpers (shared with smoke_copy.ps1)
. "$root\scripts\regcopy.ps1"

# parents need KEY_CREATE_SUB_KEY for reg copy / DELETE traversal
Unlock 'IS_LITE_SYS\DriverDatabase' | Out-Null
Unlock 'IS_LITE_SYS\DriverDatabase\DriverPackages' | Out-Null
Unlock 'IS_LITE_SYS\ControlSet001\Control\Class' | Out-Null

$repos = @(
    'wvmbus.inf_amd64_6d3d752d31d60f91',
    'wvmbushid.inf_amd64_6031f8c6d4e417e9',
    'whyperkbd.inf_amd64_3f391f83cf30b5a1',
    'wstorvsc.inf_amd64_1a21e15bf6d68325',
    'wvmgid.inf_amd64_2df5faf91ba9a2f6',
    'wgencounter.inf_amd64_57bd921e8830f5c2'
)
$fail = 0
foreach ($r in $repos) {
    $dst = "IS_LITE_SYS\DriverDatabase\DriverPackages\$r"
    $src = "IS_CTRL_SYS\DriverDatabase\DriverPackages\$r"
    UnlockTree $dst 0
    $out = reg delete "HKLM\$dst" /f 2>&1
    Log "delete $r exit=$LASTEXITCODE $($out -join ' | ')"
    $ce = 0
    try { CopyTree $src $dst } catch { $ce = 1; Log "COPY FAIL $r : $_" }
    $sc = 0; $dc = 0
try { $sc = KeyCountTree $src } catch { Log "count src FAIL: $_" }
try { $dc = KeyCountTree $dst } catch { Log "count dst FAIL: $_" }
    $ok = ($sc -eq $dc -and $sc -gt 0 -and $ce -eq 0)
    Log "verify $r keys src=$sc dst=$dc $(if ($ok) {'OK'} else {'MISMATCH'})"
    if (-not $ok) {
        $fail++
        try { Log "  src keys: $((KeyList $src) -join ' | ')" } catch { Log "  src list FAIL: $_" }
        try { Log "  dst keys: $((KeyList $dst) -join ' | ')" } catch { Log "  dst list FAIL: $_" }
    }
    $v = @(reg query "HKLM\$dst" /ve 2>$null)
    Log "   default: $(($v | Where-Object { $_ -match 'REG_SZ' }) -join ' ')"
}

# full CDROM class key re-copy (previous copy was partial)
$cls = 'ControlSet001\Control\Class\{4d36e965-e325-11ce-bfc1-08002be10318}'
$dst = "IS_LITE_SYS\$cls"; $src = "IS_DONOR_SYS\$cls"
UnlockTree $dst 0
$out = reg delete "HKLM\$dst" /f 2>&1
Log "delete CDROM exit=$LASTEXITCODE $($out -join ' | ')"
try { CopyTree $src $dst; Log 'copy CDROM OK' } catch { $fail++; Log "COPY FAIL CDROM : $_" }
$sc = 0; $dc = 0
try { $sc = KeyCountTree $src } catch { Log "count src FAIL: $_" }
try { $dc = KeyCountTree $dst } catch { Log "count dst FAIL: $_" }
Log "verify CDROM keys src=$sc dst=$dc $(if ($sc -eq $dc -and $sc -gt 0) {'OK'} else {'MISMATCH'})"
if ($sc -ne $dc) {
    $fail++
    try { Log "  src keys: $((KeyList $src) -join ' | ')" } catch { Log "  src list FAIL: $_" }
    try { Log "  dst keys: $((KeyList $dst) -join ' | ')" } catch { Log "  dst list FAIL: $_" }
}
reg query "HKLM\$dst" 2>&1 | Out-File $log -Append -Encoding utf8

Log "failures=$fail"
Cleanup -Commit:($fail -eq 0)
if ($fail -ne 0) { Log '=== Phase16v6 FAILED (discarded) ==='; exit 1 }
Log "=== Phase16v6 done $(Get-Date -Format s) ==="
