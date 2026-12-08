# Donor vmbus/storvsc service full dump (donor mount still active) for diff vs guest.
$root = 'D:\Programs\IsoMaker'
$log = "$root\work\donor_vmbus.txt"
reg load HKLM\IS_DONOR_SYS "$root\work\mount_donor\Windows\System32\config\SYSTEM" | Out-Null
"--- donor Services\vmbus /s ---" | Out-File $log -Encoding utf8
reg query 'HKLM\IS_DONOR_SYS\ControlSet001\Services\vmbus' /s 2>&1 | Out-File $log -Append -Encoding utf8
"--- donor Services\storvsc /s ---" | Out-File $log -Append -Encoding utf8
reg query 'HKLM\IS_DONOR_SYS\ControlSet001\Services\storvsc' /s 2>&1 | Out-File $log -Append -Encoding utf8
"--- donor Control\Hypervisor-related ---" | Out-File $log -Append -Encoding utf8
reg query 'HKLM\IS_DONOR_SYS\ControlSet001\Control' 2>&1 | Out-File $log -Append -Encoding utf8
reg unload HKLM\IS_DONOR_SYS | Out-Null
'done' | Out-File $log -Append -Encoding utf8
