# Phase 1 (Stage A): backup Lite hives, add 7 driver packages from donor DriverStore,
# then verify files + service keys + CDROM class key. Log: work\phase1_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$repo = "$root\work\mount_donor\Windows\System32\DriverStore\FileRepository"
$log  = "$root\work\phase1_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase1 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

# --- 0. backup Lite hives (rollback safety) ---
$cfg = "$ml\Windows\System32\config"
foreach ($h in 'SYSTEM', 'SOFTWARE') {
    $dst = "$root\work\backup_lite_$h"
    if (-not (Test-Path $dst)) {
        Copy-Item "$cfg\$h" $dst
        Log "backup $h -> $dst ($((Get-Item $dst).Length) bytes)"
    } else { Log "backup $h already exists, skip" }
}

# --- 1. Add-Driver per repo INF (no /Recurse, no /ForceUnsigned) ---
$infs = @(
    'wvmbus.inf_amd64_6d3d752d31d60f91\wvmbus.inf',
    'wvmbushid.inf_amd64_6031f8c6d4e417e9\wvmbushid.inf',
    'whyperkbd.inf_amd64_3f391f83cf30b5a1\whyperkbd.inf',
    'cdrom.inf_amd64_1dfbe3feec5cf192\cdrom.inf',
    'wstorvsc.inf_amd64_1a21e15bf6d68325\wstorvsc.inf',
    'wvmgid.inf_amd64_2df5faf91ba9a2f6\wvmgid.inf',
    'wgencounter.inf_amd64_57bd921e8830f5c2\wgencounter.inf'
)
$fail = 0
foreach ($inf in $infs) {
    $name = Split-Path $inf -Leaf
    Log "--- Add-Driver $name ---"
    dism /English /Image:"$ml" /Add-Driver /Driver:"$repo\$inf" | Out-File $log -Append -Encoding utf8
    Log "exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { $fail++ }
}
Log "Add-Driver failures: $fail / $($infs.Count)"

# --- 2. verify files in Lite mount ---
Log '--- file verification ---'
$files = @(
    'System32\drivers\vmbus.sys', 'System32\drivers\VMBusHID.sys',
    'System32\drivers\hyperkbd.sys', 'System32\drivers\cdrom.sys',
    'System32\drivers\storvsc.sys', 'System32\drivers\vmgid.sys',
    'System32\drivers\vmgencounter.sys', 'System32\vmbuspipe.dll'
)
foreach ($f in $files) {
    $ok = Test-Path "$ml\Windows\$f"
    Log "$f : $(if ($ok) {'OK'} else {'MISSING'})"
}

# --- 3. verify service keys + CDROM class key ---
reg load HKLM\IS_LITE_SYS "$cfg\SYSTEM" | Out-Null
Log '--- service verification ---'
foreach ($svc in 'vmbus', 'VMBusHID', 'hyperkbd', 'cdrom', 'storvsc', 'vmgid', 'gencounter') {
    Log "--- Services\$svc ---"
    reg query "HKLM\IS_LITE_SYS\ControlSet001\Services\$svc" 2>&1 | Out-File $log -Append -Encoding utf8
}
Log '--- Class\CDROM ---'
reg query "HKLM\IS_LITE_SYS\ControlSet001\Control\Class\{4d36e965-e325-11ce-bfc1-08002be10318}" 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_LITE_SYS | Out-Null
Log "unload exit=$LASTEXITCODE"
Log "=== Phase1 done $(Get-Date -Format s) ==="
