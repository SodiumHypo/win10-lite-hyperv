# Wrapper: run the proven PE-install acceptance harness with our VM/out names.
& "$PSScriptRoot\harness\iso_pe_install_test.ps1" -VmName 'Win10LiteIS' -OutDir 'work\harness\runs\is_install_20261208'
exit $LASTEXITCODE
