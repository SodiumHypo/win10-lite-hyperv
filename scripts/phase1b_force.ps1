# Phase 1b: retry 6 boot-critical driver packages with /ForceUnsigned
# (DISM offline cross-build signature check limitation; binaries are genuine MS WHQL).
# Verification uses reg query exit codes (locale-independent). Log: work\phase1b_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$repo = "$root\work\mount_donor\Windows\System32\DriverStore\FileRepository"
$log  = "$root\work\phase1b_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase1b start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

$infs = @(
    'wvmbus.inf_amd64_6d3d752d31d60f91\wvmbus.inf',
    'wvmbushid.inf_amd64_6031f8c6d4e417e9\wvmbushid.inf',
    'whyperkbd.inf_amd64_3f391f83cf30b5a1\whyperkbd.inf',
    'wstorvsc.inf_amd64_1a21e15bf6d68325\wstorvsc.inf',
    'wvmgid.inf_amd64_2df5faf91ba9a2f6\wvmgid.inf',
    'wgencounter.inf_amd64_57bd921e8830f5c2\wgencounter.inf'
)
$fail = 0
foreach ($inf in $infs) {
    $name = Split-Path $inf -Leaf
    Log "--- Add-Driver /ForceUnsigned $name ---"
    dism /English /Image:"$ml" /Add-Driver /Driver:"$repo\$inf" /ForceUnsigned | Out-File $log -Append -Encoding utf8
    Log "exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { $fail++ }
}
Log "failures: $fail / $($infs.Count)"

# --- file verification ---
Log '--- file verification ---'
$files = @(
    'System32\drivers\vmbus.sys', 'System32\drivers\VMBusHID.sys',
    'System32\drivers\hyperkbd.sys', 'System32\drivers\storvsc.sys',
    'System32\drivers\vmgid.sys', 'System32\drivers\vmgencounter.sys',
    'System32\vmbuspipe.dll'
)
foreach ($f in $files) {
    Log "$f : $(if (Test-Path "$ml\Windows\$f") {'OK'} else {'MISSING'})"
}

# --- service verification by exit code ---
reg load HKLM\IS_LITE_SYS "$ml\Windows\System32\config\SYSTEM" | Out-Null
Log '--- service verification (exit-code based) ---'
foreach ($svc in 'vmbus', 'VMBusHID', 'hyperkbd', 'cdrom', 'storvsc', 'vmgid', 'gencounter') {
    $out = reg query "HKLM\IS_LITE_SYS\ControlSet001\Services\$svc" 2>&1
    Log "Services\$svc : $(if ($LASTEXITCODE -eq 0) {'PRESENT'} else {'ABSENT'})"
    if ($LASTEXITCODE -eq 0) { $out | Out-File $log -Append -Encoding utf8 }
}
reg query "HKLM\IS_LITE_SYS\ControlSet001\Control\Class\{4d36e965-e325-11ce-bfc1-08002be10318}" >$null 2>&1
Log "Class\CDROM : $(if ($LASTEXITCODE -eq 0) {'PRESENT'} else {'ABSENT'})"
reg unload HKLM\IS_LITE_SYS | Out-Null
Log "unload exit=$LASTEXITCODE"
Log "=== Phase1b done $(Get-Date -Format s) ==="
