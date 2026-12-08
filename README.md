# Win10Lite-HyperV

**极简版 Hyper-V 特化 Windows 10 LTSC** —— 离线补全流水线 + 自动装机 ISO 构建。
*Minimal Hyper-V-ready Windows 10 LTSC lite image: offline servicing pipeline & bootable install ISO.*

## 这是什么

对象是一个被重度精简的 `Windows 10 企业版 N LTSC 2021（10.0.19044.2728, x64, zh-CN）` 镜像
（约 3.2 万文件）。精简掉了 Hyper-V 客机必需组件，导致合成键鼠、光驱、集成服务全部缺失。

本仓库用**纯 Windows 原生组件 + Python**（DISM / reg / bcdboot / Mount-VHD / pycdlib，
不用 ADK / oscdimg / 第三方刻录工具）离线补全这些功能，**同时保持精简**
（按 Tier 分级只补必需组件，默认不补 PowerShell 等重部件），并产出可启动的自动装机 ISO。

## 功能矩阵（2026-12-08 干净装机实测）

| 功能 | 状态 | 证据 |
|---|---|---|
| 合成鼠标 / 键盘 | ✅ | HID-compliant mouse / Microsoft Hyper-V Virtual Keyboard |
| 光驱（DVD/CD-ROM） | ✅ | cdrom.sys 落地、Start=1 |
| VMBus 总线子设备 | ✅ | 14 个（与完整供体对照一致） |
| 集成服务：键值对 / 关闭 / 时间同步 | ✅ | 宿主侧 Ok；IS 优雅关机实测成功 |
| 来宾服务接口 + Copy-VMFile | ✅ | 启用后 host→guest 复制实测落盘 |
| 合成网卡（netvsc） | ✅ | 驱动就位；DHCP 曾实测取址（个别启动获 APIPA，见已知限制） |
| 检测信号（heartbeat） | ⚠️ | NoContact，已知限制 |
| VSS（卷影复制） | ➖ | 设计不补（保持精简） |
| Gen1 启动 / 桌面 | ✅ | WinPE 48s 自动装机；硬盘启动 ~150s 到桌面，无蓝屏 |

## 快速开始

前提（**二进制不在本仓库**，体积超 GitHub 单文件限制，需自备/重建）：

- 原始精简镜像 ESD（来源见下文致谢）与 Windows 10 1909 供体 ISO（`sources/install.wim` 企业版 Index 2）
- Windows 宿主 + Hyper-V 模块 + Python（pywin32、pycdlib）；操作需管理员权限

```powershell
# 1) 离线补全（Phase 0 清点 → 驱动/注册表注入 → Stage B 集成服务），产出 work\install.wim
#    见 scripts/ 各 phase 脚本与 docs/stageA_rootcause.md 的诊断链
# 2) 重建装机 ISO（WinPE 自动装机：diskpart → dism /Apply-Image → bcdboot → 自关机）
.\scripts\iso\rebuild.ps1 -Wim work\install.wim -BootWim work\finish\boot_isomaker.wim -SkipAnswer
# 3) Hyper-V 第 1 代虚拟机：空盘 ≥30GB + DVD 指向 ISO + CD 优先 → 开机自动装机（约 48s）→
#    关机后断开 DVD → 再开机从硬盘进桌面（约 150s）
# 4) 验收：scripts\is_test.ps1（集成服务/Copy-VMFile/优雅关机/离线 forensics）
```

## 仓库结构

```
scripts/          全流水线：iso/（ISO 构建与校验）、harness/（装机验收）、stageb/（集成服务）、
                  phase 系列（清点/注入/部署/诊断）、regpriv.cs + regcopy.ps1（保护键解锁/复制助手）
docs/             ISO_DELIVERY.md（交付与验收）、stageA_rootcause.md（根因诊断链，含被推翻结论的更正）、
                  build/（BUILD.json 清单 + verify_final2.json 24/24 PASS）、is_test_2026-12-08.md
```

## 关键技术点与踩坑（详见 docs/stageA_rootcause.md）

- **"文件不存在"≠缺文件**：vmbus/storvsc 加载报错 2 的真因是缺 hypervisor 胶水驱动
  `winhv.sys / vmbkmcl.sys / hvsocket.sys`（导入表依赖闭包）。先查依赖，再怀疑别的。
- **DriverDatabase 保护 DACL**：SeBackup/SeRestore + `REG_OPTION_BACKUP_RESTORE` +
  DACL-only `RegSetKeySecurity` 解锁；进程内全量授权复制绕过 SYSTEM-only 子键。
- **跨 build 红线**：18363 供体驱动可注入 19044，但**不能换 winload/bootmgr**（拒载内核 0xc000a004）。
- **宿主自动检查点**会在格式化检查点父盘时毁掉 NTFS；部署前 `Set-VM -AutomaticCheckpointsEnabled $false`。
- WinPE 无人参与应答文件 schema 坑、PS 5.1 无 BOM 中文乱码、`reg query` 回显查询键自身、
  `Copy-VMFile` 仅支持 Host→Guest 等，均已在脚本与文档中规避。

## 已知限制

- 检测信号（heartbeat）宿主侧 NoContact（其余集成服务正常，不影响 Copy-VMFile/关机/时间同步）。
- VSS 不补（设计取舍）；`icsvc.dll.mui` 未带（仅影响服务显示名本地化）。
- 客机无 PowerShell（精简设计取舍）；远程管理走 Copy-VMFile / IS。
- 个别启动网卡获 APIPA 地址（Default Switch DHCP 偶发）；重拨或重启网络通常恢复。
- 仓库不含任何镜像二进制；按「快速开始」重建。

## 来源与致谢

- 原始精简镜像作者发布帖（无忧启动论坛）：<https://bbs.wuyou.net/forum.php?mod=viewthread&action=printable&tid=452875>
- 供体镜像：微软 Windows 10 1909 business editions ISO（自备）。
- 本项目仅离线 servicing 与打包脚本，不分发任何微软二进制。

## License

[MIT](LICENSE)
