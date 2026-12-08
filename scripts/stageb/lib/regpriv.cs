using System;
using System.Runtime.InteropServices;
public class RegPriv {
    [StructLayout(LayoutKind.Sequential)] public struct LUID { public uint Low; public int High; }
    [StructLayout(LayoutKind.Sequential)] public struct TP { public uint Count; public LUID Luid; public uint Attr; }
    [DllImport("advapi32.dll", SetLastError=true)] public static extern bool OpenProcessToken(IntPtr h, uint acc, out IntPtr tok);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool LookupPrivilegeValue(string sys, string name, out LUID luid);
    [DllImport("advapi32.dll", SetLastError=true)] public static extern bool AdjustTokenPrivileges(IntPtr tok, bool disableAll, ref TP newState, uint bufLen, IntPtr prev, IntPtr retLen);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern int RegOpenKeyEx(UIntPtr hKey, string subKey, int options, int sam, out UIntPtr result);
    static void SetPriv(string priv, uint attr) {
        IntPtr tok;
        if (!OpenProcessToken((IntPtr)(-1), 0x28, out tok)) throw new Exception("OpenProcessToken");
        LUID l;
        if (!LookupPrivilegeValue(null, priv, out l)) throw new Exception("LookupPrivilegeValue " + priv);
        TP tp = new TP(); tp.Count = 1; tp.Luid = l; tp.Attr = attr;
        bool ok = AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
        int err = Marshal.GetLastWin32Error();
        if (!ok) throw new Exception("AdjustTokenPrivileges " + priv + " err=" + err);
        if (err == 1300) throw new Exception("ERROR_NOT_ALL_ASSIGNED " + priv);
    }
    public static void Enable(string priv) { SetPriv(priv, 2); }
    public static void Disable(string priv) { SetPriv(priv, 0); }
    // REG_OPTION_BACKUP_RESTORE (0x4): access granted per enabled privileges, DACL bypassed.
    // Caller controls SeBackup/SeRestore state: backup=read, restore=write (backup takes precedence).
    public static Microsoft.Win32.RegistryKey OpenRestore(string subKey) {
        UIntPtr h;
        int rc = RegOpenKeyEx((UIntPtr)0x80000002UL, subKey, 0x4, 0xF003F, out h);
        if (rc != 0) throw new Exception("RegOpenKeyEx rc=" + rc);
        return Microsoft.Win32.RegistryKey.FromHandle(new Microsoft.Win32.SafeHandles.SafeRegistryHandle(new IntPtr(unchecked((long)h.ToUInt64())), true));
    }
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern int RegCreateKeyEx(UIntPtr hKey, string subKey, int reserved, string cls, int options, int sam, IntPtr sa, out UIntPtr result, out int disp);
    // Create/open with REG_OPTION_BACKUP_RESTORE: full grant, DACL bypassed (needs SeRestore).
    public static Microsoft.Win32.RegistryKey CreateRestore(string subKey) {
        UIntPtr h; int disp;
        int rc = RegCreateKeyEx((UIntPtr)0x80000002UL, subKey, 0, null, 0x4, 0xF003F, IntPtr.Zero, out h, out disp);
        if (rc != 0) throw new Exception("RegCreateKeyEx rc=" + rc);
        return Microsoft.Win32.RegistryKey.FromHandle(new Microsoft.Win32.SafeHandles.SafeRegistryHandle(new IntPtr(unchecked((long)h.ToUInt64())), true));
    }
    [DllImport("advapi32.dll", SetLastError=true)]
    public static extern int RegSetKeySecurity(UIntPtr hKey, int SecurityInformation, byte[] pSecurityDescriptor);
    // Write DACL only (no owner section): freeze current effective rules as explicit + add new rule.
    public static int SetDacl(IntPtr h, System.Security.AccessControl.RegistrySecurity ac) {
        var d = new System.Security.AccessControl.RegistrySecurity();
        d.SetAccessRuleProtection(true, false);
        foreach (System.Security.AccessControl.AuthorizationRule r in
                 ac.GetAccessRules(true, true, typeof(System.Security.Principal.SecurityIdentifier)))
            d.AddAccessRule((System.Security.AccessControl.RegistryAccessRule)r);
        return RegSetKeySecurity((UIntPtr)h.ToInt64(), 4 /*DACL_SECURITY_INFORMATION*/, d.GetSecurityDescriptorBinaryForm());
    }
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern int RegQueryValueEx(UIntPtr hKey, string valueName, IntPtr reserved, out int type, byte[] data, ref int size);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern int RegSetValueEx(UIntPtr hKey, string valueName, int reserved, int type, byte[] data, int size);
    // Raw byte-level value copy: preserves REG_NONE/empty values that .NET GetValue returns
    // as null (SetValue then throws). Handles default value (name="") too.
    public static void CopyValue(IntPtr src, IntPtr dst, string name) {
        int type, size = 0;
        int rc = RegQueryValueEx((UIntPtr)src.ToInt64(), name, IntPtr.Zero, out type, null, ref size);
        if (rc != 0) throw new Exception("RegQueryValueEx(size) " + name + " rc=" + rc);
        byte[] data = new byte[size];
        if (size > 0) {
            rc = RegQueryValueEx((UIntPtr)src.ToInt64(), name, IntPtr.Zero, out type, data, ref size);
            if (rc != 0) throw new Exception("RegQueryValueEx " + name + " rc=" + rc);
        }
        rc = RegSetValueEx((UIntPtr)dst.ToInt64(), name, 0, type, data, size);
        if (rc != 0) throw new Exception("RegSetValueEx " + name + " rc=" + rc);
    }
    [DllImport("ntdll.dll")]
    public static extern int NtQueryObject(IntPtr h, int infoClass, IntPtr buf, int len, out int retLen);
    // OBJECT_BASIC_INFORMATION.GrantedAccess at offset 4
    public static uint GrantedAccess(IntPtr h) {
        IntPtr buf = Marshal.AllocHGlobal(64);
        int ret;
        int st = NtQueryObject(h, 0, buf, 64, out ret);
        uint ga = st == 0 ? (uint)Marshal.ReadInt32(buf, 4) : 0xFFFFFFFF;
        Marshal.FreeHGlobal(buf);
        return ga;
    }
}
