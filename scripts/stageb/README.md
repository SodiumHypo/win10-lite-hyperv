# Stage B — Hyper-V 集成服务（vmic*）离线注入工具

给**部署代理**用的一页手册。本目录只负责「把 5 个 vmic 服务 + W32Time VMIC 时间提供器
写进离线镜像并验证」，不挂载、不部署、不碰 VM —— 镜像挂载点由部署代理提供。

## 1. 交付物

| 文件 | 作用 |
|---|---|
| `apply_stageb.ps1` | 前置校验 → 备份 → 写注册表 → 逐键回读 → JSON 报告。`-DryRun` 只打清单 |
| `verify_stageb.ps1` | 离线态验证（文件/cat/5 服务/svchost 三组/Winsock 缺失/时间提供器），PASS/FAIL 明细 |
| `rollback_stageb.ps1` | 按 `backup_manifest.json` 精确还原（含 svchost 成员快照、文件、新增 cat） |
| `prepare_payload.ps1` | 从**已挂载的供体**复制 3 个文件到 payload 目录（overlay 形状）并按需 pin 哈希 |
| `stageb_common.ps1` | 共享库（注册表读写 + DACL 回退、PE 哈希、cat 覆盖搜索、断言电池） |
| `lib\regpriv.cs` / `lib\regcopy.ps1` | `scripts\` 同名文件的字节副本（自包含回退用） |
| `..\..\work\assets\stageB\manifest.pending.json` | 唯一事实源：文件清单、5 个服务键模板、svchost 期望成员、时间提供器值 |

## 2. 已确认的事实（不用再查）

- Lite `SOFTWARE\...\Svchost` **已有** `LocalSystemNetworkRestricted`（15 员）与
  `LocalServiceNetworkRestricted`（12 员）；`ICService` **缺失**。所以 apply 对前两组是
  「追加去重」，对 `ICService` 是「新建」。
- Lite `SYSTEM` 只有 `ControlSet001`（`Select\Current=1`），`Services\W32Time\TimeProviders`
  已有 `NtpClient`/`NtpServer`、**无** `VMICTimeProvider`。
- 时间提供器的正确路径是 `SYSTEM\ControlSet001\Services\W32Time\TimeProviders\VMICTimeProvider`；
  `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\TimeProviders` **不存在**（旧清单写错了）。
- 值形状（工作机上实测）：`DllName`(EXPAND_SZ)=`C:\Windows\System32\vmictimeprovider.dll`、
  `Enabled`=1、`InputProvider`=1，无 `DllHash`。
- 5 个服务的 `ServiceDll` 全部是 `%SystemRoot%\System32\icsvc.dll`；`Type=0x20`、`Start=3`。
- `vmictimesync` 的 `DependOnService = VmGid`（→ Lite 侧键名 `vmgid`，Stage A 已建）。
- 证据落盘：`work\assets\stageB\evidence\`（`lite_SYSTEM_probe.txt`、`lite_SOFTWARE_svchost.txt`、
  `lite_SOFTWARE_svchost_subkeys.txt`、`dryrun_demo.txt`、`rollback_demo.txt`）。

## 3. 命令（全部在**提权**会话里跑）

```powershell
# 0) 取件（供体已挂在 D:\work\mount_donor 这类目录；本脚本不挂载）
powershell -NoProfile -File scripts\stageb\prepare_payload.ps1 `
    -DonorMount 'D:\work\mount_donor' -PinManifest

# 1) 先看清单，不写任何字节（不需要提权）
powershell -NoProfile -File scripts\stageb\apply_stageb.ps1 `
    -MountDir 'W:\' -DryRun

# 2) 真写（-MountDir 可以是 DISM 挂载点，也可以是挂好的 VHDX 盘符）
powershell -NoProfile -File scripts\stageb\apply_stageb.ps1 `
    -MountDir 'W:\' -DonorSystemHive 'D:\work\mount_donor\Windows\System32\config\SYSTEM' `
    -DonorCatRoot 'D:\work\mount_donor\Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}'

# 3) 验证
powershell -NoProfile -File scripts\stageb\verify_stageb.ps1 -MountDir 'W:\'

# 4) 回退（BackupDir 用 apply 报告里的路径）
powershell -NoProfile -File scripts\stageb\rollback_stageb.ps1 `
    -BackupDir 'work\stageb\backup_20261207_201500' -MountDir 'W:\'
```

**顺序纪律**（`work\assets\stageB\CHECKLIST.md` §F）：可以分轮加，`-Services` 收窄范围：

```powershell
# 第一轮只放最轻的一个
... -Services vmickvpexchange
# 通过后再放心跳/固定接口，最后放 timesync（带 W32Time 提供器）
... -Services vmickvpexchange,vmicheartbeat,vmicguestinterface
... -Services vmictimesync,vmicshutdown
```
svchost 组成员按「本轮选中的服务」自动收窄，不会写进未安装的服务名。

运行时产物（报告 / 备份 / 日志 / 验证 JSON）统一落在 `work\stageb\`，由脚本自动创建。

`ServiceDll` 不一致时的策略：供体键若带着**非** `%SystemRoot%\System32\icsvc.dll` 的 `ServiceDll`，
本轮记一条 FAIL 断言（`SERVICE_DLL_UNEXPECTED`）**并把值改写成规范值** —— 目的是让这轮整体判 FAIL
交人复核，同时让镜像停在「已知正确」而不是半截状态；不会静默放行。

## 4. 交接格式（部署代理看这段）

- **输入**：`-MountDir`（必有，读写挂载）、可选 `-SystemHive`/`-SoftwareHive`（默认
  `<MountDir>\Windows\System32\config\{SYSTEM,SOFTWARE}`）、`-PayloadDir`
  （默认 `work\assets\stageB\payload`）、`-DonorSystemHive`（有则整键复制供体键，无则用
  manifest 模板）、`-DonorCatRoot`（用于自动找覆盖 cat）。
- **前置**：提权 + 镜像已挂载；`reg load` 需要目标 hive 文件不被其它进程占用（同一时刻只允许
  一个写者，挂载冲突会以 `HIVE_LOAD_FAILED` 停在 preflight，不会写半截）。
- **退出码**：`0` 成功且回读验证通过 / `2` 断言或验证失败（看 `verdict.reason_codes`）/
  `3` 前置失败（未提权、挂载点不对、hive 被占用）/ `4` DryRun 完成 / `1` 未捕获异常。
- **产物**：`-BackupDir\apply_report.json`（`files`/`catalogs`/`registry.services`/
  `registry.svchost`/`registry.time_provider`/`assertions`/`verdict`）、`apply_stageb.log`、
  `backup_manifest.json`（回滚唯一依据）。
- **报告里的关键字段**：`registry.system_hive_changed` / `software_hive_changed` 必须为 true
  （false 说明写没落盘）；`assertions[]` 里每条带 `ok` 与实测值；`used_privileged_write`
  标出哪一项走了 DACL 回退。
- **禁止**：不要用 `scripts\phase2_is.ps1` / `phase2b_redeploy.ps1`（硬编码旧根
  `D:\Programs\IsoMaker`、无 Winsock 断言、无回读）。本目录脚本全部从 `$PSScriptRoot` 推导路径。

## 5. svchost 三组最终成员

| 组 | 动作 | 追加成员 | 最终 |
|---|---|---|---|
| `ICService` | 新建 | `vmicheartbeat` | 1 员 |
| `LocalSystemNetworkRestricted` | 追加（保留原有 15 员） | `vmickvpexchange`、`vmicshutdown`、`vmicguestinterface` | 18 员 |
| `LocalServiceNetworkRestricted` | 追加（保留原有 12 员） | `vmictimesync` | 13 员 |

`Svchost\<组>` 子键（COM 硬化值）默认不动；1909 供体带一个空的 `Svchost\ICService` 子键，
需要时加 `-CreateGroupSubkey`。

## 6. Winsock 断言怎么做（上次卡 Welcome 的那个坑）

1. 整键复制后**主动删** `Parameters\Winsock`，删除前读 `HelperDllName` 写进日志（`WINSOCK_STRIPPED`）。
2. 写入规范化时再查一遍 `Parameters` 子键列表，发现 `Winsock` 复活就再删一次。
3. 回读断言 `no_parameters_winsock` 逐服务检查 → 存在即 FAIL。
4. 通用兜底 `dll_references_resolve`：遍历键树里所有 `ServiceDll|DllName|HelperDllName` 值，
   把值解析成镜像内路径，文件不存在即 FAIL —— 这一类「带入了 Lite 没有的 DLL」的坑以后都能自己暴露。

## 7. 待部署代理实测确认（脚本已按参数化处理，不卡流程）

- `icsvc.dll` / `vmictimeprovider.dll` 的 sha256 与 FileVersion：首次运行时 `-PinManifest` 写回 manifest。
- 覆盖它们的 `.cat` 文件名：apply 会算 PE Authenticode SHA256 并在镜像 CatRoot / `-DonorCatRoot`
  里搜摘要；找到就复制进来，找不到只 WARN（用户态 DLL 不受 boot 期 CI 约束；`-RequireCats` 可升级为 FAIL）。
- `icsvc.dll` 的用户态导入闭包：先跑 `python work\assets\stageB\tools\stageB_scan.py <icsvc.dll> <vmictimeprovider.dll>`
  （可能还有 `--lite-inventory`），`MISSING` 项必须先解决再启动 VM。

## 8. 已知坑（都已在脚本里处理）

- **Lite 没有 SCM/CI 日志**：服务起不来只能靠宿主 `Get-VMIntegrationService` 心跳 + `sc query`
  退出码判定，所以本工具选择「回读注册表」而不是「等日志」。
- **`reg query /s` 打不开 SYSTEM-only 子键**，且首行回显查询键自身 → 本工具全部用进程内
  `RegistryKey` 递归读（`Get-RegTreeValues`）。
- **DACL 保护键**：先普通写，`UnauthorizedAccessException` 才退回 `lib\regpriv.cs`
  （`REG_OPTION_BACKUP_RESTORE` + SeBackup/SeRestore）与 `lib\regcopy.ps1`（原始字节 `CopyValue`，
  保留 REG_NONE/空值），报告里记 `DACL_FALLBACK_USED`。
- **hive 加载泄漏**会挡住下一次运行：脚本用 `trap` + 每个出口都 `Unload-AllHives`；卸载失败重试一次。
- **PowerShell 5.1 陷阱**：`@($listOfOrderedDictionary)` 会抛「参数类型不匹配」，本目录一律用
  `$list.ToArray()`；`.ps1` 保持 ASCII 无 BOM（仓库既有约定，中文只出现在 .md 里）。
- `-DryRun` 在非提权会话下读不到 hive，于是 `svchost` 的「写入前成员」取 manifest 里的
  Lite 基线（`svchost_baseline`），输出里会标注 `before from manifest baseline`。

## 9. 自检

```powershell
powershell -NoProfile -File scripts\stageb\apply_stageb.ps1 -MountDir X:\none -SelfTest
```
11 项：svchost 合并去重、ImagePath 组名解析、`%SystemRoot%` 值解析、MULTI_SZ/DWORD/BINARY
真实写入回读（HKCU 一次性键）、manifest 结构与 5 服务、Authenticode 摘要形状、cat 覆盖搜索。
本轮实测 `SelfTest: 11/11 passed`。

想在不碰真实镜像的前提下看一遍 `-DryRun` 长什么样，用仓库里的演示夹具：

```powershell
powershell -NoProfile -File scripts\stageb\apply_stageb.ps1 `
    -MountDir 'work\assets\stageB\_dryrun_fixture\image' `
    -PayloadDir 'work\assets\stageB\_dryrun_fixture\payload' `
    -BackupDir "$env:TEMP\stageb_demo" -DryRun
```
该目录里是 4KB 的 REGF 魔数桩 + 全零占位 DLL，**不是镜像也不是 payload**，只用于演示与自检；
实际输出存档在 `work\assets\stageB\evidence\dryrun_demo.txt`。
