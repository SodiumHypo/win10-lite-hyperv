# validate_answer.ps1 - ask DISM which component/setting the answer file fails on.
# 1) confirm what autounattend.xml actually sits in each ISO (root, both namespaces)
# 2) run DISM /Apply-Unattend against a scratch copy of install.wim for the original and the
#    fixed answer file: DISM names the offending component/setting explicitly.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\DSHUReverse\IsoMaker'
$outDir = Join-Path $root 'work\harness'
$log = Join-Path $outDir 'answer_validate.log'
$scratch = Join-Path $outDir '_scratch'
$wimSrc = Join-Path $root 'work\install.wim'
$wimTest = Join-Path $scratch 'unattend_test.wim'
$mountDir = Join-Path $root 'work\mount_unattend'
$fixed = Join-Path $outDir 'autounattend_fixed.xml'
$orig = Join-Path $root 'work\iso_build\autounattend.xml'
$isos = @(
    @{ tag = 'official'; path = (Join-Path $root 'work\out\Win10Lite-HyperV-x64.iso') },
    @{ tag = 'test1'; path = (Join-Path $root 'work\out\Win10Lite-test1.iso') }
)
function Log($m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Add-Content -LiteralPath $log -Value $line -Encoding UTF8 }
function Sha([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
"=== answer validate $(Get-Date -Format s) ===" | Out-File $log -Encoding UTF8
New-Item -ItemType Directory -Path $scratch -Force | Out-Null
Log "orig  xml sha=$(Sha $orig)"
Log "fixed xml sha=$(Sha $fixed)"

# ---- 1. what is inside each ISO
foreach ($i in $isos) {
    if (-not (Test-Path -LiteralPath $i.path)) { Log "iso $($i.tag) missing"; continue }
    $img = $null
    try {
        $img = Mount-DiskImage -ImagePath $i.path -Access ReadOnly -Passthru -ErrorAction Stop
        $dl = ($img | Get-Volume).DriveLetter
        $xml = "${dl}:\autounattend.xml"
        $h = Sha $xml
        $which = if ($h -eq (Sha $fixed)) { 'FIXED' } elseif ($h -eq (Sha $orig)) { 'ORIGINAL' } else { 'unknown' }
        Log "iso $($i.tag): root xml sha=$h -> $which"
    } catch { Log "iso $($i.tag) mount failed: $($_.Exception.Message)" }
    finally { if ($img) { Dismount-DiskImage -ImagePath $i.path -ErrorAction SilentlyContinue } }
}

# ---- 2. DISM /Apply-Unattend validation on a scratch copy
if (-not (Test-Path -LiteralPath $wimTest)) { Copy-Item -LiteralPath $wimSrc -Destination $wimTest -Force; Log "scratch wim copied: $([math]::Round((Get-Item $wimTest).Length/1GB,2))GB" }
if (-not (Test-Path -LiteralPath $mountDir)) { New-Item -ItemType Directory -Path $mountDir -Force | Out-Null }
if (Test-Path -LiteralPath (Join-Path $mountDir 'Windows')) { & dism /English /Unmount-Image "/MountDir:$mountDir" /Discard 2>&1 | Out-File $log -Append -Encoding utf8 }
& dism /English /Mount-Image "/ImageFile:$wimTest" /Index:1 "/MountDir:$mountDir" 2>&1 | Out-File $log -Append -Encoding utf8
if ($LASTEXITCODE -ne 0) { Log "FATAL mount scratch wim exit=$LASTEXITCODE" } else {
    Log 'scratch wim mounted RW'
    foreach ($cand in @(@{ tag = 'original'; file = $orig }, @{ tag = 'fixed'; file = $fixed })) {
        Log "--- Apply-Unattend [$($cand.tag)] ---"
        $r = & dism /English "/Image:$mountDir" "/Apply-Unattend:$($cand.file)" 2>&1
        $code = $LASTEXITCODE
        foreach ($l in $r) { Log "  dism| $l" }
        Log "Apply-Unattend [$($cand.tag)] exit=$code"
    }
    & dism /English /Unmount-Image "/MountDir:$mountDir" /Discard 2>&1 | Out-File $log -Append -Encoding utf8
    Log "unmount exit=$LASTEXITCODE"
}
Log '=== done ==='