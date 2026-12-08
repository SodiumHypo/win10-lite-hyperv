# Diagnose reg write failure on DriverDatabase package keys: show real error text + ACL.
$root = 'D:\Programs\IsoMaker'
$log = "$root\work\phase14_log.txt"
"=== Phase14 $(Get-Date -Format s) ===" | Out-File $log -Encoding utf8
dism /English /Mount-Image /ImageFile:"$root\work\install.wim" /Index:1 /MountDir:"$root\work\mount_lite" | Out-Null
reg load HKLM\IS_LITE_SYS "$root\work\mount_lite\Windows\System32\config\SYSTEM" | Out-Null
$k = 'HKLM\IS_LITE_SYS\DriverDatabase\DriverPackages\wvmbus.inf_amd64_6d3d752d31d60f91'
'--- reg add test value (visible error) ---' | Out-File $log -Append -Encoding utf8
reg add $k /v DiagTest /t REG_DWORD /d 1 /f 2>&1 | Out-File $log -Append -Encoding utf8
"add exit=$LASTEXITCODE" | Out-File $log -Append -Encoding utf8
'--- reg delete test value (visible error) ---' | Out-File $log -Append -Encoding utf8
reg delete $k /v DiagTest /f 2>&1 | Out-File $log -Append -Encoding utf8
"delete-value exit=$LASTEXITCODE" | Out-File $log -Append -Encoding utf8
'--- ACL via .NET ---' | Out-File $log -Append -Encoding utf8
try {
    $rk = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('IS_LITE_SYS\DriverDatabase\DriverPackages\wvmbus.inf_amd64_6d3d752d31d60f91')
    $ac = $rk.GetAccessControl()
    "Owner: $($ac.Owner)" | Out-File $log -Append -Encoding utf8
    $ac.GetAccessRules($true, $true, [Security.Principal.NTAccount]) | ForEach-Object {
        "$($_.IdentityReference) : $($_.RegistryRights) : $($_.AccessControlType)" | Out-File $log -Append -Encoding utf8
    }
    $rk.Close()
} catch { "ACL error: $_" | Out-File $log -Append -Encoding utf8 }
reg unload HKLM\IS_LITE_SYS | Out-Null
dism /English /Unmount-Image /MountDir:"$root\work\mount_lite" /Commit | Out-Null
"commit exit=$LASTEXITCODE" | Out-File $log -Append -Encoding utf8
