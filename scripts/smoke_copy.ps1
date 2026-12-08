# Smoke test raw CopyTree on the exact v5 failure cases (Properties keys with REG_NONE/empty
# values), using the disposable ctrl_test.hiv copy. No WIM mounts.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\smoke_copy.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }
"=== smoke_copy $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
Add-Type -TypeDefinition (Get-Content "$root\scripts\regpriv.cs" -Raw) -ErrorAction Stop
. "$root\scripts\regcopy.ps1"
[RegPriv]::Enable('SeBackupPrivilege'); [RegPriv]::Enable('SeRestorePrivilege')
$out = reg load HKLM\IS_T "$root\work\ctrl_test.hiv" 2>&1
Log "load exit=$LASTEXITCODE $($out -join ' | ')"
if ($LASTEXITCODE -ne 0) { exit 1 }
$fail = 0
foreach ($case in @(
    @('IS_T\DriverDatabase\DriverPackages\wvmbus.inf_amd64_6d3d752d31d60f91', 'IS_T\CopyTest\wvmbus'),
    @('IS_T\DriverDatabase\DriverPackages\wgencounter.inf_amd64_57bd921e8830f5c2', 'IS_T\CopyTest\wgencounter'),
    @('IS_T\ControlSet001\Control\Class\{4d36e965-e325-11ce-bfc1-08002be10318}', 'IS_T\CopyTest\cdromclass'))) {
    $src = $case[0]; $dst = $case[1]
    try {
        CopyTree $src $dst
        $sc = KeyCountTree $src; $dc = KeyCountTree $dst
        $ok = ($sc -eq $dc -and $sc -gt 0)
        Log "copy $(Split-Path $src -Leaf): src=$sc dst=$dc $(if ($ok) {'OK'} else {'MISMATCH'})"
        if (-not $ok) { $fail++; Log "  src: $((KeyList $src) -join ' | ')"; Log "  dst: $((KeyList $dst) -join ' | ')" }
    } catch { $fail++; Log "COPY FAIL $src : $_" }
}
[GC]::Collect(); [GC]::WaitForPendingFinalizers()
$out = reg unload HKLM\IS_T 2>&1
Log "unload exit=$LASTEXITCODE $($out -join ' | ')"
Log "failures=$fail"
if ($fail -ne 0) { exit 1 }
