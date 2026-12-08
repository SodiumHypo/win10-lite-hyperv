# Phase 8: convert 6 DISM-staged oem packages to inbox-style registration (mirror donor):
#  - DriverDatabase package keys: replace with donor's (drops OemPath host-path leak / oem flags)
#  - Services keys: replace with donor's (Owners=<inf>.inf)
#  - Windows\INF: inbox-named INFs; remove orphan oem1-6.inf
#  - driver nodes bound to ACPI devices: InfPath -> inbox inf name
# Then commit. Log: work\phase8_log.txt
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\IsoMaker'
$ml   = "$root\work\mount_lite"
$md   = "$root\work\mount_donor"
$log  = "$root\work\phase8_log.txt"
function Log($m) { $m | Out-File $log -Append -Encoding utf8 }

"=== Phase8 start $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
if (-not (Test-Path "$ml\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\install.wim" /Index:1 /MountDir:"$ml" | Out-File $log -Append -Encoding utf8
    Log "mount lite exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { exit 1 }
}
if (-not (Test-Path "$md\Windows\System32\config")) {
    dism /English /Mount-Image /ImageFile:"$root\work\donor_install.wim" /Index:2 /MountDir:"$md" /ReadOnly | Out-File $log -Append -Encoding utf8
    Log "mount donor exit=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { exit 1 }
}

$pkgs = @(
    @{ inf = 'wvmbus.inf';      repo = 'wvmbus.inf_amd64_6d3d752d31d60f91';      svc = 'vmbus' },
    @{ inf = 'wvmbushid.inf';   repo = 'wvmbushid.inf_amd64_6031f8c6d4e417e9';   svc = 'VMBusHID' },
    @{ inf = 'whyperkbd.inf';   repo = 'whyperkbd.inf_amd64_3f391f83cf30b5a1';   svc = 'hyperkbd' },
    @{ inf = 'wstorvsc.inf';    repo = 'wstorvsc.inf_amd64_1a21e15bf6d68325';    svc = 'storvsc' },
    @{ inf = 'wvmgid.inf';      repo = 'wvmgid.inf_amd64_2df5faf91ba9a2f6';      svc = 'vmgid' },
    @{ inf = 'wgencounter.inf'; repo = 'wgencounter.inf_amd64_57bd921e8830f5c2'; svc = 'gencounter' }
)

reg load HKLM\IS_LITE_SYS  "$ml\Windows\System32\config\SYSTEM" | Out-Null
reg load HKLM\IS_DONOR_SYS "$md\Windows\System32\config\SYSTEM" | Out-Null

foreach ($p in $pkgs) {
    $dp = "DriverDatabase\DriverPackages\$($p.repo)"
    reg delete "HKLM\IS_LITE_SYS\$dp" /f 2>$null | Out-Null
    reg copy "HKLM\IS_DONOR_SYS\$dp" "HKLM\IS_LITE_SYS\$dp" /s /f | Out-Null
    Log "pkg $($p.repo) copy exit=$LASTEXITCODE"
    reg delete "HKLM\IS_LITE_SYS\ControlSet001\Services\$($p.svc)" /f 2>$null | Out-Null
    reg copy "HKLM\IS_DONOR_SYS\ControlSet001\Services\$($p.svc)" "HKLM\IS_LITE_SYS\ControlSet001\Services\$($p.svc)" /s /f | Out-Null
    Log "svc $($p.svc) copy exit=$LASTEXITCODE"
    Copy-Item "$md\Windows\INF\$($p.inf)" "$ml\Windows\INF\$($p.inf)" -Force
    Log "inf $($p.inf) copied=$(Test-Path "$ml\Windows\INF\$($p.inf)")"
}

# orphan oem INFs from DISM staging (oem1-6); keep oem7+ (boot-generated, e.g. prnms009)
foreach ($i in 1..6) {
    $f = "$ml\Windows\INF\oem$i.inf"
    if (Test-Path $f) { Remove-Item $f -Force; Log "removed oem$i.inf" }
}

# fix InfPath on driver nodes already bound to ACPI devices
foreach ($dev in @{ d = 'VMBus'; inf = 'wvmbus.inf' }, @{ d = 'Hyper_V_Gen_Counter_V1'; inf = 'wgencounter.inf' }) {
    $q = @(reg query "HKLM\IS_LITE_SYS\ControlSet001\Enum\ACPI\$($dev.d)\0" /v Driver 2>$null)
    $line = $q | Where-Object { $_ -match 'REG_SZ' } | Select-Object -First 1
    if ($line -match 'REG_SZ\s+(\S+)') {
        $node = $Matches[1]
        reg add "HKLM\IS_LITE_SYS\ControlSet001\Control\Class\$node" /v InfPath /t REG_SZ /d $dev.inf /f | Out-Null
        Log "node $node InfPath -> $($dev.inf) exit=$LASTEXITCODE"
    } else { Log "no Driver value for $($dev.d)" }
}

# verify
foreach ($p in $pkgs) {
    $v = @(reg query "HKLM\IS_LITE_SYS\DriverDatabase\DriverPackages\$($p.repo)" /ve 2>$null)
    Log "verify $($p.repo): $(($v | Where-Object { $_ -match 'REG_SZ' }) -join ' ')"
}
reg unload HKLM\IS_LITE_SYS  | Out-Null
reg unload HKLM\IS_DONOR_SYS | Out-Null

dism /English /Unmount-Image /MountDir:"$ml" /Commit | Out-File $log -Append -Encoding utf8
Log "commit exit=$LASTEXITCODE"
Log "=== Phase8 done $(Get-Date -Format s) ==="
