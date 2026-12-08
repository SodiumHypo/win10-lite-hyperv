<#
  One-command ISO rebuild for the Win10 Lite Hyper-V image.

  Stage A (now) : .\scripts\iso\rebuild.ps1
  Stage B (later): .\scripts\iso\rebuild.ps1 -Wim work\install.wim
  Both are the same command - the wrapper re-snapshots whatever WIM you give it,
  overwrites the ISO, refreshes BUILD.json and then re-verifies the result.

  Exit code 0 = ISO built and every hard gate passed.
#>
[CmdletBinding()]
param(
    [string]$Wim      = 'work\install.wim',
    [string]$Out      = 'work\out\Win10Lite-HyperV-x64.iso',
    [string]$Answer   = 'work\iso_build\autounattend.xml',
    [string]$Stage    = 'work\iso_build\stage',
    [string]$BuildJson = '',
    [string]$BootWim  = '',
    [switch]$SkipAnswer,
    [string]$ExtraSources = '',
    [string[]]$AddRoot = @(),
    [switch]$SkipVerify,
    [switch]$NoJoliet
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Push-Location $root
try {
    $py = 'D:\Software\Python\python.exe'
    if (-not (Test-Path $py)) { $py = (Get-Command python -ErrorAction Stop).Source }

    $build = Join-Path $root 'scripts\iso\build_iso.py'
    $verify = Join-Path $root 'scripts\iso\verify_iso.py'
    if (-not $BuildJson) {
        $BuildJson = Join-Path (Split-Path -Parent (Join-Path $root $Out)) 'BUILD.json'
    }

    $args = @($build,
              '--stage', $Stage,
              '--wim', $Wim,
              '--answer', $Answer,
              '--out', $Out,
              '--build-json', $BuildJson)
    if ($ExtraSources) { $args += @('--extra-sources', $ExtraSources) }
    if ($BootWim) { $args += @('--boot-wim', $BootWim) }
    if ($SkipAnswer) { $args += @('--skip-answer') }
    foreach ($f in $AddRoot) { $args += @('--add-root', $f) }
    if ($NoJoliet) { $args += @('--joliet', '0') }

    Write-Host "== build ==" -ForegroundColor Cyan
    & $py @args
    if ($LASTEXITCODE -ne 0) { throw "build_iso.py failed with exit code $LASTEXITCODE" }

    if (-not $SkipVerify) {
        Write-Host "== verify ==" -ForegroundColor Cyan
        $vargs = @($verify, '--iso', $Out, '--stage', $Stage, '--build-json', $BuildJson)
        if ($BootWim) { $vargs += @('--boot-wim', $BootWim) }
        if ($SkipAnswer) { $vargs += @('--no-answer') }
        & $py @vargs
        if ($LASTEXITCODE -ne 0) { throw "verify_iso.py failed with exit code $LASTEXITCODE" }
    }

    $iso = Get-Item $Out
    $sha = (Get-FileHash $Out -Algorithm SHA256).Hash.ToLower()
    Write-Host ""
    Write-Host ("ISO    : {0}" -f $iso.FullName)
    Write-Host ("size   : {0} bytes ({1:N1} MB)" -f $iso.Length, ($iso.Length / 1MB))
    Write-Host ("sha256 : {0}" -f $sha)
    Write-Host ("build  : {0}" -f $BuildJson)
}
finally {
    Pop-Location
}

