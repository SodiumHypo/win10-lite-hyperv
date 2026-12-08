# Phase 2 (Stage B): restore Integration Services into Lite WIM.
# Files: icsvc.dll + vmictimeprovider.dll (+zh-CN MUI). vmbuspipe.dll already via wvmbus.inf.
# Registry: copy 5 vmic service keys (drop Enum), svchost groups, W32Time VMICTimeProvider.
# Then commit. Log: work\phase2_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$md   = "$root\work\mount_donor"
$wim  = "$root\work\install.wim"
$log  = "$root\work\phase2_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase2 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

# --- 0. ensure mounts (idempotent) ---
if (-not (Test-Path "$ml\Windows\System32\config")) {
    Log 'remounting lite RW'
    dism /English /Mount-Image /ImageFile:"$wim" /Index:1 /MountDir:"$ml" | Out-File $log -Append -Encoding utf8
    Log "mount lite exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { Log 'FATAL: lite mount failed'; exit 1 }
}
if (-not (Test-Path "$md\Windows\System32\config")) {
    Log 'remounting donor RO'
    dism /English /Mount-Image /ImageFile:"$root\work\donor_install.wim" /Index:2 /MountDir:"$md" /ReadOnly | Out-File $log -Append -Encoding utf8
    Log "mount donor exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { Log 'FATAL: donor mount failed'; exit 1 }
}

# --- 1. copy IS files ---
Log '--- file copy ---'
$files = @(
    'System32\icsvc.dll',
    'System32\vmictimeprovider.dll',
    'System32\zh-CN\icsvc.dll.mui',
    'System32\zh-CN\vmictimeprovider.dll.mui'
)
foreach ($f in $files) {
    $src = "$md\Windows\$f"; $dst = "$ml\Windows\$f"
    if (Test-Path $src) {
        Copy-Item $src $dst -Force
        Log "$f : copied=$(Test-Path $dst)"
    } else { Log "$f : SOURCE MISSING (skip)" }
}

# --- 2. registry ---
$lc = "$ml\Windows\System32\config"
$dc = "$md\Windows\System32\config"
reg load HKLM\IS_LITE_SYS  "$lc\SYSTEM"   | Out-Null
reg load HKLM\IS_LITE_SW   "$lc\SOFTWARE" | Out-Null
reg load HKLM\IS_DONOR_SYS "$dc\SYSTEM"   | Out-Null
Log 'hives loaded'

$svcs = 'vmicheartbeat', 'vmicshutdown', 'vmictimesync', 'vmicguestinterface', 'vmickvpexchange'
foreach ($svc in $svcs) {
    reg copy "HKLM\IS_DONOR_SYS\ControlSet001\Services\$svc" "HKLM\IS_LITE_SYS\ControlSet001\Services\$svc" /s /f | Out-Null
    Log "copy $svc exit=$LASTEXITCODE"
    reg delete "HKLM\IS_LITE_SYS\ControlSet001\Services\$svc\Enum" /f 2>$null | Out-Null
    Log "drop Enum $svc exit=$LASTEXITCODE (nonzero ok if absent)"
}

# svchost groups (only vmic members; do NOT import donor's full lists)
$swKey = 'HKLM\IS_LITE_SW\Microsoft\Windows NT\CurrentVersion\Svchost'
reg add $swKey /v ICService /t REG_MULTI_SZ /d 'vmicheartbeat' /f | Out-Null
Log "ICService exit=$LASTEXITCODE"
reg add $swKey /v LocalSystemNetworkRestricted /t REG_MULTI_SZ /d 'vmickvpexchange\0vmicshutdown\0vmicguestinterface' /f | Out-Null
Log "LocalSystemNetworkRestricted exit=$LASTEXITCODE"
# append vmictimesync to existing LocalServiceNetworkRestricted
$psPath = 'HKLM:\IS_LITE_SW\Microsoft\Windows NT\CurrentVersion\Svchost'
$cur = (Get-ItemProperty -Path $psPath -Name LocalServiceNetworkRestricted).LocalServiceNetworkRestricted
if ($cur -notcontains 'vmictimesync') {
    Set-ItemProperty -Path $psPath -Name LocalServiceNetworkRestricted -Value (@($cur) + 'vmictimesync') -Type MultiString
    Log 'vmictimesync appended to LocalServiceNetworkRestricted'
} else { Log 'vmictimesync already in group' }

# W32Time VMICTimeProvider (only if both sides have W32Time)
reg query 'HKLM\IS_LITE_SYS\ControlSet001\Services\W32Time' >$null 2>&1
$liteW32 = $LASTEXITCODE -eq 0
reg query 'HKLM\IS_DONOR_SYS\ControlSet001\Services\W32Time\TimeProviders\VMICTimeProvider' >$null 2>&1
$donorProv = $LASTEXITCODE -eq 0
Log "W32Time: lite=$liteW32 donorProvider=$donorProv"
if ($liteW32 -and $donorProv) {
    reg copy 'HKLM\IS_DONOR_SYS\ControlSet001\Services\W32Time\TimeProviders\VMICTimeProvider' 'HKLM\IS_LITE_SYS\ControlSet001\Services\W32Time\TimeProviders\VMICTimeProvider' /s /f | Out-Null
    Log "VMICTimeProvider copy exit=$LASTEXITCODE"
}

# --- 3. verify ---
Log '--- verification ---'
foreach ($svc in $svcs) {
    reg query "HKLM\IS_LITE_SYS\ControlSet001\Services\$svc\Parameters" /v ServiceDll >$null 2>&1
    Log "$svc ServiceDll: $(if ($LASTEXITCODE -eq 0) {'OK'} else {'MISSING'})"
}
foreach ($f in $files) { Log "$f : $(if (Test-Path "$ml\Windows\$f") {'OK'} else {'MISSING'})" }

reg unload HKLM\IS_LITE_SYS  | Out-Null
reg unload HKLM\IS_LITE_SW   | Out-Null
reg unload HKLM\IS_DONOR_SYS | Out-Null
Log 'hives unloaded'

# --- 4. commit ---
Log '--- Unmount-Image /Commit ---'
dism /English /Unmount-Image /MountDir:"$ml" /Commit | Out-File $log -Append -Encoding utf8
Log "commit exit=$LASTEXITCODE"
Log "=== Phase2 done $(Get-Date -Format s) ==="
