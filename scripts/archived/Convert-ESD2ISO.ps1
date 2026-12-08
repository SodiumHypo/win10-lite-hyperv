<#
.SYNOPSIS
    Convert a single-index ESD to a bootable ISO (semi-auto / manual fallback).
#>

# ===================== USER CONFIG =====================
$EsdPath = "D:\Downloads\win10simplified\19044.2728entN.esd"
$WorkDir = "D:\Downloads\win10simplified\ISO_Work"
# =======================================================

if (-NOT ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")) {
    Write-Error "Please run this script as Administrator."
    Pause; Exit
}

if (-NOT (Test-Path -LiteralPath $EsdPath)) {
    Write-Error "ESD not found: $EsdPath"
    Pause; Exit
}

if (-NOT (Test-Path -LiteralPath $WorkDir)) { New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null }
$WimPath = Join-Path $WorkDir "install.wim"

Write-Host "`n=== Step 1: Query ESD index info ===" -ForegroundColor Cyan
$wimInfo = dism /Get-WimInfo /WimFile:"$EsdPath" 2>&1
$wimInfo | Write-Host

$selectedIndex = $null
foreach ($line in $wimInfo) {
    if ($line -match "Index: (\d+)") {
        $idx = [int]$matches[1]
        if ($line -match "Enterprise|entN") { $selectedIndex = $idx; break }
        if (-not $selectedIndex) { $selectedIndex = $idx }
    }
}
if (-not $selectedIndex) { $selectedIndex = 1 }
Write-Host "`nUsing index [$selectedIndex] for export." -ForegroundColor Green

Write-Host "`n=== Step 2: Export ESD to WIM (this may take a while) ===" -ForegroundColor Cyan
& dism /Export-Image /SourceImageFile:"$EsdPath" /SourceIndex:$selectedIndex /DestinationImageFile:"$WimPath" /Compress:max /CheckIntegrity

if (-NOT (Test-Path -LiteralPath $WimPath)) {
    Write-Error "WIM export failed. Check DISM output above."
    Pause; Exit
}
Write-Host "WIM exported to: $WimPath" -ForegroundColor Green

# ===================== Detect oscdimg =====================
Write-Host "`n=== Step 3: Try to build bootable ISO ===" -ForegroundColor Cyan

$oscdimgExe = $null
$cmd = Get-Command "oscdimg.exe" -ErrorAction SilentlyContinue
if ($cmd) { $oscdimgExe = $cmd.Source }

if (-NOT $oscdimgExe) {
    $adkPaths = @(
        "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe",
        "${env:ProgramFiles}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"
    )
    foreach ($p in $adkPaths) { if (Test-Path $p) { $oscdimgExe = $p; break } }
}

if ($oscdimgExe) {
    Write-Host "Found oscdimg: $oscdimgExe" -ForegroundColor Green
    Write-Host "`nYou need an official Windows 10 ISO as the shell (for boot files)." -ForegroundColor Yellow
    $ShellIsoPath = Read-Host "Enter full path to official ISO (or press Enter to skip and do it manually)"

    if ($ShellIsoPath -and (Test-Path -LiteralPath $ShellIsoPath)) {
        Write-Host "`nMounting shell ISO..." -ForegroundColor Gray
        $diskImage = Mount-DiskImage -ImagePath $ShellIsoPath -PassThru -ErrorAction Stop
        $driveLetter = ($diskImage | Get-Volume).DriveLetter
        if (-not $driveLetter) { Start-Sleep -Milliseconds 800; $driveLetter = ($diskImage | Get-Volume).DriveLetter }

        if ($driveLetter) {
            $sourcesFolder = "${driveLetter}:\sources"
            $targetWim = Join-Path $sourcesFolder "install.wim"
            $targetEsd = Join-Path $sourcesFolder "install.esd"

            if (Test-Path $targetWim) { Remove-Item $targetWim -Force }
            if (Test-Path $targetEsd) { Remove-Item $targetEsd -Force }
            Copy-Item -LiteralPath $WimPath -Destination $targetWim -Force

            $isoOutPath = Join-Path $WorkDir "Win10_Simplified.iso"
            $bootData = "2#p0,e,b${driveLetter}:\boot\etfsboot.com#pEF,e,b${driveLetter}:\efi\microsoft\boot\efisys.bin"
            $oscdimgArgs = @("-m","-o","-u2","-udfver102","-bootdata:$bootData","${driveLetter}:\",$isoOutPath)

            Write-Host "`nCalling oscdimg to rebuild ISO..." -ForegroundColor Cyan
            $proc = Start-Process -FilePath $oscdimgExe -ArgumentList $oscdimgArgs -Wait -PassThru -NoNewWindow
            Dismount-DiskImage -ImagePath $ShellIsoPath -ErrorAction SilentlyContinue

            if ($proc.ExitCode -eq 0 -and (Test-Path $isoOutPath)) {
                Write-Host "`nDONE! ISO generated: $isoOutPath" -ForegroundColor Green
            } else {
                Write-Warning "oscdimg failed. Please use UltraISO to replace WIM manually."
            }
        } else {
            Dismount-DiskImage -ImagePath $ShellIsoPath -ErrorAction SilentlyContinue
            Write-Warning "Could not get drive letter of shell ISO."
        }
    } else {
        Write-Host "Skipped auto-build. Follow manual steps below." -ForegroundColor Yellow
    }
} else {
    Write-Host "oscdimg.exe not found (Windows ADK component). Follow manual steps below." -ForegroundColor Yellow
}

# ===================== Manual fallback =====================
Write-Host @"

============================================================
MANUAL FINISH STEPS (if auto-build skipped or oscdimg missing)

Your WIM is ready at:
  $WimPath

Use UltraISO / AnyBurn:
1. Open an official Windows 10 ISO with UltraISO.
2. Go to sources folder, delete install.wim or install.esd.
3. Drag the generated install.wim into sources folder.
4. Save as a new ISO file.

Then mount this new ISO in Hyper-V (choose Generation 1).
============================================================
"@ -ForegroundColor Cyan

Pause