# List all VMs + integration service status (is host VMBus offering functional for others?).
$out = 'D:\Programs\IsoMaker\work\host_vms.txt'
Get-VM | ForEach-Object {
    "$($_.Name) | $($_.State) | Gen=$($_.Generation) | Ver=$($_.Version)" | Out-File $out -Append -Encoding utf8
    Get-VMIntegrationService -VMName $_.Name | ForEach-Object {
        "    $($_.Name): enabled=$($_.Enabled) primary=$($_.PrimaryStatusDescription)" | Out-File $out -Append -Encoding utf8
    }
}
'done' | Out-File $out -Append -Encoding utf8
