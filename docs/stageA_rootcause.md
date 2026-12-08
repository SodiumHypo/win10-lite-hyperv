# Stage A 根因分析（2026-12-07，实测证据链）

## 症状
首轮注入后 Guest 能进桌面，但：Enum\VMBUS 无子设备（合成鼠标/键盘/IS 全无线）；
cdrom 设备安装失败（setupapi.dev.log: `Device class {4d36e965-…} is not configurable /
Could not locate section [ClassInstall32]` → 0xe0000206）。

## 根因 1：boot-critical 驱动缺签名目录（catalog）
- DISM `/Add-Driver` 对跨 build boot-critical 驱动离线验签失败（Error 50），`/ForceUnsigned`
  只绕过**服务期**检查；**启动期 CI 仍验签**。
- 供体 DriverStore 仓库本身不含 .cat；inbox 驱动的签名目录在
  `System32\CatRoot\{F750E6C3-38EE-11D1-85E5-00C04FC295EE}\` 以**组件包目录**形式存在。
- Guest CatRoot 只有 oem7.cat（无关），故 vmbus.sys 等 boot 驱动被 CI 拒载 →
  ACPI\VMBus 设备节点已绑定（Service=vmbus、ConfigFlags=0）但总线无子设备。
  Lite 精简掉了 CodeIntegrity/Kernel-PnP 操作日志与 SCM 错误日志，故无可见报错（System.evtx 仅 32 事件）。
- **哈希匹配法定位目录**（scripts/match_catalogs.py）：PE Authenticode 哈希
  （排除 checksum 字段、security 目录项、证书表）→ 在 1237 个 cat 字节中搜digest：
  - vmbus.sys/vmbuspipe.dll/VMBusHID.sys/hyperkbd.sys/storvsc.sys/vmgid.sys/vmgencounter.sys
    → `Microsoft-Windows-Client-Features-Package04~31bf3856ad364e35~amd64~~10.0.18362.387.cat`
  - cdrom.sys → `Microsoft-Windows-Client-Desktop-Required-Package0110~31bf3856ad364e35~amd64~~10.0.18362.418.cat`
- 修复：仅复制这 2 个 cat 进 Lite CatRoot（phase1c_fix.ps1）。

## 根因 1b（最终根因，phase7/8 实测）：DISM 注入 = oem 包注册，boot 期源路径失效
- 供体对照实验（phase6）：完整 1909 镜像同宿主 Gen1 → Enum\VMBUS **14 个子设备齐全** → 宿主正常，问题镜像特有。
- phase7 对比 DriverDatabase\DriverPackages\wvmbus.inf_amd64_…：
  - Lite（DISM /Add-Driver 产物）：默认值=`oem1.inf`，含 `InfName`/`ImportDate`/
    **`OemPath=D:\Programs\IsoMaker\work\mount_donor\…`（宿主路径，guest 内不存在）**，Version blob 首字 `00FF`；
  - 供体（inbox）：默认值=`wvmbus.inf`，无 OemPath/InfName/ImportDate，Version 首字 `FFFF`。
  - boot 期对 oem 包按 OemPath 找包源/目录 → guest 内路径无效 → boot 驱动拒载；
    inbox 包走 CatRoot 组件目录（根因 1 已补）→ 供体正常。cdrom 为用户模式 PnP 安装（Start=1），
    用户模式验签搜 CatRoot 全库 → 不受 OemPath 影响，故 cdrom 先修复成功。
- 修复（phase8_inbox.ps1）：6 个包整键替换为供体 inbox 注册（DriverDatabase 包键 + Services 键），
  Windows\INF 放 inbox 名 INF、删 oem1-6.inf 孤儿，ACPI 已绑定驱动节点 InfPath 改 inbox 名。
  cdrom 保持 oem0（用户模式安装已验证成功）。

## 根因 3（phase11 屏幕实测）：登录挂起 "Welcome"
- phase8 用供体 install hive 整键替换 vmbus 服务键时带入 `Parameters\Winsock`
  （HelperDllName=wshhyperv.dll，**Lite 无此 DLL**）→ 用户模式 Winsock/网络初始化挂起 → 卡在欢迎屏。
  首轮 DISM 自建服务键无此子树故能进桌面。修复：删除该子树（phase12）。
- 教训：整键复制供体服务键会带入 Lite 缺失组件的注册项；复制前需核对依赖文件存在性。

## 根因 4（phase14 实锤）：DriverDatabase 包键 DACL 保护导致注册表写失败
- 错误文本="拒绝访问"；DACL=`SYSTEM FullControl / OWNER RIGHTS ReadPermissions / Everyone ReadKey`，
  Administrators 仅 owner（隐含 READ_CONTROL/WRITE_DAC，**无写数据权限**）→ reg add/delete/copy/import 全失败。
- 解锁尝试 1（phase15，失败）：owner 身份 OpenSubKey(ChangePermissions)——**OWNER RIGHTS ACE 存在时
  owner 隐含 WRITE_DAC 被取代**（仅 ReadPermissions）→ 仍拒绝。
- 解锁尝试 2（phase16v4，diag_priv2 在天然保护键上实锤）：**SeBackup/SeRestorePrivilege** +
  `RegOpenKeyEx(REG_OPTION_BACKUP_RESTORE=4)`（P/Invoke）→ RegistryKey.FromHandle →
  **DACL-only `RegSetKeySecurity`**（加 Administrators FullControl 可继承规则）→ 正常 reg delete/copy。
  关键机制事实（diag_priv2，NtQueryObject 实测）：
  1) backup/restore 打开的句柄 **GrantedAccess=0xFFFFFFFF**（任何特权组合都一样）——拒绝不在句柄授权层，
     而在 `RegSetKeySecurity` 内部特权检查：**写 DACL 需 SeRestore 启用**（仅 SeBackup → rc=5）。
  2) .NET `SetAccessControl` 连带写 owner 段：restore-only 时失败、both 时成功——不可靠；
     **DACL-only（SECURITY_INFORMATION=4）restore-only 即 rc=0**，写后普通 reg add/delete 立即可用。
  3) `AdjustTokenPrivileges` 返回 true 不代表特权已赋予——须查 GetLastError=1300 (NOT_ALL_ASSIGNED)。
  4) C# `SafeRegistryHandle` 构造要 IntPtr：`new IntPtr(unchecked((long)h.ToUInt64()))`（UIntPtr 直传编译错）。
  5) 保护 DACL 也在子键上 → 解锁须递归整棵现有树（.NET GetSubKeyNames 枚举）+ 解锁父键
     （reg copy 建键需父键 KEY_CREATE_SUB_KEY）。
  6) **`reg query <key>` 首行回显被查询键自身** → 按输出行递归会死循环（v2 CallDepthOverflow 4471 层）。
  7) 读不到 DACL 的 SYSTEM-only 键：合成 SYSTEM Full + Admin Full 规则直接 SetDacl。
  8) **v4 实测**：DACL-only 解锁后 reg delete/copy 对 6 包全部 exit=0、默认值成功转 inbox 名；
     但 SYSTEM-only 源子键（Configurations\*\Properties）reg.exe 读不了值 → copy 跳过/中止，
     3 处键数差 1（wvmbus 11/10、wgencounter 7/6、CDROM 6/5）→ 按验证门 discard。
     **v5 修法：进程内 CopyTree**（OpenRestore/CreateRestore 句柄 GrantedAccess 全量，读任何源键），
     键数验证也改进程内递归（reg query /s 打不开 SYSTEM-only 子键，计数偏低：wvmbus 实为 14 非 11）。
  9) **v5 实测**：.NET GetValue 对 REG_NONE/空属性值返回 null → SetValue 抛"值不能为 null"，
     3 棵树都停在 Properties\{…}\0019/0003。**v6 修法：原始字节级 CopyValue**
     （RegQueryValueEx/RegSetValueEx，类型原样保留）。smoke_copy.ps1 在一次性 CTRL hive 副本上
     对 3 个失败案例全绿（14/14、10/10、10/10）。共享助手：scripts/regcopy.ps1（CopyTree/
     KeyCountTree/KeyList，dot-source 复用）。
  机制验证：scripts/diag_priv2.ps1（DonorCtrl hive 一次性副本）；共享 C#：scripts/regpriv.cs
  （含 SetDacl / GrantedAccess 助手）。smoke_priv.ps1 用非保护键，证明力不足（勿再引用其结论）。
- 教训：离线 hive 保留原 DACL；reg 操作 exit=1 必须看错误文本，不得 Out-Null 吞掉。
- oemN.cat（phase12）单独不足以修复 boot 验签（OemPath 残留仍在），inbox 转换才是闭环。

## 根因 5（phase22/23 ntbtlog 实锤）：vmbus boot 加载路径解析到 SysWow64
- 干净部署后桌面+光驱通过，但 Enum\VMBUS 不存在。bootlog（bcdedit bootlog on → ntbtlog.txt）：
  107 驱动 LOADED（含 cdrom.sys、vmgencounter.sys、Wdf01000/WDFLDR），**vmbus.sys 两次
  NOT_LOADED 且路径=`\SystemRoot\SysWow64\drivers\vmbus.sys`**（该文件不存在），
  位置在 boot-start 序列内（serial 与 amdppm 之间）；System32 路径无任何 vmbus 记录。
- 文件层排除：guest drivers\vmbus.sys = x64/18362.387/哈希与 DriverStore 仓库一致；
  Services\vmbus Start=0、ImagePath=相对 "System32\drivers\vmbus.sys"（REG_EXPAND_SZ，与供体同）；
  Wdf01000=1.31.19041（KMDF 向下兼容 1.11 客户端）；guest ACPI\VMBus 节点无 ProblemCode。
- 假设：Gen1 BIOS 32 位启动环境把**相对 ImagePath** 的 System32 解析到 32 位系统目录 SysWow64；
  完整供体镜像可能 SysWow64\drivers 自带 vmbus.sys 故对照 VM 正常。phase24 分支验证：
  供体有→复制同名文件到 guest SysWow64\drivers；无→ImagePath 改绝对 \SystemRoot\System32\…。
  先在测试 VHDX 上验证（不动 WIM），通过后再回写 WIM。
- 附带差异（guest vs ctrl）：驱动节点 Class\{4d36e97d}\0019 InfPath 仍 oem1.inf（phase8 漏改）、
  devnode DeviceDesc/Mfg 字符串 @oem1.inf、缺 `Device Parameters\WDF` 子键——phase24 一并修（均 exit=0）。
- **phase24/25 排除**：供体 SysWow64\drivers **无** vmbus.sys（"供体自带"假设死）；
  Select\Current=1 且仅 ControlSet001（错控制集假设死）；绝对 ImagePath 写入成功 +
  **x64 vmbus.sys 已放入 SysWow64\drivers 后仍 NOT_LOADED 同路径** → 非缺文件问题，
  是该路径上的加载动作本身失败且不回退 System32。Services 里无 vmgencounter/storvsc 键名差异另查
  （vmgencounter 无服务键但驱动经 devnode 加载成功）。
- **phase26 无效测试**：winload.exe 受 WRP/TrustedInstaller ACL 保护，Copy-Item 静默失败
  （目标版本不变）→ 教训：**覆盖系统文件后必须哈希/版本校验**。
- **phase27 排除**：takeown+icacls 解锁后哈希校验替换供体 bootmgr+winload(18362.387) → 仍
  SysWow64 NOT_LOADED、子设备 0 → winload 版本假设死。
- 再解读：SysWow64 路径=**32 位调用者经 WOW64 文件系统重定向**（绝对 System32 也被重定向）；
  32 位调用者加载 x64 驱动必失败（文件已在 SysWow64 仍 NOT_LOADED 证实非缺文件）；
  **64 位内核侧加载记录完全缺失**才是真症状（供体可能靠内核 PnP 补载，未取供体 ntbtlog 对照）。
- **phase28 排除**：Start=1 仍 SysWow64 NOT_LOADED、子设备 0。
- **phase29 排除**：SYSTEM hive 全库搜 'SysWow64'/'vmbus.sys' → 无隐藏路径值（仅我们的 ImagePath）。
- **phase30 关键对照**：guest ntoskrnl/hal/disk/winload/services 全 x64（x86 假设死）；
  System.evtx 无任何 SCM 事件（Lite 精简）；**供体 ntbtlog = System32 vmbus LOADED + VMBusHID LOADED，
  且零 SysWow64 尝试** → SysWow64 尝试是 guest 特有，非普遍噪声。
- **phase31 排除**：启动后 Start 值未被 specialize/脚本改写；devnode 无 ProblemCode；
  SetupComplete/hklm 脚本无服务操纵。
- **重大更正（phase35 屏幕实锤）**：供体 18362 winload **拒载 19044 内核**
  （恢复屏 0xc000a004 "kernel is missing or contains errors"）→ **phase27/28/32/34 全部未进 OS，
  其"子设备 0/SysWow64/设置无效"数据全部无效**（ntbtlog 的 SysWow64 行=winload 阶段记录）。
  跨 build 只能换驱动/注册表，**不能换 winload/bootmgr**。phase35 已从 WIM 提取 Lite 原版回退（哈希校验）。
- 有效问题状态=phase20~24：Lite winload、rel ImagePath、Start=0、节点 InfPath/WDF 已修 →
  能进桌面、cdrom 成功，但 vmbus boot 加载 SysWow64 NOT_LOADED 且内核 PnP 不补载 → 子设备 0。
- phase33 排除：两签名 cat 在位、vmbus 哈希与供体一致、无活动 CI 策略、BCD 无实质差异、
  同组 volmgr 与 DriverStore 路径驱动均 LOADED（内核 PnP 加载能力正常）。
- **phase34/36 排除**：Lite 的 setupapi verbose 日志组件被精简（LogLevel=0x2000FFFF 有效启动也不写）。
- **phase37 判别（Run 键登录时 sc start，64 位 SCM）**：StartService 失败 2（找不到文件）、
  服务 WIN32_EXIT_CODE=31 (ERROR_GEN_FAILURE)；且 ImagePath 被启动期 PnP 按 INF 重写回绝对
  \SystemRoot\System32\…（phase32 的相对值被覆盖）。ntbtlog9 中 **storvsc 的 SysWow64 行只能来自
  登录时 sc start** → 64 位 SCM 的加载也记 SysWow64 → 重定向不在用户态 WOW64 层。
- **失败集规律（phase38 假设）**：失败=vmbus/storvsc/VMBusHID（**KMDF 客户端**）；
  成功=cdrom/volmgr/swenum/vmgencounter（WDM）。疑 Lite 的 KMDF 运行时对
  （Wdf01000.sys 1.31.19041 / WDFLDR.SYS）不一致或被精简 → KMDF 客户端 DriverEntry 绑定失败。
  phase38：双侧版本/哈希对比 + 换供体一致对（哈希校验）→ 启动验证子设备。

## 根因 6（phase43/44 实锤）：Lite 镜像含按内容哈希的 Hyper-V 驱动加载黑名单
- 现象：vmbus/storvsc/vmgid 的任何加载（boot/系统启动/sc start；任何 ImagePath 形式、任何服务名、
  任何文件名）都被改道 `\??\C:\Windows\SysWow64\drivers\<name>`（不存在）→ 错误 2/31；
  供体 ntbtlog 零 SysWow64 行（guest 特有）；运行时文件真实存在、非 reparse、全链二进制 x64。
- **判别实验**：改名（vmbus2.sys/vmbusX）仍败 → 非名字 hook；
  **换内容**：vmbusY=cdrom.sys 内容→RUNNING；vmbusZ=VMBusHID.sys 内容→RUNNING；
  vmgid（原服务）→败 → **按内容哈希黑名单**，集合={vmbus, storvsc, vmgid}(+待测 hyperkbd)。
- 推断 hook 位置：boot 期与运行期共用验签路径=CI.dll（疑 Lite 补丁）。
  **phase45 排除 CI**：nointegritychecks on 仍败；换供体原版 CI.dll（哈希校验）仍败。
- **phase46/47 静态扫描 0 命中**：31 候选二进制（ntoskrnl/winload/services/CI/ntdll/kernelbase/
  advapi32/sechost/PnP 链/驱动子系统/bootmgr）× 54 特征（raw/authenticode SHA256/SHA1 全量+16/8 字节前缀
  + SysWow64\drivers 字符串 ANSI/UTF16）→ 黑名单**非常量表形态**（运行时算哈希或表在别处/混淆）。
- 旁证补丁在内核层：供体原版 winload 拒载 Lite ntoskrnl（0xc000a004）= 内核签名被补丁破坏。
- **2026-12-07 ~19:00 用户批准有界最后一试，扫描未命中 → 按约定停止交付**（见 DELIVERY.md/PROGRESS.md）。
  恢复方向：动态逆向 ntoskrnl/winload 改道点；或原版 19044.2728 内核套件替换。
- **vmguest.iso 绕过候选（~19:10 用户提供，images/vmguest.iso）**：6.3.9600.16385 vmbus 哈希
  73e62869… ≠ 黑名单 AC13372A…；组件含 winhv.sys/vmbkmcl.sys（6.3 hypervisor glue，潜在依赖）
  与 update.cat（可入 CatRoot 补 CI）。**"哈希黑名单"结论尚未与"PE 内部字符串 hook"判别**
  （改名实验只排除了磁盘文件名/服务名；OriginalFilename 等内部字符串未排除）——vmguest 旧版
  （同 OriginalFilename、异哈希）正是判别源。phase51 判别脚本就绪，19:1x 被用户叫停未决；
  在飞一轮自收敛，结果落盘 work/guest_vmbusdiag7.txt（重拾时先读）。
  错误码解读：2=字符串 hook；577=哈希 hook 绕过但 CI 缺目录；31/1075=过 hook 但依赖/入口；RUNNING=绕过成立。
- **phase51 在飞一轮落盘结果（guest_vmbusdiag7.txt，19:1x 自收敛）**：vmbusG/storvscG（6.3.9600 内容、
  新服务名/新磁盘文件名）**均错误 2**（文件在盘；ntbtlog 未取因干净部署 BCD 无 bootlog）。
  → **hook 认 PE 内部身份字符串（OriginalFilename 等），非哈希**；"哈希黑名单"更正为"内容身份黑名单"。
  → **vmguest 同名旧版驱动绕过无效**；修复方向转：补丁内部字符串（破坏目录签名→需自签+testsigning
  或 nointegritychecks，安全代价）或动态逆向 hook 字符串比较点跳过。vmguest 保留价值=判别证据+6.3 组件源。
- 教训：精简镜像可能含**主动禁用补丁**，"缺失清单"思维不够；加载失败报"文件不存在"而文件在时，
  优先怀疑加载路径被改道（ntbtlog 路径 vs 配置路径对比是关键证据）。

## 根因 2：CDROM 设备类键被精简
- Lite SYSTEM 无 `Control\Class\{4d36e965-…}`；cdrom.inf 无 [ClassInstall32]（类靠 OS 预注册）。
- 修复：从供体 reg copy 类键（/s）。

## 附带修复
- storvsc `Parameters\BusType=0xa` 等（供体 reg copy）。

## 已排除的假设（勿再查）
- VM 配置版本：Gen1 v12.0 与 v9.0 对照实验均无子设备 → 非版本问题（对照 VM Win10LiteVer9 待清理）。
- ControlSet/LKG 回退：仅 ControlSet001 存在，Select Current=1。
- ServiceGroupOrder：含 System Bus Extender，正常。
- 蓝屏：无 MEMORY.DMP/Minidump；历次重启均干净（EventLog 6006），含一次计算机改名
  （WIN-QMJ1A2NH6C1→LONER）触发的重启；非崩溃循环。
- 宿主 VMBus offer：宿主 VmSwitch 日志每次启动均有 Vmbus start completed；非宿主问题。

## 方法论备注
- 离线验证 Guest PnP：Stop-VM（等 Off + 挂载重试）→ Mount-VHD -ReadOnly → reg load SYSTEM →
  查 Enum/Services；setupapi.dev.log 为 **ANSI** 编码；System.evtx 用 Get-WinEvent -Path 离线读。
- 屏幕客观验证：CIM `GetVirtualSystemThumbnailImage`（实际参数 WidthPixels/HeightPixels u16，
  ImageData u8[]，**前 4 字节大端总长头**，RGB565 LE）→ scripts/vm_thumb.ps1 + vm_thumbnail.py。
- bash 双引号会吞反斜杠：含 `\` 的正则一律写 .py 脚本文件，不内联。

## 根因 6 最终更正（2026-12-07 19:40，DSHUReverse 会话实证，推翻上文 hook 结论）
- **真因 = 镜像缺 hypervisor 胶水驱动 `winhv.sys` / `vmbkmcl.sys` / `hvsocket.sys`**。
  vmbus/storvsc/vmgid 的导入表依赖这些模块；加载器找不到依赖时报"文件不存在"（错误 2），
  ntbtlog 的 `SysWow64\drivers\<x>` 行只是加载器的 32 位回退尝试记录，**不等于路径被改道**。
- 上文"哈希黑名单→内容身份黑名单/hook"系列结论**全部推翻**：补齐胶水驱动（+按摘要匹配的 cat）后
  vmbus 正常枚举 **14 个子设备**，合成鼠标/键盘实测正常（证据：`work\finish\diag\iso_install_forensics.txt`、
  `work\out\ISO_DELIVERY.md` 验收表）。vmguest 旧版"绕过无效"的实验现象同样由依赖缺失解释
  （6.3 vmbus 同样依赖 winhv/vmbkmcl，而当时镜像里没有）。
- 教训（取代 hook 猜测）：**驱动加载报"文件不存在"而文件在盘时，先查导入表依赖闭包**；
  内容对照实验（换内容/改名）只能证明"与内容相关"，不能区分哈希 hook 与依赖缺失。
