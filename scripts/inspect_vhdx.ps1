# Facts: mount test VHDX read-only, list disk/partition/volume letters, dismount.
$root = 'D:\Programs\IsoMaker'
$log = "$root\work\vhdx_inspect.txt"
try {
    $vhd = Mount-VHD -Path "$root\work\Win10LiteTest.vhdx" -ReadOnly -Passthru -ErrorAction Stop
} catch {
    "MOUNT FAILED: $_" | Out-File $log -Encoding utf8
    exit 1
}
$disk = $vhd | Get-Disk
"disk=$($disk.Number) partitionstyle=$($disk.PartitionStyle) operational=$($disk.OperationalStatus)" | Out-File $log -Encoding utf8
$disk | Get-Partition | ForEach-Object {
    "part=$($_.PartitionNumber) type=$($_.Type) letter=$($_.DriveLetter) size=$($_.Size) active=$($_.IsActive)" | Out-File $log -Append -Encoding utf8
}
$disk | Get-Partition | Get-Volume | ForEach-Object {
    "vol letter=$($_.DriveLetter) fs=$($_.FileSystem) label=$($_.FileSystemLabel)" | Out-File $log -Append -Encoding utf8
}
Dismount-VHD -Path "$root\work\Win10LiteTest.vhdx"
'done' | Out-File $log -Append -Encoding utf8
