# Shared in-process registry tree copy/count helpers (dot-source; requires [RegPriv] loaded
# and a Log function in scope). Backup/restore handles grant full access, so SYSTEM-only
# source keys are readable; raw CopyValue preserves REG_NONE/empty values (.NET SetValue can't).
function CopyTree($src, $dst) {
    [RegPriv]::Enable('SeBackupPrivilege'); [RegPriv]::Enable('SeRestorePrivilege')
    $sk = [RegPriv]::OpenRestore($src)
    $dk = [RegPriv]::CreateRestore($dst)
    foreach ($v in $sk.GetValueNames()) {
        [RegPriv]::CopyValue($sk.Handle.DangerousGetHandle(), $dk.Handle.DangerousGetHandle(), $v)
    }
    $subs = @($sk.GetSubKeyNames())
    $sk.Close(); $dk.Close()
    foreach ($s in $subs) { CopyTree "$src\$s" "$dst\$s" }
}
function KeyCountTree($path) {
    $k = [RegPriv]::OpenRestore($path)
    $subs = @($k.GetSubKeyNames())
    $k.Close()
    $n = 1
    foreach ($s in $subs) { $n += KeyCountTree "$path\$s" }
    return $n
}
function KeyList($path) {
    $k = [RegPriv]::OpenRestore($path)
    $subs = @($k.GetSubKeyNames())
    $k.Close()
    $list = @($path)
    foreach ($s in $subs) { $list += KeyList "$path\$s" }
    return $list
}
