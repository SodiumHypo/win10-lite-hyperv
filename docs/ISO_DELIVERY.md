# Win10Lite-HyperV-x64.iso · 交付说明

**交付物**：`work\out\Win10Lite-HyperV-x64.iso`
**大小**：2,099,193,856 B（≈ 1.96 GiB / 2.00 GB 显示值）
**SHA256**：`be832aa11466bd21f57d59bbe39c384a0d60d06c4d11797d7f484501446d37b2`
**构建**：`pycdlib 1.22.0` + Python 标准库（无 ADK / oscdimg / mkisofs / UltraISO）

## 里面是什么

| 组成 | 内容 |
|---|---|
| `sources\install.wim` | 魔改后的 Lite 镜像：`Win10 企业版 N LTSC 10.0.19044.2728 x64 zh-CN`，Index 1（sha256 `d961e83b…`，1,220,673,609 B） |
| `sources\boot.wim` | 供体 1909 的 WinPE（双索引保留），已注入 `Windows\System32\winpeshl.ini` + `isomaker_install.cmd`（sha256 `4b95475a…`，600,363,793 B） |
| 引导结构 | ISO9660 + Joliet + UDF 2.60 + El Torito：BIOS `boot/etfsboot.com`（noemul/seg=0/cnt=8）与 UEFI `efi/microsoft/boot/efisys.bin`（platform 0xEF），与供体 ISO **逐字节同哈希** |
| 自动装机 | WinPE 启动即执行：定位介质 → diskpart 建 MBR（500 MB 活动分区 S + 剩余 C）→ `dism /Apply-Image /Index:1` → `bcdboot C:\Windows /s S: /f BIOS` → 日志写 `C:\isomaker_install.log` → `wpeutil shutdown` |

无 `autounattend.xml`（该路线在 WinPE 下未走通，已弃用）。

## 怎么用（Hyper-V Gen1）

1. 新建 **第 1 代** 虚拟机，挂一个空的 ≥30 GB 硬盘，DVD 指向本 ISO，启动顺序 **CD 优先**。
2. 开机 → WinPE 自动装机（实测 48 秒装完并自动关机），**无需任何交互**。
3. 虚拟机变 Off 后，把 DVD 断开/清空，再启动 —— 从硬盘引导进入桌面（实测 146 秒）。
4. 装完即为成品系统：合成鼠标、合成键盘、光驱、VMBus 全部就位。

## 验收证据（本次实测，非推断）

| 项 | 结果 | 证据 |
|---|---|---|
| ISO 结构自检 | **26 checks / 26 PASS** | `work\out\verify_final.json` |
| ISO 内 install.wim 与冻结 WIM | 两命名空间（UDF + ISO9660）字节与 sha256 均一致 | 同上 `[wim]` 组 |
| El Torito 引导镜像 | 与供体 ISO 同 sha256（`f425e135…` / `7e96ce0b…`） | 同上 `[boot]` 组 |
| ISO 在 Windows 下可挂载 | 卷标 `WIN10LITE_HV`，UDF 可读 | 构建期实测 |
| 装机（Gen1，PE 自动） | PE 内 `image applied`、`bcdboot rc=0`，48 s 后自关机，磁盘 2.88 GB | `work\harness\runs\iso_pe_install3\` |
| 纯硬盘启动 | 146 s 到桌面，无蓝屏 | 同目录 `screens\disk_13.png` |
| `Enum\VMBUS` 子设备 | **14 个**（供体对照=14） | `work\finish\diag\iso_install_forensics.txt` |
| 鼠标 | `Class\{4d36e96f…}\0001` = **HID-compliant mouse** | 同上 |
| 键盘 | `Class\{4d36e96b…}\0001` = **Microsoft Hyper-V Virtual Keyboard** | 同上 |
| Hyper-V 驱动 | `winhv/vmbkmcl/hvsocket/vmbus/storvsc/vmgid/VMBusHID/hyperkbd` 全部就位 | 同上 |
| 服务 | `vmbus/storvsc` Start=0、`vmbushid/hyperkbd/vmgid` Start=3、`cdrom` Start=1 | 同上 |

## 回滚与重来

- 原始 `images\Win10Lite.esd` 全程未动。
- Stage A 前的 WIM：`work\install_preStageA.wim`（sha `d49012a9…`）。
- 重建 ISO 一条命令：`.\scripts\iso\rebuild.ps1 -Wim work\install.wim -BootWim work\finish\boot_isomaker.wim -SkipAnswer`
- 发布判据：认 `work\out\BUILD.json` 里的 `install_wim.sha256` / `boot_wim.sha256`，以及 `verify_final.json` 全 PASS；ISO 自身 sha256 每次重建都会变（时间戳）。

## 已知未完成项

**Stage B（集成服务：心跳 / Copy-VMFile / vmic* 五服务）未并入本 ISO。**
脚本已就绪但未执行：`scripts\stageb\apply_stageb.ps1`（`-DryRun` 支持、`Parameters\Winsock` 断言删除、
svchost 三组成员、`VMICTimeProvider`）、`verify_stageb.ps1`、`rollback_stageb.ps1`；
载荷抽取用 `scripts\harness\stageB_extract.ps1`（从 `work\donor_install.wim` 抽 `icsvc.dll` /
`vmictimeprovider.dll` + MUI + 覆盖它们的 cat）。
执行顺序：抽载荷 → `stageB_scan.py` 验用户态导入闭包 0 MISSING → `apply -DryRun` → 分轮 apply
（先只 `vmicheartbeat`）→ cycle 验证 → 写回 `work\install.wim` → 重建 ISO → 重跑本文件第「怎么用」的流程。

---

## 2026-12-07 22:25 追加（Stage B + 网卡 已并入）

- **交付 ISO 已重建**：`work\out\Win10Lite-HyperV-x64.iso`，**2,117,167,104 B，sha256 `89DDC25B9D71B19908C06D6F465B745C4647BD693D9BC1AC3BF27DF1761591B0`**
  - `sources\install.wim` = **1,238,648,441 B，sha256 `1B27BD974B85C16AFD2F0AC2917F1667F75B24214C3D5973D280F9E31B0ABE66`**（Stage A + Stage B + netvsc）
  - `sources\boot.wim` = 600,363,793 B，sha256 `4B95475A…`（Index 1/2 均注入）
  - 结构校验：`verify_final2.json` **24/24 PASS**
- **Stage B（集成服务）已在 `Win10LiteHV` 上实证**：`icsvc.dll` / `vmictimeprovider.dll`(+zh-CN MUI) 落地，
  5 个 `vmic*` 服务 + svchost 三组（`ICService` / `LocalSystemNetworkRestricted` 18 员 / `LocalServiceNetworkRestricted` 13 员）+
  `VMICTimeProvider` 写入；宿主侧 `键值对交换=确定`、`关闭=确定`、`时间同步=确定`，
  `来宾服务接口` 启用后 **`Copy-VMFile` 实测成功**（错误 0x800710DF 已消失）。
  唯一残留：`检测信号` 仍显示"无连接"（其余 4 项正常，不影响 Copy-VMFile/关机/时间同步）。
- **网卡（Tier 3）已并入**：`netvsc.sys` + `wnetvsc.inf` 用 `dism /Add-Driver` 装入 DriverStore，
  网卡接到 `Default Switch` 后客户机 DHCP 取得 **172.22.191.82**，链路通。
- **清理**：移除 4 台测试 VM（DonorCtrl/Win10LiteCycle/Win10LiteIso/Win10LiteTest）与过程文件，D 盘 122.3 GB → **174.8 GB（+52.5 GB）**；仅保留 `Win10LiteHV`。
