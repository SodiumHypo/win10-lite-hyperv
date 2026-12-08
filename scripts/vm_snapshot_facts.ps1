# Facts: checkpoint list + differencing chain of the test VM.
$out = 'D:\Programs\IsoMaker\work\vm_snapshot_facts.txt'
"=== $(Get-Date -Format s) ===" | Out-File $out -Encoding utf8
Get-VMSnapshot -VMName 'Win10LiteTest' | ForEach-Object {
    "snap: name=$($_.Name) id=$($_.Id) created=$($_.CreationTime) type=$($_.SnapshotType)"
} | Out-File $out -Append -Encoding utf8
foreach ($p in @('D:\Programs\IsoMaker\work\Win10LiteTest.vhdx',
                 'D:\Programs\IsoMaker\work\Win10LiteTest_4E8A8579-9AC6-4FC8-A7CE-8DA4816B8D55.avhdx')) {
    $v = Get-VHD -Path $p -ErrorAction SilentlyContinue
    if ($v) { "vhd: $($v.Path) type=$($v.VhdType) parent=$($v.ParentPath) size=$([math]::Round($v.FileSize/1GB,2))GB attached=$($v.Attached)" | Out-File $out -Append -Encoding utf8 }
    else { "vhd: $p NOT FOUND" | Out-File $out -Append -Encoding utf8 }
}
