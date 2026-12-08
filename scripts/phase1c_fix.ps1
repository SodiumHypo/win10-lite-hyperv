# Phase 1c: fix Stage A root causes in Lite WIM:
#  1) add the 2 component catalogs that sign our drivers (CI boot-time verification)
#  2) copy CDROM class key (PnP class-not-configurable fix)
#  3) copy storvsc Parameters (BusType etc.)
# Then commit. Log: work\phase1c_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$md   = "$root\work\mount_donor"
$wim  = "$root\work\install.wim"
$log  = "$root\work\phase1c_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase1c start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

if (-not (Test-Path "$ml\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$wim" /Index:1 /MountDir:"$ml" | Out-File $log -Append -Encoding utf8
    Log "mount lite exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { Log 'FATAL: mount failed'; exit 1 }
}
if (-not (Test-Path "$md\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\donor_install.wim" /Index:2 /MountDir:"$md" /ReadOnly | Out-File $log -Append -Encoding utf8
    Log "mount donor exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { Log 'FATAL: donor mount failed'; exit 1 }
}

# --- 1. catalogs ---
$cr = 'System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}'
$cats = @(
    'Microsoft-Windows-Client-Features-Package04~31bf3856ad364e35~amd64~~10.0.18362.387.cat',
    'Microsoft-Windows-Client-Desktop-Required-Package0110~31bf3856ad364e35~amd64~~10.0.18362.418.cat'
)
foreach ($c in $cats) {
    New-Item -ItemType Directory -Force -Path "$ml\Windows\$cr" | Out-Null
    Copy-Item "$md\Windows\$cr\$c" "$ml\Windows\$cr\$c" -Force
    Log "cat $c copied=$(Test-Path "$ml\Windows\$cr\$c")"
}

# --- 2+3. registry ---
reg load HKLM\IS_LITE_SYS  "$ml\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_DONOR_SYS "$md\Windows\System32\config\SYSTEM" | Out-Null
reg copy 'HKLM\IS_DONOR_SYS\ControlSet001\Control\Class\{4d36e965-e325-11ce-bfc1-08002be10318}' 'HKLM\IS_LITE_SYS\ControlSet001\Control\Class\{4d36e965-e325-11ce-bfc1-08002be10318}' /s /f | Out-Null
Log "CDROM class copy exit=$LASTEXITCODE"
reg copy 'HKLM\IS_DONOR_SYS\ControlSet001\Services\storvsc\Parameters' 'HKLM\IS_LITE_SYS\ControlSet001\Services\storvsc\Parameters' /s /f | Out-Null
Log "storvsc Parameters copy exit=$LASTEXITCODE"
reg query 'HKLM\IS_LITE_SYS\ControlSet001\Control\Class\{4d36e965-e325-11ce-bfc1-08002be10318}' /v Class 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_LITE_SYS  | Out-Null
reg unload HKLM\IS_DONOR_SYS | Out-Null

# --- commit ---
dism /English /Unmount-Image /MountDir:"$ml" /Commit | Out-File $log -Append -Encoding utf8
Log "commit exit=$LASTEXITCODE"
Log "=== Phase1c done $(Get-Date -Format s) ==="
