# Capture VM screen via native CIM (root\virtualization\v2), dump raw bytes,
# then convert to PNG with Python. Log: work\thumb_log.txt
# Actual signature (introspected): TargetSystem(ref), WidthPixels/HeightPixels(u16), ImageData(u8[]).
$ErrorActionPreference = 'Stop'
$root = 'D:\Programs\IsoMaker'
$log  = "$root\work\thumb_log.txt"
$ns   = 'root\virtualization\v2'

try {
    $vm  = Get-CimInstance -Namespace $ns -ClassName Msvm_ComputerSystem -Filter "ElementName='Win10LiteTest'"
    $svc = Get-CimInstance -Namespace $ns -ClassName Msvm_VirtualSystemManagementService
    $r = Invoke-CimMethod -InputObject $svc -MethodName GetVirtualSystemThumbnailImage -Arguments @{
        TargetSystem = $vm; WidthPixels = [uint16]800; HeightPixels = [uint16]600
    }
    if ($r.ReturnValue -ne 0) { "WMI ReturnValue=$($r.ReturnValue)" | Out-File $log -Encoding utf8; exit 1 }
    [IO.File]::WriteAllBytes("$root\work\thumb.raw", [byte[]]$r.ImageData)
    "raw bytes: $($r.ImageData.Count)" | Out-File $log -Encoding utf8
    python -I -X utf8 "$root\scripts\vm_thumbnail.py" 2>&1 | Out-File $log -Append -Encoding utf8
} catch {
    "ERROR: $_" | Out-File $log -Encoding utf8
    exit 1
}
