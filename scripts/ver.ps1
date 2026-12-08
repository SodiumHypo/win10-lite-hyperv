$out = 'D:\Programs\IsoMaker\scripts\ver_out.txt'
"=== Lite ESD Index 1 detail ===" | Out-File $out -Encoding utf8
dism /English /Get-WimInfo /WimFile:"D:\Programs\IsoMaker\images\Win10Lite.esd" /Index:1 | Out-File $out -Append -Encoding utf8
"DONE" | Out-File $out -Append -Encoding utf8
