# Show Add-Type compiler errors for the RegPriv helper.
$src = Get-Content 'D:\Programs\IsoMaker\scripts\phase16_priv.ps1' -Raw
$m = [regex]::Match($src, "(?s)Add-Type -TypeDefinition @'\r?\n(.*?)\r?\n'@")
$code = $m.Groups[1].Value
try {
    Add-Type -TypeDefinition $code -ErrorAction Stop
    'ADDTYPE OK' | Out-File 'D:\Programs\IsoMaker\work\addtype_diag.txt' -Encoding utf8
} catch {
    $_ | Out-String | Out-File 'D:\Programs\IsoMaker\work\addtype_diag.txt' -Encoding utf8
    if ($_.Exception.InnerException) { $_.Exception.InnerException | Out-String | Out-File 'D:\Programs\IsoMaker\work\addtype_diag.txt' -Append -Encoding utf8 }
}
