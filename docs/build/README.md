# work\out — 交付物

| 文件 | 说明 |
|---|---|
| `Win10Lite-HyperV-x64.iso` | 装机 ISO（ISO9660 + Joliet + UDF 2.60 + El Torito BIOS/UEFI），Hyper-V Gen1 用 |
| `BUILD.json` | 构建清单：输入哈希、pycdlib 版本、El Torito 参数、文件数/总大小、ISO sha256、时间戳、硬判据明细 |
| `verify.json` | `verify_iso.py` 的逐条 PASS/FAIL 结果 |

## 重建 / 校验

```powershell
.\scripts\iso\rebuild.ps1 -Wim work\install.wim          # 构建 + 校验 + 打印 sha256
D:\Software\Python\python.exe scripts\iso\verify_iso.py --iso work\out\Win10Lite-HyperV-x64.iso --stage work\iso_build\stage --build-json work\out\BUILD.json
```

技术细节、El Torito 参数表、踩坑清单：`scripts\iso\README.md`。

当前产物（Stage A）：`Win10Lite-HyperV-x64.iso` 2,095,988,736 B，
sha256 `6beb9b47d46cd28426318b5d6e94cd6b50c6adef6764fdc08d7ccded6bec96c7`，
内含 `install.wim` sha256 `d961e83ba8dc1a0f24bbe4e0390427826d2e300c9618c7c19849308af43a3934`。
ISO 的 sha256 每次重建都会变（卷时间戳），判断"同一份构建"请看 `BUILD.json` 里的 WIM 哈希。

装机时挂这块 ISO 到 Gen1 虚拟机即可；应答文件已打进 ISO 根，装 Index 1、清空 Disk 0、
自动分区（System Reserved + C:）、建 `litemaker` / `P@ssw0rd123` 本地管理员并自动登录。
