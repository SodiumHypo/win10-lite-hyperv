# stageb_common.ps1 -- shared helpers for apply/verify/rollback of Stage B.
#
# Dot-source it:  . "$PSScriptRoot\stageb_common.ps1"
# ASCII only on purpose: this repo's .ps1 files carry no BOM and Windows PowerShell
# 5.1 would decode non-ASCII text as ANSI.  Chinese documentation lives in README.md.
#
# Everything here is deterministic and side-effect free except the registry writers,
# which take an already-opened RegistryKey so callers control the fallback policy.

# ---------------------------------------------------------------- identity helpers

function Get-RepoRoot {
    param([string]$ScriptRoot = $PSScriptRoot)
    $p = Split-Path -Parent $ScriptRoot          # ...\scripts
    if ($p) { $p = Split-Path -Parent $p }       # repo root
    if ($p) { return $p }
    return $ScriptRoot
}

function New-Logger {
    param([string]$Path)
    $l = @{ path = $Path; lines = New-Object System.Collections.Generic.List[string] }
    if ($Path) {
        $dir = Split-Path -Parent $Path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    }
    return $l
}

function Write-Log {
    param($Logger, [string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1,-4}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    Write-Host $line
    if ($Logger) {
        [void]$Logger.lines.Add($line)
        if ($Logger.path) { Add-Content -LiteralPath $Logger.path -Value $line -Encoding UTF8 }
    }
}

function Get-Sha256 {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
    try { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower() } catch { return $null }
}

function Get-PeMachine {
    param([string]$Path)
    try {
        $fs = [IO.File]::OpenRead($Path)
        try {
            $br = New-Object IO.BinaryReader($fs)
            $fs.Position = 0x3C
            $peOff = $br.ReadUInt32()
            $fs.Position = $peOff + 4
            $machine = $br.ReadUInt16()
            return $machine
        } finally { $fs.Dispose() }
    } catch { return $null }
}

function Get-PeCertSize {
    param([string]$Path)
    try {
        $d = [IO.File]::ReadAllBytes($Path)
        $pe = [BitConverter]::ToInt32($d, 0x3C)
        $magic = [BitConverter]::ToUInt16($d, $pe + 24)
        $dd = 112; if ($magic -eq 0x10B) { $dd = 96 }
        $sec = $pe + 24 + $dd + 4 * 8
        return [BitConverter]::ToUInt32($d, $sec + 4)
    } catch { return $null }
}

function Get-FileIdentity {
    param([string]$Path)
    $r = [ordered]@{
        exists = $false; size = $null; sha256 = $null; file_version = $null
        product_version = $null; machine = $null; signed = $false
    }
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $r }
    $r.exists = $true
    $r.size = (Get-Item -LiteralPath $Path -Force).Length
    $r.sha256 = Get-Sha256 $Path
    try {
        $vi = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
        $r.file_version = $vi.FileVersion
        $r.product_version = $vi.ProductVersion
    } catch { }
    $m = Get-PeMachine $Path
    if ($m) { $r.machine = ('0x{0:X4}' -f $m) }
    $c = Get-PeCertSize $Path
    if ($c) { $r.signed = ($c -gt 0) }
    return $r
}

# Authenticode digest (checksum field, security directory entry and cert table excluded).
# Same construction as scripts\match_catalogs.py / work\re\deps\cat_match.ps1, no Add-Type.
function Get-AuthenticodeSha256 {
    param([string]$Path)
    $d = [IO.File]::ReadAllBytes($Path)
    $pe = [BitConverter]::ToInt32($d, 0x3C)
    $magic = [BitConverter]::ToUInt16($d, $pe + 24)
    $dd = 112; if ($magic -eq 0x10B) { $dd = 96 }
    $cks = $pe + 24 + 64
    $sec = $pe + 24 + $dd + 4 * 8
    $certRva = [BitConverter]::ToUInt32($d, $sec)
    $certSize = [BitConverter]::ToUInt32($d, $sec + 4)
    $end = $d.Length; if ($certRva -ne 0) { $end = [int]$certRva }
    $ms = New-Object IO.MemoryStream
    try {
        $ms.Write($d, 0, $cks)
        if ($sec -gt $cks + 4) { $ms.Write($d, $cks + 4, $sec - ($cks + 4)) }
        if ($end -gt $sec + 8) { $ms.Write($d, $sec + 8, $end - ($sec + 8)) }
        if ($certSize -ne 0 -and ($certRva + $certSize) -lt $d.Length) {
            $ms.Write($d, [int]($certRva + $certSize), $d.Length - [int]($certRva + $certSize))
        }
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $h = $sha.ComputeHash($ms.ToArray()) } finally { $sha.Dispose() }
    } finally { $ms.Dispose() }
    return (($h | ForEach-Object { $_.ToString('x2') }) -join '')
}

# A .cat "covers" a file when the file's Authenticode digest appears verbatim inside the
# catalog blob (the project's proven method: see work\re\deps\cat_match.ps1).
function Find-CoveringCat {
    param([string]$DigestHex, [string[]]$CatPaths)
    if (-not $DigestHex -or $DigestHex.Length -lt 64) { return $null }
    $needle = New-Object byte[] 32
    for ($i = 0; $i -lt 32; $i++) { $needle[$i] = [Convert]::ToByte($DigestHex.Substring($i * 2, 2), 16) }
    foreach ($c in @($CatPaths)) {
        if (-not (Test-Path -LiteralPath $c)) { continue }
        try { $b = [IO.File]::ReadAllBytes($c) } catch { continue }
        $idx = 0
        while ($true) {
            $idx = [Array]::IndexOf($b, $needle[0], $idx)
            if ($idx -lt 0 -or ($idx + 32) -gt $b.Length) { break }
            $ok = $true
            for ($k = 0; $k -lt 32; $k++) { if ($b[$idx + $k] -ne $needle[$k]) { $ok = $false; break } }
            if ($ok) { return $c }
            $idx++
        }
    }
    return $null
}

# ---------------------------------------------------------------- path / value helpers

function Join-VolumePath {
    param([string]$VolumeRoot, [string]$RelativePath)
    if (-not $RelativePath) { return $null }
    $root = $VolumeRoot.TrimEnd('\')
    $rel = $RelativePath.TrimStart('\')
    return ('{0}\{1}' -f $root, $rel)
}

function Get-ImagePathGroup {
    param([string]$ImagePath)
    if (-not $ImagePath) { return $null }
    $m = [regex]::Match($ImagePath, '-k\s+(?:"([^"]+)"|(\S+))')
    if (-not $m.Success) { return $null }
    if ($m.Groups[1].Success) { return $m.Groups[1].Value }
    return $m.Groups[2].Value
}

# Turn a ServiceDll / DllName value into an image-relative path plus an expectation flag.
function Resolve-DllValuePath {
    param([string]$Value, [string]$SystemDrive = 'C:')
    if (-not $Value) { return $null }
    # %SystemRoot% is mixed case in the donor hives; the pattern must be case-insensitive.
    $v = [regex]::Replace($Value, '%(systemroot|windir)%', ('{0}\Windows' -f $SystemDrive),
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $v = $v.Trim().Trim('"')
    if ($v -match '^[A-Za-z]:') {
        $rel = $v -replace '^[A-Za-z]:\\', ''
    } elseif ($v.StartsWith('\')) {
        $rel = $v.TrimStart('\')
    } else {
        $rel = 'Windows\System32\' + $v
    }
    return $rel
}

function Merge-MemberList {
    param([string[]]$Existing, [string[]]$Add)
    $out = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($m in (@($Existing) + @($Add))) {
        if ($null -eq $m) { continue }
        $t = ([string]$m).Trim()
        if ($t.Length -eq 0) { continue }
        if ($seen.Add($t)) { [void]$out.Add($t) }
    }
    return ,$out.ToArray()
}

function Compare-MemberList {
    param([string[]]$Actual, [string[]]$Expected)
    $missing = @()
    foreach ($e in @($Expected)) { if (@($Actual) -notcontains $e) { $missing += $e } }
    $extra = @()
    foreach ($a in @($Actual)) { if (@($Expected) -notcontains $a) { $extra += $a } }
    return [ordered]@{ missing = $missing; extra = $extra; ok = ($missing.Count -eq 0) }
}

# Uniform iteration over "name -> spec" maps regardless of origin: ConvertFrom-Json yields
# PSCustomObject, while maps built in code are OrderedDictionary.  Both must work.
function Get-SpecPairs {
    param($Object)
    $out = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Object) { return $out }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($k in @($Object.Keys)) {
            $out.Add([pscustomobject]@{ Name = [string]$k; Value = $Object[$k] })
        }
        return $out
    }
    foreach ($p in @($Object.PSObject.Properties)) { $out.Add($p) }
    return $out
}

# ---------------------------------------------------------------- registry access

# Load regpriv.cs (process-internal backup/restore semantics) and regcopy.ps1 (raw-byte
# tree copy).  Only called when a normal write is refused, so the common path stays plain.
function Enable-RegPriv {
    param([string]$RegPrivCs, [string]$RegCopyPs1)
    if (-not ([System.Management.Automation.PSTypeName]'RegPriv').Type) {
        if (-not $RegPrivCs -or -not (Test-Path -LiteralPath $RegPrivCs)) {
            throw "privileged registry helper missing: $RegPrivCs"
        }
        Add-Type -Path $RegPrivCs
    }
    [RegPriv]::Enable('SeBackupPrivilege')
    [RegPriv]::Enable('SeRestorePrivilege')
    if (-not (Get-Command CopyTree -ErrorAction SilentlyContinue)) {
        if ($RegCopyPs1 -and (Test-Path -LiteralPath $RegCopyPs1)) { . $RegCopyPs1 }
    }
    return $true
}

function Get-RegRelativePath {
    param([string]$FullPath)
    return ($FullPath -replace '^(?i)HKLM\\', '')
}

# Open a key for writing.  Fast path is the plain .NET registry API; only on
# UnauthorizedAccessException do we switch to REG_OPTION_BACKUP_RESTORE (regpriv.cs),
# which is the mechanism that already unblocked the DriverDatabase DACL in phase16.
# Returns $null when the key is absent and -Create was not requested.
function Open-RegKeyRW {
    param(
        [string]$FullPath,
        [switch]$Create,
        [string]$RegPrivCs,
        [string]$RegCopyPs1,
        [ref]$UsedPriv
    )
    $rel = Get-RegRelativePath $FullPath
    $denied = $false
    try {
        if ($Create) {
            if ($UsedPriv) { $UsedPriv.Value = $false }
            return [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey($rel, $true)
        }
        $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($rel, $true)
        if ($k) { if ($UsedPriv) { $UsedPriv.Value = $false }; return $k }
        return $null
    } catch [System.UnauthorizedAccessException] { $denied = $true
    } catch [System.Security.SecurityException] { $denied = $true
    } catch [System.IO.IOException] { $denied = $true }
    if (-not $denied) { return $null }
    Enable-RegPriv -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 | Out-Null
    if ($UsedPriv) { $UsedPriv.Value = $true }
    if ($Create) { return [RegPriv]::CreateRestore($rel) }
    return [RegPriv]::OpenRestore($rel)
}

# Read-only open that also works on SYSTEM-only keys (used by verify when the image hive
# itself is DACL-restricted).
function Open-RegKeyRO {
    param([string]$FullPath, [string]$RegPrivCs, [string]$RegCopyPs1)
    $rel = Get-RegRelativePath $FullPath
    try {
        $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($rel, $false)
        if ($k) { return $k }
        return $null
    } catch {
        Enable-RegPriv -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 | Out-Null
        try { return [RegPriv]::OpenRestore($rel) } catch { return $null }
    }
}

function Remove-RegTree {
    param([string]$FullPath, [string]$RegPrivCs, [string]$RegCopyPs1)
    $rel = Get-RegRelativePath $FullPath
    $psPath = 'Registry::HKEY_LOCAL_MACHINE\' + $rel
    try {
        if (Test-Path -LiteralPath $psPath) {
            Remove-Item -LiteralPath $psPath -Recurse -Force -ErrorAction Stop
        }
        return [ordered]@{ ok = $true; priv = $false; error = $null }
    } catch {
        $first = $_.Exception.Message
    }
    try {
        Enable-RegPriv -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1 | Out-Null
        $parentRel = Split-Path $rel -Parent
        $leaf = Split-Path $rel -Leaf
        $parent = [RegPriv]::CreateRestore($parentRel)
        try { $parent.DeleteSubKeyTree($leaf, $false) } finally { $parent.Close() }
        return [ordered]@{ ok = $true; priv = $true; error = $null }
    } catch {
        return [ordered]@{ ok = $false; priv = $true; error = $_.Exception.Message; first_error = $first }
    }
}

function Get-RegValueRaw {
    param($Key, [string]$Name)
    try {
        return $Key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    } catch { return $null }
}

function Get-RegValueKind {
    param($Key, [string]$Name)
    try {
        if (@($Key.GetValueNames()) -notcontains $Name) { return $null }
        return $Key.GetValueKind($Name)
    } catch { return $null }
}

function Get-RegMultiSz {
    param($Key, [string]$Name)
    $raw = $null
    try { $raw = $Key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } catch { return $null }
    if ($null -eq $raw) { return $null }
    # NOTE: a value returned through a PowerShell function gets unrolled into Object[],
    # so '-is [string[]]' never matches on the way back -- build the array explicitly and
    # return it with the comma operator so it does not unroll again.
    $arr = New-Object System.Collections.Generic.List[string]
    if ($raw -is [string]) {
        if ($raw.Length -gt 0) { $arr.Add($raw) }
    } elseif ($raw -is [System.Collections.IEnumerable]) {
        foreach ($x in $raw) { $arr.Add([string]$x) }
    } else {
        $arr.Add([string]$raw)
    }
    return ,$arr.ToArray()
}

function Set-RegMultiSz {
    param($Key, [string]$Name, [string[]]$Members)
    $clean = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($m in @($Members)) {
        if ($null -eq $m) { continue }
        $t = ([string]$m).Trim()
        if ($t.Length -eq 0) { continue }
        if ($seen.Add($t)) { [void]$clean.Add($t) }
    }
    if ($clean.Count -eq 0) {
        # REG_MULTI_SZ with no members is still a legal, meaningful value (an empty group);
        # Windows stores it as a single empty REG_MULTI_SZ, which SetValue accepts as @().
        $Key.SetValue($Name, [string[]]@(), [Microsoft.Win32.RegistryValueKind]::MultiString)
    } else {
        $Key.SetValue($Name, [string[]]$clean.ToArray(), [Microsoft.Win32.RegistryValueKind]::MultiString)
    }
    return ,$clean.ToArray()
}

function Set-RegDword {
    param($Key, [string]$Name, [int]$Value)
    $Key.SetValue($Name, [int]$Value, [Microsoft.Win32.RegistryValueKind]::DWord)
}

function Set-RegString {
    param($Key, [string]$Name, [string]$Value, [bool]$Expand = $false)
    $kind = [Microsoft.Win32.RegistryValueKind]::String
    if ($Expand) { $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString }
    $Key.SetValue($Name, [string]$Value, $kind)
}

function Set-RegBinaryHex {
    param($Key, [string]$Name, [string]$Hex)
    $h = ($Hex -replace '[^0-9A-Fa-f]', '')
    if ($h.Length -eq 0) { $b = New-Object byte[] 0 }
    else {
        $b = New-Object byte[] ($h.Length / 2)
        for ($i = 0; $i -lt $b.Length; $i++) { $b[$i] = [Convert]::ToByte($h.Substring($i * 2, 2), 16) }
    }
    $Key.SetValue($Name, [byte[]]$b, [Microsoft.Win32.RegistryValueKind]::Binary)
}

# Enumerate a key tree in-process (reg query /s cannot open SYSTEM-only subkeys, and its
# first output line echoes the key itself -- both traps documented in work\PROGRESS.md).
function Get-RegTreeValues {
    param($Key, [string]$Prefix = '')
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($n in @($Key.GetValueNames())) {
        $kind = Get-RegValueKind -Key $Key -Name $n
        if ($kind -eq [Microsoft.Win32.RegistryValueKind]::MultiString) {
            $val = ((Get-RegMultiSz -Key $Key -Name $n) -join '|')
        } else {
            $val = Get-RegValueRaw -Key $Key -Name $n
        }
        $rows.Add([ordered]@{ path = $Prefix; name = $n; kind = $kind; value = $val })
    }
    foreach ($sk in @($Key.GetSubKeyNames())) {
        $sub = $null
        try { $sub = $Key.OpenSubKey($sk, $false) } catch { }
        if ($sub) {
            if ($Prefix) { $childPrefix = $Prefix + '\' + $sk } else { $childPrefix = $sk }
            foreach ($r in (Get-RegTreeValues -Key $sub -Prefix $childPrefix)) { $rows.Add($r) }
            $sub.Close()
        }
    }
    return $rows
}

# ---------------------------------------------------------------- service-key assertions

# One battery of checks per vmic service key.  Expect is a hashtable with the keys
# start / type / svchost_group / object_name / service_dll / service_main.
# VolumeRoot + SystemDrive let us prove the referenced DLL actually exists in the image.
function Test-ServiceKeyState {
    param(
        [string]$ServicesRoot,      # HKLM\<prefix>\ControlSet001\Services
        [hashtable]$Expect,
        [string]$VolumeRoot,
        [string]$SystemDrive = 'C:',
        [string]$RegPrivCs,
        [string]$RegCopyPs1
    )
    $res = New-Object System.Collections.Generic.List[object]
    function Add-Check([string]$name, [bool]$ok, [string]$detail) {
        $res.Add([ordered]@{ check = $name; ok = $ok; detail = $detail }) | Out-Null
    }

    $name = $Expect.name
    $full = ('{0}\{1}' -f $ServicesRoot, $name)
    $k = Open-RegKeyRO -FullPath $full -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    if (-not $k) {
        Add-Check 'service_key_exists' $false "$name absent"
        return $res
    }
    try {
        Add-Check 'service_key_exists' $true $full

        $start = Get-RegValueRaw -Key $k -Name 'Start'
        Add-Check 'start_demand' (($null -ne $start) -and ([int]$start -eq [int]$Expect.start)) ("Start=$start expect=$($Expect.start)")

        $type = Get-RegValueRaw -Key $k -Name 'Type'
        Add-Check 'type_share_process' (($null -ne $type) -and (([int]$type -band 0x20) -eq 0x20)) ("Type=0x{0:x}" -f [int]$type)

        $ip = [string](Get-RegValueRaw -Key $k -Name 'ImagePath')
        $grp = Get-ImagePathGroup $ip
        Add-Check 'imagepath_group' ($grp -and ($grp -ieq $Expect.svchost_group)) ("ImagePath='$ip' group='$grp' expect='$($Expect.svchost_group)'")

        $obj = [string](Get-RegValueRaw -Key $k -Name 'ObjectName')
        Add-Check 'object_name' ($obj -ieq $Expect.object_name) ("ObjectName='$obj' expect='$($Expect.object_name)'")

        $params = $null
        try { $params = $k.OpenSubKey('Parameters', $false) } catch { }
        if ($params) {
            $sd = [string](Get-RegValueRaw -Key $params -Name 'ServiceDll')
            Add-Check 'service_dll' ($sd -ieq $Expect.service_dll) ("ServiceDll='$sd' expect='$($Expect.service_dll)'")
            $sm = [string](Get-RegValueRaw -Key $params -Name 'ServiceMain')
            Add-Check 'service_main' ($sm -ieq $Expect.service_main) ("ServiceMain='$sm' expect='$($Expect.service_main)'")

            $subs = @()
            try { $subs = @($params.GetSubKeyNames()) } catch { }
            # The login-hang regression: Parameters\Winsock carries HelperDllName=wshhyperv.dll,
            # which Lite does not have (work\stageA_rootcause.md root cause 3).
            Add-Check 'no_parameters_winsock' ($subs -notcontains 'Winsock') ('Parameters subkeys=' + ($subs -join ','))
            $params.Close()
        } else {
            Add-Check 'service_dll' $false 'Parameters subkey missing'
            Add-Check 'service_main' $false 'Parameters subkey missing'
            Add-Check 'no_parameters_winsock' $true 'Parameters subkey missing'
        }

        $enumSubs = @()
        try { $enumSubs = @($k.GetSubKeyNames()) } catch { }
        Add-Check 'no_enum_subkey' ($enumSubs -notcontains 'Enum') ('subkeys=' + (($enumSubs | Where-Object { $_ -ne 'Parameters' }) -join ','))

        # Generic guard: any value that names a DLL must resolve to a file inside the image.
        $refs = New-Object System.Collections.Generic.List[string]
        $missingRefs = New-Object System.Collections.Generic.List[string]
        foreach ($row in (Get-RegTreeValues -Key $k)) {
            $vn = [string]$row.name
            $val = [string]$row.value
            if ($vn -match '(?i)(servicedll|dllname|helperdllname)$' -and $val) {
                $rel = Resolve-DllValuePath -Value $val -SystemDrive $SystemDrive
                $p = Join-VolumePath -VolumeRoot $VolumeRoot -RelativePath $rel
                if (Test-Path -LiteralPath $p) {
                    $refs.Add("$vn=$val -> ok")
                } else {
                    $refs.Add("$vn=$val -> MISSING $rel")
                    $missingRefs.Add($rel)
                }
            }
        }
        Add-Check 'dll_references_resolve' ($missingRefs.Count -eq 0) ($refs -join '; ')
    } finally {
        try { $k.Close() } catch { }
    }
    return $res
}

# ---------------------------------------------------------------- hive / image plumbing

function Invoke-RegExe {
    param([string[]]$Arguments, [string]$What = 'reg')
    $out = & reg.exe @Arguments 2>&1
    $rc = $LASTEXITCODE
    return [ordered]@{ rc = $rc; output = (($out | Out-String).Trim()); what = $What }
}

function Test-HiveFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return [ordered]@{ ok = $false; reason = 'missing' } }
    try {
        $fs = [IO.File]::OpenRead($Path)
        try {
            $b = New-Object byte[] 4
            $null = $fs.Read($b, 0, 4)
        } finally { $fs.Dispose() }
        if ([Text.Encoding]::ASCII.GetString($b) -ne 'regf') {
            return [ordered]@{ ok = $false; reason = 'not a REGF hive' }
        }
        return [ordered]@{ ok = $true; reason = $null }
    } catch {
        return [ordered]@{ ok = $false; reason = $_.Exception.Message }
    }
}

function Get-ControlSetName {
    param([string]$SystemHiveRoot, [string]$RegPrivCs, [string]$RegCopyPs1, $Logger)
    $sel = Open-RegKeyRO -FullPath ('{0}\Select' -f $SystemHiveRoot) -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    if ($sel) {
        $cur = Get-RegValueRaw -Key $sel -Name 'Current'
        $sel.Close()
        if ($null -ne $cur) {
            $name = 'ControlSet{0:D3}' -f [int]$cur
            $probe = Open-RegKeyRO -FullPath ('{0}\{1}' -f $SystemHiveRoot, $name) -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
            if ($probe) { $probe.Close(); return $name }
            Write-Log $Logger ("Select\Current={0} -> {1} but that key is absent; falling back to enumeration" -f $cur, $name) 'WARN'
        }
    }
    $root = Open-RegKeyRO -FullPath $SystemHiveRoot -RegPrivCs $RegPrivCs -RegCopyPs1 $RegCopyPs1
    if (-not $root) { return $null }
    $sets = @($root.GetSubKeyNames() | Where-Object { $_ -match '^ControlSet\d{3}$' })
    $root.Close()
    if ($sets.Count -eq 1) { return $sets[0] }
    if ($sets.Count -eq 0) { return $null }
    Write-Log $Logger ('multiple control sets present: {0}; using {1}' -f ($sets -join ','), ($sets | Sort-Object)[0]) 'WARN'
    return ($sets | Sort-Object)[0]
}
