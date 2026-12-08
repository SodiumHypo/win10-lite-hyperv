# IsoMaker cycle harness — 改镜像 → 部署 → 启动 → 取证，一条命令

把原来手工串 `phase4b_verify.ps1` / `phase20_boot.ps1` / `phase19_inspect.ps1` / `vm_thumb.ps1` 的
多步流程压成一个闭环：**参数化跑一轮，结束给 `verdict.json`**。所有新代码只在 `scripts\harness\`
与 `work\harness\`；`scripts\` 下的既有脚本原文件未改动。`images\Win10Lite.esd`、`work\install.wim`、
`work\Win10LiteTest.vhdx`、`work\DonorCtrl.vhdx` 受硬保护（脚本拒绝把部署目标指向它们）。

## 前提

- 当前 shell **非管理员**。`run_cycle.ps1` 生成 bootstrap 脚本后交给 `scripts\run_elevated.py`
  （ShellExecuteEx `runas`）提权执行。该 runner 只接受 `<script.ps1> [timeout_minutes]`，所以参数是
  靠**生成 `work\harness\_boot\boot_<ts>.ps1`** 传入的。
- ⚠️ `run_elevated.py` 的等待句柄**不可信**（实测出现 `WAIT_FAILED` → 打印 `exit code: -1`，而提权
  子进程仍在正常跑）。因此 `run_cycle.ps1` **不看退出码**，改为轮询 `verdict.json` / `last_run.json`
  的 `done|error` 状态，超时上限 `-TimeoutMinutes`。退出码只当参考。
- 只用原生件：Hyper-V cmdlet、`dism`、`bcdboot`、`bcdedit`、`reg`、`takeown`/`icacls`；
  Python 只用 numpy + Pillow（`D:\Software\Python\python.exe`）。
- 测试 VM 为 **Gen1 / BIOS**，独立于交付用的 `Win10LiteTest`：`Win10LiteCycle`
  + `work\harness\disks\Win10LiteCycle.vhdx`。

## 三条命令

### 1) 基线：干净部署当前 WIM 并取证

```powershell
powershell -NoProfile -File scripts\harness\run_cycle.ps1 -OutJson work\harness\baseline\verdict.json
```

新建/复用 40GB 动态盘 → 格式化 → `DISM /Apply-Image` → `bcdboot /f BIOS` → 置分区 active →
开 bootlog → 启动 → 轮询缩略图判桌面 → 抓屏 → `Stop-VM` → `Mount-VHD -ReadOnly` → `reg load`
离线 SYSTEM hive → 采 verdict → 卸载 → 写 JSON。

### 2) 候选补丁的单轮验证（不重新部署）

```powershell
copy work\harness\disks\Win10LiteCycle.vhdx work\harness\disks\cand01.vhdx
powershell -NoProfile -File scripts\harness\run_cycle.ps1 `
    -PatchedVhd work\harness\disks\cand01.vhdx `
    -PatchManifest work\harness\manifests\cand01.json
```

跳过部署：把 VM 启动盘指到该 VHDX、挂载、按 manifest 改字节/换文件、回读校验，然后启动 + 取证。
**它就地改写目标 VHDX**——先 `copy` 出候选盘，母盘才不被污染。

### 3) 覆盖式替换：`-OverlayFrom <目录>`（换内核/换驱动套件用这个）

```powershell
copy work\harness\disks\Win10LiteCycle.vhdx work\harness\disks\cand_kernel01.vhdx
powershell -NoProfile -File scripts\harness\run_cycle.ps1 `
    -PatchedVhd work\harness\disks\cand_kernel01.vhdx `
    -OverlayFrom work\re\lcu\kernel_set
```

把整棵目录按相对路径映射进镜像（deploy 模式也支持：`-WimPath ... -OverlayFrom ...`，即部署后立刻覆盖）。
映射规则：

| overlay 里 | 镜像内 |
|---|---|
| `System32\drivers\*` | `Windows\System32\drivers\*` |
| `System32\*.dll|*.exe|*.sys` | `Windows\System32\*` |
| `System32\CodeIntegrity\*` | `Windows\System32\CodeIntegrity\*` |
| `INF\*.inf` | `Windows\INF\*` |
| `CatRoot\*.cat` | `Windows\System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}\*` |
| `bootmgr` / `bootmgr.efi` | 卷根（**默认被拦**，见下） |
| `Windows\...` | 原样（卷相对） |
| 其它 | 记 `unsupported_path` 跳过，不猜 |

行为要点：

- **bootmgr / bootmgr.efi / winload.exe / winload.efi 默认拒绝**并在日志里 WARN（项目实测跨 build
  换 winload/bootmgr → `0xc000a004`；同 branch 也不在第一轮引入该变量）。确需覆盖加 `-OverlayAllowBootFiles`。
  被拦的文件进 `skipped_files`，判定里出 `OVERLAY_BOOT_FILES_SKIPPED`。
- 覆盖前把原文件备份到 `<run目录>\_backup\<镜像内相对路径>`，并记 `old_sha256`。
- **目标已同哈希则跳过不动**（记 `identical` 计数 + `OVERLAY_IDENTICAL_SKIPPED`）：避免无谓改写和
  对被 ACL 保护的系统文件做多余的 takeown/icacls，也避免引入额外变量。
- 写盘用 `[IO.File]::Copy` + **逐文件回读比对源哈希**（吸收 Copy-Item 静默失败的老坑）。
- 系统文件有 TrustedInstaller ACL：被拒时自动 `takeown` + `icacls /grant *S-1-5-32-544:F` 重试，
  事后按保存的 SDDL **恢复 ACL**（记 `acl_unlocked` / `acl_restored`）。
- 全量清单 + 哈希写 `overlay_report.json`，同时进 `verdict.json` 的 `overlay` 段。

## 实测耗时（本机，基线轮）

| 阶段 | 秒 | 说明 |
|---|---|---|
| 预检 + WIM/VHDX 哈希 | ~14 | sha256 1.2GB WIM + 3GB 盘 |
| VM 创建/修路径/清快照 | ~5 | 已有 VM 时 <2s |
| 部署（format + DISM apply + bcdboot + bootlog） | **27.9** | 32k 文件、1.2GB WIM |
| 启动（首次判到桌面 / 连续稳定判到桌面） | **133 / 215** | 镜像首登会抖：桌面→spinner→桌面 |
| 关机 + 离线取证 | ~4 | mount/reg load/哈希/ntbtlog 解析 |
| 合计 | **~265** | 一轮完整闭环（含稳定判定等待） |

- `-PatchedVhd` 单轮（不部署、无 overlay）：**~12s**（挂载+取证+两次 3GB 哈希）。
- `-PatchedVhd + -OverlayFrom`（5 个文件含 1 个受 ACL 保护的系统文件）：**~19s**。
- `-PatchedVhd + -OverlayFrom` 到启动判定（已在基线盘上启过一次的副本，二次启动快）：**~55s**。

> 实测判例（2026-12-07）：补 `winhv.sys`/`vmbkmcl.sys`/`hvsocket.sys` + 签名目录后
> `Enum\VMBUS` 子设备 **0 → 14**（供体对照 14），`vmbus.sys` 从
> `NOT_LOADED \SystemRoot\SysWow64\drivers\vmbus.sys` 变为
> `LOADED \SystemRoot\System32\drivers\vmbus.sys`，桌面无蓝屏 → `verdict.status = PASS`。
> 同一轮里 8 条 SysWow64 NOT_LOADED 与 LOADED 并存，判 `NTTBLOG_RESOLVED_AFTER_RETRY`。

## 判定字段（`verdict.json`）

| 字段 | 含义 |
|---|---|
| `cycle_id` | 轮次 ID，同时是 `history.log` 主键 |
| `wim.sha256` / `vhd.sha256_before/_after` | 镜像身份；测试盘前后哈希差证明"这轮确实改了字节" |
| `boot_ok` / `boot.seconds_to_first_desktop` / `boot.seconds_to_desktop` | 是否到桌面；首次判到 / 连续稳定判到的时刻 |
| `boot.samples[]` | 每次轮询的 `{t_sec, screen_class, stats}`：黑屏→flat→desktop 的轨迹 |
| `screen_png` | 最终抓屏 PNG（人眼复核入口） |
| `vmbus_children` | `ControlSet00X\Enum\VMBUS` 子键数 = 客户机真正枚举到的 VMBus 子设备数 |
| `offline.acpi_vmbus` | `key_present`/`children`/`ProblemCode`/`Service`（父节点 ACPI\VMBus 状态） |
| `per_service[]` | `vmbus/storvsc/vmgid/hyperkbd`（`required:true`）+ `vmbushid/cdrom`：`present`/`start`/`type`/`image_path` |
| `offline.driver_files[]` | 关键文件 `exists`/`size`/`sha256`/`version`，带 `required` 标记 |
| `kernel_versions` | `ntoskrnl.exe`/`hal.dll`/`win32k*`/`ci.dll`/`winload.exe` 的 FileVersion + sha256 |
| `driver_versions` | `vmbus`/`storvsc`/`VMBusHID`/`hyperkbd`/`vmgid`/`vmbuspipe` 的 FileVersion + sha256 |
| `build_coherence` | 内核与 VMBus 驱动的 build 号对比（`kernel_build`/`vmbus_build`/`matches`）——"内核被换掉且驱动同 build"这条假设的主判据 |
| `overlay` | `applied`/`errors`/`skipped` + 逐文件 `old_sha256`/`new_sha256`/`backup`/`acl_*` |
| `ntbtlog_hits[]` | 命中驱动的 `BOOTLOG_LOADED`/`BOOTLOG_NOT_LOADED` 原文行 + `status` |
| `offline.ntbtlog.load_targets[]` | 去重后的"内核实际尝试的路径 + 状态"，例如 `NOT_LOADED \SystemRoot\SysWow64\drivers\vmbus.sys` |
| `verdict.status` / `reason_codes[]` / `baseline_match` | 判定、原因码、是否正好等于已知基线态 |
| `timings` / `rollback` | 各阶段秒数；危险动作前的回滚事实 |

**PASS 条件**：`boot_ok` 且 `vmbus_children > 0` 且 4 个 required 服务齐全且有 `ImagePath` 且
`ntbtlog` 无 `NOT_LOADED`。其余 `FAIL`。

| reason code | 含义 |
|---|---|
| `BOOT_NO_DESKTOP` / `BOOT_FLAT_SCREEN` / `BOOT_BLACK_SCREEN` | 超时未到桌面；末帧是平色屏（恢复/蓝屏/Welcome 卡住）或纯黑 |
| `VMBUS_NO_CHILDREN` / `VMBUS_CHILDREN_PRESENT` | VMBus 子设备 0 / 非 0 |
| `SERVICES_MISSING` / `SERVICE_IMAGEPATH_MISSING` | 服务键缺失 / 有键无 `ImagePath` |
| `DRIVER_FILES_MISSING` | **required** 驱动文件缺失（报告带文件名） |
| `NTTBLOG_NOT_LOADED` / `NTTBLOG_PRESENT` / `NTTBLOG_ABSENT` | 内核日志明确 NOT_LOADED / 存在 / 不存在 |
| `CDROM_OK` / `CDROM_MISSING` | Tier 1 光驱状态 |
| `PATCH_ERRORS` / `PATCH_APPLIED` | manifest 有失败条目 / 至少一条落地 |
| `OVERLAY_ERRORS` / `OVERLAY_APPLIED` / `OVERLAY_BOOT_FILES_SKIPPED` / `OVERLAY_IDENTICAL_SKIPPED` | overlay 失败 / 落地 / 拦掉了启动管理器文件 / 目标已同哈希而跳过不动 |
| `BUILD_COHERENT` / `BUILD_MISMATCH` | 内核 build == VMBus build / 不等 |
| `NTTBLOG_RESOLVED_AFTER_RETRY` | 某驱动先有失败行、后来从正确路径 LOADED（Lite 的 32 位 SysWow64 尝试属此类，不算失败） |
| `MATCHES_KNOWN_BASELINE` | 桌面 OK + 光驱 OK + VMBUS 子设备 0（项目历史基线态） |
| `HARNESS_ERROR` | 环境问题（挂载/VM/未提权），不是被测镜像的问题 |

> `NTTBLOG_NOT_LOADED` 现在**按驱动判**：某个 required 驱动（vmbus/storvsc/vmgid/hyperkbd）
> 在 `ntbtlog` 里只有 NOT_LOADED 行、没有任何 LOADED 行才算失败。基线轮里
> `\SystemRoot\SysWow64\drivers\vmbus.sys` 的 8 次 NOT_LOADED 是 32 位加载器回退记录；
> 补上依赖后同一轮里既有这些 NOT_LOADED、也有 `\SystemRoot\System32\drivers\vmbus.sys` LOADED，
> 此时判 `NTTBLOG_RESOLVED_AFTER_RETRY`，不再阻断 PASS。

屏幕分类是**启发式**（无 OCR）：`black` = 非黑像素 <2%；`desktop` = 量化色数 ≥40 且亮度 std ≥20
且非黑 ≥10%；其余 `flat`。本机标定：桌面 `colors=130 std=29.4`，恢复/蓝屏 `colors=16 std=15.4`，
欢迎页（"正在准备 Windows"）`colors=22 std=27.5` → 判 flat。阈值可用
`-DesktopMinColors/-DesktopMinStd/-DesktopMinNonBlack/-DesktopStableFrames` 调；PNG 一律保留，判不准就看图。

## patch manifest 格式

`scripts\harness\patch_manifest.example.json` 可直接照抄。路径一律**相对来宾卷根**：

```json
{
  "byte_patches": [
    { "path": "Windows\\System32\\drivers\\vmbus.sys",
      "offset": "0x1234",
      "orig_hex": "0F 85 A1 00 00 00",
      "new_hex":  "90 90 90 90 90 90" }
  ],
  "file_replaces": [
    { "path": "Windows\\System32\\drivers\\vmbus.sys",
      "src": "work\\candidates\\vmbus_patched.sys",
      "sha256": "<可选，源文件期望哈希>" }
  ]
}
```

- `offset` 接受十进制或 `0x` 十六进制；`orig_hex`/`new_hex` 空格任意。
- `byte_patches` 是**有前置条件**的就地改写：先比对 `orig_hex`，不符整条拒（`precondition_mismatch`，
  `-ForcePatch` 才降级为警告）；写后回读比对 `new_hex`；每条记文件改前/改后整文件 sha256。
- `file_replaces` 整文件替换，拷完比对目标哈希 == 源哈希（给了 `sha256` 一并核对）。

**把候选补丁塞进测试 VHDX 的固定流程**

1. `copy work\harness\disks\Win10LiteCycle.vhdx work\harness\disks\candNN.vhdx`。
2. 写 `work\harness\manifests\candNN.json`（改字节用 `byte_patches`，换文件用 `file_replaces`）。
3. 跑上面第 2 条命令。
4. 看 `verdict.status` / `reason_codes` / `ntbtlog_hits` / `screen.png`；
   `vhd.sha256_before != sha256_after` 证明改动落盘。
5. 回干净态：重跑基线（重新 `DISM /Apply-Image`），或换回备份盘。

## 参数

`run_cycle.ps1`（用户入口）与 `cycle.ps1`（引擎）同名参数：

| 参数 | 默认 | 作用 |
|---|---|---|
| `-WimPath` / `-WimIndex` | `work\install.wim` / `1` | 部署镜像与索引 |
| `-TestVhd` | `work\harness\disks\<VmName>.vhdx` | 部署目标盘（不存在则建 40GB 动态盘） |
| `-VmName` | `Win10LiteCycle` | 测试 VM（不存在则建 Gen1） |
| `-PatchedVhd` | — | patch 模式：跳过部署，改这个盘再启动 |
| `-PatchManifest` | — | patch manifest（两种模式都可用） |
| `-OverlayFrom` | — | 覆盖式替换的目录树（两种模式都可用） |
| `-OverlayAllowBootFiles` | `false` | 允许覆盖 bootmgr/winload（默认拒绝） |
| `-BootTimeoutSec` | `300` | 等桌面上限 |
| `-PollSec` | `10` | 抓屏/判定轮询间隔 |
| `-CaptureScreen` | `true` | 关掉则 `boot_ok` 只剩离线证据 |
| `-OutJson` | `work\harness\runs\<ts>\verdict.json` | 判定输出，其目录即产物目录 |
| `-NoBoot` | `false` | 只部署/打补丁/取证，不启动 |
| `-EnableBootlog` | `true` | 部署后 `bcdedit /store ... bootlog on`，保证有 `ntbtlog.txt` |
| `-ForcePatch` | `false` | 前置字节不符仍继续写 |
| `-TimeoutMinutes` | `60` | wrapper 等判定的上限 |
| `-DryRun` | — | 只生成并打印 bootstrap 不执行 |

## 产物布局

```
work\harness\
  last_run.json                 # 最近一轮指针（running/done/error + 日志路径）
  history.log                   # 每轮一行：cycle/verdict/boot_ok/children/耗时
  repair_vm_paths.txt           # 目录改名后的 VM 路径修复记录
  probe_env.txt / probe_abort.txt
  disks\Win10LiteCycle.vhdx     # 基线测试盘
  _boot\boot_<ts>.ps1           # 生成的提权 bootstrap（可复现/可手查）
  baseline\{verdict.json,screen.png,samples\,cycle.log,summary.txt,rollback.txt.json}
  runs\<cycle_id>\...           # wrapper 未给 -OutJson 时的默认落点
```

每轮目录固定含：`cycle.log`、`verdict.json`、`summary.txt`、`screen.png`、`samples\frame_NN.png/.raw`、
`rollback.txt.json`、`guest_ntbtlog.txt`、`guest_setupapi.dev.log`；overlay/patch 轮还有
`overlay_report.json`、`_backup\`。

## 已内建的坑位防护

- `AutomaticCheckpointsEnabled=$false` + 快照清空后才允许格式化（否则检查点父盘被格式化 → NTFS 报废）。
- `Stop-VM` 等到 `Off` 再 `Mount-VHD`；挂载前清理上一轮崩溃留下的 stale mount / stale hive。
- 测试 VM 光驱**永不挂媒体**，BIOS 顺序 IDE 优先（可启动 ISO → WinPE 安装程序 → 假症状）。
- VM 配置里的旧绝对路径（`D:\Programs\IsoMaker\...`）自动重指向真实盘；盘不存在直接报错不挂空洞。
  （另：`scripts\harness\repair_vm_paths.ps1` 一次性修好了 `DonorCtrl` / `Win10LiteTest` 的失效路径。）
- RAW 盘自动 MBR 初始化 + 单 NTFS 分区；分区非 active 时置 active。
- 覆盖/改写一律回读校验；`vhd.sha256_before/after` 留痕；受 ACL 保护的系统文件自动 takeown/icacls 并恢复 ACL。
- 危险动作前先把回滚事实写 `rollback.txt.json`（原盘路径、原 DVD、原启动顺序、本轮是否建 VM/盘、改了哪些文件）。

## 限制

- 屏幕判定是启发式不含 OCR：`flat` 无法区分"蓝屏/恢复"与"Welcome 卡住"，看 `screen.png`。
- 镜像首登会抖（桌面→spinner→桌面），所以 `boot_ok` 要求连续稳定帧；`seconds_to_first_desktop`
  才是"第一次见到桌面"的时刻。默认超时 300s 留了余量。
- Gen1/BIOS 专用（`bcdboot /f BIOS` + MBR + active）。
- `-PatchedVhd` 就地改写目标盘；多候选并行比对请各自 `copy` 一份盘。
- 只采离线证据：不做客户机内心跳/`Copy-VMFile`（Lite 无 PowerShell、IC 未起，历史已证）。
- overlay 是"文件级覆盖"，不处理签名目录一致性之外的 boot 期完整性策略；`CatRoot` 覆盖是签名目录，
  是否被 CI 接受要看启动结果（这正是每轮要测的）。