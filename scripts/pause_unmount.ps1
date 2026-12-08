# Pause hygiene: unmount donor RO mount (resume scripts remount on demand).
dism /English /Unmount-Image /MountDir:'D:\Programs\IsoMaker\work\mount_donor' /Discard |
    Out-File 'D:\Programs\IsoMaker\work\pause_unmount.txt' -Encoding utf8
"exit=$LASTEXITCODE" | Out-File 'D:\Programs\IsoMaker\work\pause_unmount.txt' -Append -Encoding utf8
