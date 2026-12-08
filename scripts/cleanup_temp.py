# Cleanup temp artifacts per user instruction; keep resume-useful evidence/sources/tools.
import glob
import os

W = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'work'))

exact = [
    'Win10LiteVer9.vhdx', 'thumb.raw', 'vm_screen.png', 'thumb_log.txt',
    'guest_setupapi4.dev.log', 'guest_setupapi6.dev.log', 'guest_setupapi8.dev.log', 'guest_setupapi9.dev.log',
    'guest_System.evtx', 'guest_System2.evtx', 'guest_System4.evtx', 'guest_System6.evtx', 'guest_System7.evtx',
    'guest_system4_events.txt', 'guest_system_events.txt', 'guest_setupact.log', 'guest_setuperr.log',
    'host_vms.txt', 'host_worker_recent.txt', 'vhdx_inspect.txt', 'method_sig.txt', 'addtype_diag.txt',
    'pause_state.txt', 'pause_unmount.txt', 'cleanup_now.txt', 'vm_disk_path.txt', 'vm_dvd_facts.txt',
    'vm_snapshot_facts.txt', 'phase16_console.txt', 'guest_wvmbus.inf', 'remove_ver9.txt',
]
globs = [
    ('ctrl_test.hiv*', None),
    ('smoke_test.hiv*', None),
    ('guest_ntbtlog*.txt', {'guest_ntbtlog.txt'}),
    ('screen_*.png', {'screen_i.png', 'screen_o.png'}),
]
hook_delete = [
    'CI.dll', 'KernelBase.dll', 'WDFLDR.SYS', 'Wdf01000.sys', 'advapi32.dll', 'cfgmgr32.dll',
    'clfs.sys', 'clipsp.sys', 'cng.sys', 'csrss.exe', 'drvinst.exe', 'fltMgr.sys', 'kernel32.dll',
    'ksecdd.sys', 'msrpc.sys', 'newdev.dll', 'ntdll.dll', 'ntosext.sys', 'sechost.dll',
    'setupapi.dll', 'smss.exe', 'svchost.exe', 'tm.sys', 'umpnpmgr.dll', 'werkernel.sys', 'wininit.exe',
]
targets = [os.path.join(W, f) for f in exact]
for pat, keep in globs:
    for p in glob.glob(os.path.join(W, pat)):
        if keep is None or os.path.basename(p) not in keep:
            targets.append(p)
targets += [os.path.join(W, 'hookscan', f) for f in hook_delete]

freed = 0
n = 0
missing = []
for p in targets:
    if os.path.exists(p):
        freed += os.path.getsize(p)
        os.remove(p)
        n += 1
    else:
        missing.append(os.path.basename(p))
print(f'deleted={n} freed={freed/1e6:.1f}MB')
if missing:
    print('missing(skipped):', ', '.join(missing))
print('hookscan kept:', ', '.join(sorted(os.listdir(os.path.join(W, 'hookscan')))))
