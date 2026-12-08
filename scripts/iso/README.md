# IsoMaker — 装机 ISO 构建轨道（`scripts\iso\`）

用 **pycdlib + Python 标准库** 把「冻结的 install.wim」+「autounattend.xml」+「供体 ISO 的引导结构」
打成 Hyper-V Gen1（BIOS/MBR，同时带 UEFI El Torito 条目）能引导、能装机的 `.iso`。
不调用 oscdimg / mkisofs / ADK / UltraISO / 7z；不挂 VHDX、不碰 DISM 挂载——只读 ISO、读文件、组装、校验。

产物：`work\out\Win10Lite-HyperV-x64.iso` + `work\out\BUILD.json` + `work\out\verify.json`

---

## 一条构建命令

```powershell
.\scripts\iso\rebuild.ps1 -Wim work\install.wim
```

`rebuild.ps1` = 构建 + 校验 + 打印 sha256；每次覆盖输出、刷新 `BUILD.json`。
Stage B 之后追加 Tier 2 进 WIM，**同一条命令**重跑即可（没有任何写死的 WIM 哈希）。

**WinPE + DISM 自动装机变体**（换掉 `sources\boot.wim`，不放进 answer file）：

```powershell
.\scripts\iso\rebuild.ps1 `
  -Wim  work\install.wim `
  -BootWim work\finish\boot_isomaker.wim `
  -SkipAnswer
```

对应到 `build_iso.py` 的两个参数：

| 参数 | 作用 |
|---|---|
| `--boot-wim <path>` | 用该 WIM 替换 `sources\boot.wim`（其余内容不变）。构建前校验 WIM magic；`BUILD.json.inputs.boot_wim` 记 `source/size/sha256/overridden`；构建内部的硬判据与 `verify_iso.py` 都会要求 **ISO 内 `sources\boot.wim` 的 sha256 等于该文件**（UDF 与 ISO9660 两处都查，与 install.wim 同等严格） |
| `--skip-answer` | 不把 `autounattend.xml` 放进 ISO 根；硬判据反过来要求"根下没有 answer file"（`autounattend_absent`）。校验侧对应 `verify_iso.py --no-answer` |

等价的手写命令（参数全在这里）：

```powershell
D:\Software\Python\python.exe scripts\iso\build_iso.py `
  --stage work\iso_build\stage `
  --wim work\install.wim `
  --answer work\iso_build\autounattend.xml `
  --out work\out\Win10Lite-HyperV-x64.iso `
  --build-json work\out\BUILD.json
```

## 一条校验命令

```powershell
D:\Software\Python\python.exe scripts\iso\verify_iso.py `
  --iso work\out\Win10Lite-HyperV-x64.iso `
  --stage work\iso_build\stage `
  --build-json work\out\BUILD.json
# WinPE 变体再加：--boot-wim work\finish\boot_isomaker.wim [--no-answer]
```

`verify_iso.py` 只依赖 pycdlib 回读，不信任 `BUILD.json`；退出码 0 = 全绿。它逐条打印
`PASS/FAIL`，其中三条是**不可妥协的判据**：

1. ISO 内 `sources\install.wim`（UDF 与 ISO9660 两个命名空间都读）字节数与 sha256 == 快照；
2. ISO 的 El Torito 条目**参数**（media / load segment / sector count / boot indicator）与**引导镜像字节**
   与供体 ISO 里的那份逐一相等；
3. 若给了 `--boot-wim`（或 `BUILD.json` 里记了 `inputs.boot_wim`），ISO 内 `sources\boot.wim` 的
   sha256 必须等于该 WIM —— 与 install.wim 同等严格。

---

## 输入与可溯源

| 输入 | 说明 |
|---|---|
| `work\iso_build\stage\` | 供体 ISO 的 UDF 全树（除 `sources\install.wim`）。由 `stage_from_iso.py` 直读供体 ISO 生成；`work\iso_stage` 是别人铺的残缺副本，**不要用** |
| `work\install.wim` | 待冻结的系统镜像；构建时复制成 `work\iso_build\install_snapshot.wim`，**打的是快照** |
| `work\iso_build\autounattend.xml` | 无人值守应答文件，打在 ISO 根（ISO9660 + Joliet + UDF 三处都在） |
| 供体 ISO | `images\cn_windows_10_business_editions_version_1909_x64_dvd_0ca83907.iso`，只读它的 PVD / El Torito |

重新铺 stage（stage 丢了或要换供体时）：

```powershell
D:\Software\Python\python.exe scripts\iso\stage_from_iso.py `
  --iso images\cn_windows_10_business_editions_version_1909_x64_dvd_0ca83907.iso `
  --out work\iso_build\stage --manifest work\iso_build\stage_manifest.json
```

**WIM 快照为什么必须单独复制**：另一个轨道会持续改写 `work\install.wim`（Stage A/B 修复）。
`build_iso.py` 先等源文件 mtime 稳定（默认 15s），复制时边写边算 sha256，复制完再回读源文件比对；
源在复制期间变过就重试（默认 4 次），拿不到稳定快照就**拒绝构建**——宁可不产出，也不交付一个撕裂的 WIM。
快照的 sha256 / size / 源 mtime / 耗时全写进 `BUILD.json.inputs.install_wim`。

### `BUILD.json` 关键字段

```
iso.path / size / sha256 / volume_label / filesystem / joliet / joliet_note
toolchain.pycdlib / python                          # 复现用的工具链版本
inputs.install_wim.sha256 / size / source_mtime     # 打进 ISO 的那份 WIM 的身份
inputs.donor_iso                                    # 引导结构来源
boot_entries.donor_measured[]                       # 从供体实测出来的参数（含 resolve 证据）
boot_entries.written[]                              # 实际写进 ISO 的参数
content.files / total_bytes / joliet_shortened[]    # 内容清单
checks[]                                            # 硬判据明细（PASS/FAIL + 证据）
```

---

## El Torito 参数（供体实测，不是猜的）

从 `images\cn_..._1909_x64_dvd_0ca83907.iso` 的 boot catalog（LBA 22）直接读出来：

| 位置 | 结构 | media | load segment | sector count | boot image | sha256 |
|---|---|---|---|---|---|---|
| catalog+0x00 | Validation Entry | — | — | — | — | platform_id=0（x86），id_string=`Microsoft Corporation` |
| catalog+0x20 | Initial Entry（BIOS） | 0 = no-emulation | 0 | 8（=8×512=4096 B） | `/boot/etfsboot.com` 4096 B | `f425e135aac26b55e2bac655e62e2ce0b16255226c583d9ab43b2e93e8a6d932` |
| catalog+0x40 | Section Header | — | — | — | — | `0x91`（末段）+ platform `0xEF`（UEFI）+ 1 条条目 |
| catalog+0x60 | Section Entry（UEFI） | 0 = no-emulation | 0 | 1 | `/efi/microsoft/boot/efisys.bin` 1,474,560 B | `7e96ce0bcbb3c24301f122d30089ff508a7634b291a05003c77c2fcf5d93522f` |

产物 `boot.cat` 与供体**逐字节相同**，只有两个 `load RBA` 字段不同（引导镜像在 ISO 里的位置变了）：
`0x0205/0x0207`（供体）→ 本次 `0x093B/0x066B`。

---

## 最容易出错的参数（按踩坑概率排序）

1. **load segment**：0 表示"传统 0x7C0"，别想当然填 `0x7C00`（有工具会写成 0x7C00 → etfsboot 完全不执行，
   现象是黑屏光标闪）。本工具从供体读出来原样写回，`verify_iso.py` 会比对。
2. **no-emulation 的 sector count**：这是"要加载多少 512 字节扇区"，不是"镜像有多少 MB"。
   写小了 bootmgr 会被截断（`Bootmgr is corrupt` / `0xc000000f`）；写大了只是多读几个空扇区。
   `etfsboot.com` 4096 B → 8；供体的 UEFI 那个字段是 `1`（UEFI 固件按 FAT 头自己算长度，不看这个数），
   照抄即可，别"修正"成 2880。
3. **Joliet 每段 ≤ 64 字符**：供体树里有 18 个超长名（`sources\dlmanifests\microsoft-windows-ie-...`），
   Windows 自己也是 UDF-only 存这些名字。本工具在 **Joliet 命名空间**做确定性缩短（+ `~1` 去重），
   **UDF 与 ISO9660 名字不变**，引导链路上的每个路径都远低于 64。
4. **ISO9660 名字字符集**：pycdlib 只接受 `A-Z 0-9 _`，每段 ≤30 字符（interchange level 3，Windows CDFS 同样支持）。
   超长/带 `-` 的名字会被映射并**在目录内去重**；真名一直在 UDF 里。
5. **`pycdlib.add_fp()` 要求调用方保持文件对象打开**到 `iso.write()` 之后（否则 `ValueError: seek of closed file`）。
   本工具一律用 `add_file()`，由 pycdlib 管生命周期。
6. **UDF 名字有两种编码**（8-bit dstring / UCS-2BE）。回读时按"含 NUL → 视为 UCS-2"判断，
   否则 `list_children` 会 `Could not find path`（供体是 UCS-2，pycdlib 写出来是 8-bit）。
7. **>4GB 单文件**只能走 UDF；本次 `install.wim` 1.16 GB，ISO9660/Joliet 都装得下，不是问题。

---

## 风险：Lite 镜像可能不支持标准 `setup.exe` 路径

Lite 作者精简时常把 setup 相关组件砍掉。若 ISO 能引导进 WinPE 但安装报错/找不到映像，
第一嫌疑就是这条（不是引导结构——引导结构已被上面的硬判据锁死）。备用方案是
**WinPE 引导 + `dism /Apply-Image`**，为此构建脚本预留了口子：

```powershell
# 往 sources\ 里塞任意额外文件（可反复用，覆盖同名 stage 文件）
--extra-sources work\iso_build\extra_sources

# 往 ISO 根塞任意文件（可重复）
--add-root work\iso_build\winpeshl.ini --add-root work\iso_build\SetupComplete.cmd

# 应答文件改放 sources\ 而不是根
--answer-as sources
```

结构没有写死：`--stage/--wim/--out/--answer` 全部参数化，`--joliet 0` 可退回纯 ISO9660+UDF，
`--udf none` 可退回 ISO9660+Joliet（UDF 写入出问题时的应急档）。

## 本轮产物（Stage A 版）

```
ISO    work\out\Win10Lite-HyperV-x64.iso
size   2,095,988,736 B (≈2.10 GB)
sha256 6beb9b47d46cd28426318b5d6e94cd6b50c6adef6764fdc08d7ccded6bec96c7
WIM    install_snapshot.wim 1,220,673,609 B
       sha256 d961e83ba8dc1a0f24bbe4e0390427826d2e300c9618c7c19849308af43a3934
内容   85 目录 / 944 文件 / 2,091,698,284 B
文件系统  ISO9660(30字符) + Joliet(3) + UDF 2.60 + El Torito(BIOS+UEFI)
工具链   pycdlib 1.22.0 / CPython 3.12.9
```

Stage B 完成后重跑 `.\scripts\iso\rebuild.ps1 -Wim work\install.wim` 即得新版本，`BUILD.json` 自动刷新。

### 关于"可重复"

构建是**内容级可重复**、不是**位级可重复**：同一份 WIM/同样参数重跑两次，`install.wim`、
两个引导镜像、文件清单、El Torito 参数全部一致（`verify_iso.py` 每次都全绿），但 ISO 的 sha256 会变
——pycdlib 把"当前时间"写进卷描述符的时间戳字段。所以：
- 不要用 sha256 判断"是不是同一个构建"，用 `BUILD.json.inputs.install_wim.sha256` + `boot_entries`；
- 交付时记录当次 `BUILD.json` 里的 ISO sha256 即可（每次构建都会覆盖 `work\out\BUILD.json`）。
