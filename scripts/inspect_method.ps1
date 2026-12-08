# Introspect actual WMI method signature (facts over guesses).
$cls = Get-CimClass -Namespace 'root\virtualization\v2' -ClassName Msvm_VirtualSystemManagementService
$m = $cls.CimClassMethods['GetVirtualSystemThumbnailImage']
$m.Parameters | ForEach-Object { "$($_.Name) : $($_.CimType) : $($_.Qualifiers['IN'].Value)/$($_.Qualifiers['OUT'].Value)" } |
    Out-File 'D:\Programs\IsoMaker\work\method_sig.txt' -Encoding utf8
