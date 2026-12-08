# Generic elevated PowerShell runner (reuses run_ps_elevated.py pattern).
# Usage: python run_elevated.py <script.ps1> [timeout_minutes]
import os
import sys
import win32event
import win32process
from win32com.shell import shell, shellcon

PS1 = os.path.abspath(sys.argv[1])
TIMEOUT_MIN = float(sys.argv[2]) if len(sys.argv) > 2 else 30.0

params = f'-NoProfile -ExecutionPolicy Bypass -File "{PS1}"'
info = shell.ShellExecuteEx(
    nShow=1,
    fMask=shellcon.SEE_MASK_NOCLOSEPROCESS,
    lpVerb="runas",
    lpFile="powershell.exe",
    lpParameters=params,
)
rc = win32event.WaitForSingleObject(info["hProcess"], int(TIMEOUT_MIN * 60000))
if rc == win32event.WAIT_TIMEOUT:
    print(f"TIMEOUT after {TIMEOUT_MIN} min; process still running (check its log)")
    sys.exit(2)
code = win32process.GetExitCodeProcess(info["hProcess"])
print("exit code:", code)
# propagate ps1 failure so && chains stop (previously always exited 0)
sys.exit(0 if code == 0 else 1)
