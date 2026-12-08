# Recover from hung phase16v2 (PID 40164 per transcript): kill it, unload hives,
# dismount DonorCtrl VHD, discard both WIM mounts (no image changes were made).
$out = 'D:\Programs\IsoMaker\work\cleanup_now.txt'
"=== cleanup $(Get-Date -Format s) ===" | Out-File $out -Encoding utf8
$p = Get-Process -Id 40164 -ErrorAction SilentlyContinue
if ($p) { Stop-Process -Id 40164 -Force; Start-Sleep -Seconds 2; "killed 40164" | Out-File $out -Append -Encoding utf8 }
else { "40164 already gone" | Out-File $out -Append -Encoding utf8 }
foreach ($h in 'IS_LITE_SYS','IS_CTRL_SYS','IS_DONOR_SYS') {
    $r = reg unload "HKLM\$h" 2>&1
    "unload $h exit=$LASTEXITCODE $($r -join ' | ')" | Out-File $out -Append -Encoding utf8
}
Dismount-VHD -Path 'D:\Programs\IsoMaker\work\DonorCtrl.vhdx' -ErrorAction SilentlyContinue
"vhd dismounted" | Out-File $out -Append -Encoding utf8
dism /English /Unmount-Image /MountDir:'D:\Programs\IsoMaker\work\mount_lite' /Discard | Out-File $out -Append -Encoding utf8
"lite discard exit=$LASTEXITCODE" | Out-File $out -Append -Encoding utf8
dism /English /Unmount-Image /MountDir:'D:\Programs\IsoMaker\work\mount_donor' /Discard | Out-File $out -Append -Encoding utf8
"donor discard exit=$LASTEXITCODE" | Out-File $out -Append -Encoding utf8
dism /English /Get-MountedWimInfo | Out-File $out -Append -Encoding utf8
