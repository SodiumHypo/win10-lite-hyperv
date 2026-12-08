# Phase 0 registry inventory: load offline SYSTEM hives (Lite + donor),
# dump Tier-relevant service keys and device class keys, then unload.
# Log: work\phase0_reg.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\phase0_reg.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase0 reg start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8

$liteHive = "$root\work\mount_lite\Windows\System32\config\SYSTEM"
$donorHive = "$root\work\mount_donor\Windows\System32\config\SYSTEM"

reg load HKLM\IS_LITE_SYS "$liteHive"  | Out-File $log -Append -Encoding utf8
Log "load lite exit=$LASTEXITCODE"
reg load HKLM\IS_DONOR_SYS "$donorHive" | Out-File $log -Append -Encoding utf8
Log "load donor exit=$LASTEXITCODE"

$services = @(
    'cdrom', 'hidclass', 'hidparse', 'mshidkmdf', 'mouhid', 'mouclass',
    'kbdhid', 'kbdclass', 'storflt', 'vmbus', 'storvsc',
    'vmicheartbeat', 'vmicshutdown', 'vmictimesync', 'vmicguestinterface',
    'vmickvpexchange', 'vmicvss', 'icsvc'
)
$classes = @{
    'CDROM'    = '{4d36e965-e325-11ce-bfc1-08002be10318}'
    'HIDClass' = '{745a17a0-74d3-11d0-b6fe-00a0c90f57da}'
    'Mouse'    = '{4d36e96f-e325-11ce-bfc1-08002be10318}'
    'Keyboard' = '{4d36e96b-e325-11ce-bfc1-08002be10318}'
}

foreach ($side in 'LITE', 'DONOR') {
    Log "`n########## $side ##########"
    Log '--- Select (current control set) ---'
    reg query "HKLM\IS_${side}_SYS\Select" | Out-File $log -Append -Encoding utf8
    foreach ($svc in $services) {
        Log "--- Services\$svc ---"
        reg query "HKLM\IS_${side}_SYS\ControlSet001\Services\$svc" 2>&1 | Out-File $log -Append -Encoding utf8
    }
    foreach ($name in $classes.Keys) {
        $guid = $classes[$name]
        Log "--- Class\$name $guid ---"
        reg query "HKLM\IS_${side}_SYS\ControlSet001\Control\Class\$guid" 2>&1 | Out-File $log -Append -Encoding utf8
    }
}

reg unload HKLM\IS_LITE_SYS  | Out-File $log -Append -Encoding utf8
Log "unload lite exit=$LASTEXITCODE"
reg unload HKLM\IS_DONOR_SYS | Out-File $log -Append -Encoding utf8
Log "unload donor exit=$LASTEXITCODE"
Log "=== Phase0 reg done $(Get-Date -Format s) ==="
