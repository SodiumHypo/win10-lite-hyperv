# diagnose_iso_answer.ps1 - why did setup reject autounattend.xml in the windowsPE pass?
# Inventories the components the answer file references in (a) the ISO's boot images and
# (b) the Lite install.wim, by looking for their WinSxS manifests. Also confirms the ISO's
# root autounattend.xml matches the built copy.
$ErrorActionPreference = 'Continue'
$root = 'D:\Programs\DSHUReverse\IsoMaker'
$iso = Join-Path $root 'work\out\Win10Lite-HyperV-x64.iso'
$builtXml = Join-Path $root 'work\iso_build\autounattend.xml'
$outDir = Join-Path $root 'work\harness'
$log = Join-Path $outDir 'iso_answer_diag.log'
$rep = Join-Path $outDir 'iso_answer_diag.json'
$bootMount = Join-Path $root 'work\mount_isoboot'
$wimMount = Join-Path $root 'work\mount_isowim'
$xmlMount = Join-Path $root 'work\mount_isofs'
function Log($m) { $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Add-Content -LiteralPath $log -Value $line -Encoding UTF8 }
function Sha([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
"=== iso answer diag $(Get-Date -Format s) ===" | Out-File $log -Encoding UTF8

# components referenced by the answer file -> manifest prefix to look for
$components = [ordered]@{
    'Microsoft-Windows-Setup'                  = 'microsoft-windows-setup_'
    'Microsoft-Windows-International-Core-WinPE' = 'microsoft-windows-international-core-winpe_'
    'Microsoft-Windows-Deployment'             = 'microsoft-windows-deployment_'
    'Microsoft-Windows-Shell-Setup'            = 'microsoft-windows-shell-setup_'
    'Microsoft-Windows-International-Core'     = 'microsoft-windows-international-core_'
}
$report = [ordered]@{ iso = [ordered]@{ path = $iso; sha256 = (Sha $iso) }; built_xml = [ordered]@{ path = $builtXml; sha256 = (Sha $builtXml) }; iso_root_xml = $null; images = @() }

if (-not (Test-Path -LiteralPath $xmlMount)) { New-Item -ItemType Directory -Path $xmlMount -Force | Out-Null }
$img = $null
try {
    $img = Mount-DiskImage -ImagePath $iso -Access ReadOnly -Passthru -ErrorAction Stop
    $vol = $img | Get-Volume
    $dl = $vol.DriveLetter
    Log "ISO mounted at ${dl}:"
    $report.iso.drive = "${dl}:"
    $rootXml = "${dl}:\autounattend.xml"
    $report.iso_root_xml = [ordered]@{ path = $rootXml; exists = (Test-Path -LiteralPath $rootXml); sha256 = (Sha $rootXml); matches_built = ((Sha $rootXml) -eq (Sha $builtXml)) }
    Log "iso root autounattend: exists=$($report.iso_root_xml.exists) matches_built=$($report.iso_root_xml.matches_built)"

    # boot images present on the ISO
    foreach ($bi in @('sources\boot.wim', 'sources\install.wim', 'sources\install.esd')) {
        $p = "${dl}:\$bi"
        $e = Test-Path -LiteralPath $p
        Log "iso contains $bi = $e$(if ($e) { " size=$((Get-Item -LiteralPath $p).Length)" })"
    }

    # inventory a mounted image's manifests for the referenced components
    function Inventory([string]$imgFile, [int]$index, [string]$mountDir, [string]$label) {
        $row = [ordered]@{ label = $label; image = $imgFile; index = $index; mounted = $false; manifests = @() }
        if (-not (Test-Path -LiteralPath $mountDir)) { New-Item -ItemType Directory -Path $mountDir -Force | Out-Null }
        if (Test-Path -LiteralPath (Join-Path $mountDir 'Windows')) { & dism /English /Unmount-Image "/MountDir:$mountDir" /Discard 2>&1 | Out-File $log -Append -Encoding utf8 }
        & dism /English /Mount-Image "/ImageFile:$imgFile" "/Index:$index" "/MountDir:$mountDir" /ReadOnly 2>&1 | Out-File $log -Append -Encoding utf8
        if ($LASTEXITCODE -ne 0) { Log "[$label] mount failed exit=$LASTEXITCODE"; return $row }
        $row.mounted = $true
        $man = Join-Path $mountDir 'Windows\WinSxS\Manifests'
        $all = @()
        if (Test-Path -LiteralPath $man) { $all = @(Get-ChildItem -LiteralPath $man -Filter '*.manifest' -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) }
        $row.manifest_count = $all.Count
        foreach ($name in $components.Keys) {
            $pat = $components[$name]
            $hit = @($all | Where-Object { $_ -match [regex]::Escape($pat) })
            $row.manifests += [ordered]@{ component = $name; match = $pat; found = ($hit.Count -gt 0); manifests = @($hit | Select-Object -First 3) }
        }
        & dism /English /Unmount-Image "/MountDir:$mountDir" /Discard 2>&1 | Out-File $log -Append -Encoding utf8
        Log "[$label] unmounted exit=$LASTEXITCODE"
        return $row
    }

    if (Test-Path -LiteralPath "${dl}:\sources\boot.wim") {
        $report.images += (Inventory "${dl}:\sources\boot.wim" 1 $bootMount 'ISO boot.wim idx1 (WinPE)')
        $report.images += (Inventory "${dl}:\sources\boot.wim" 2 $bootMount 'ISO boot.wim idx2 (Setup)')
    }
    if (Test-Path -LiteralPath "${dl}:\sources\install.wim") {
        $report.images += (Inventory "${dl}:\sources\install.wim" 1 $wimMount 'ISO install.wim idx1 (Lite OS)')
    }
} catch {
    Log "FATAL: $($_.Exception.Message)"
} finally {
    if ($img) { Dismount-DiskImage -ImagePath $iso -ErrorAction SilentlyContinue; Log 'ISO dismounted' }
}
[IO.File]::WriteAllText($rep, ($report | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
Log "report -> $rep"
foreach ($im in $report.images) {
    Log "--- $($im.label) mounted=$($im.mounted) manifests=$($im.manifest_count)"
    foreach ($m in $im.manifests) { Log ("    {0,-44} found={1} {2}" -f $m.component, $m.found, (($m.manifests) -join ';')) }
}
Log '=== done ==='