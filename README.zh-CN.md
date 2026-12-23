# 坏DJ转换工具箱

[English](README.md) · 简体中文 · [v2.2.2 发行说明](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.2.2) · [校验值](SHA256SUMS-2.2.2.txt)

出门演出前，把曲目转成碟机可用的副本，快速筛出可疑音频，再用模拟盘预演 U 盘操作。

## 下载 2.2.2 · Windows x64

[**HuaiDJ-Toolbox-2.2.2-Windows-x64.zip**](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.2/HuaiDJ-Toolbox-2.2.2-Windows-x64.zip) — 225,463,519 字节 · 27 个文件 · 免安装压缩包，解压即用。

压缩包的 SHA-256：

```text
ac75d6e906ae98d304ffa6ba88fa2df7186cafb91ce0f68d1d115cd75c9295c5  HuaiDJ-Toolbox-2.2.2-Windows-x64.zip
```

`Get-FileHash` 的输出是大写，比对时忽略大小写即可。同一个校验值也保存在 [SHA256SUMS-2.2.2.txt](SHA256SUMS-2.2.2.txt)。

2.2.2 只有 **Windows x64** 版；macOS 仍使用较旧的 [v2.2.1](#旧版本-221)。

![中文 Windows 界面的音质检测页：my rekordbox mix.wav 的结论为「无法判断」](docs/images/quality-2.2.2.png)

*中文 Windows 界面，2.2.2 离屏套件截图。文件名含 “rekordbox” 的普通音频不再被误拒；这条测试曲目的结论是「无法判断」。*

![U 盘工具的模拟盘模式：1 TB 虚拟盘的 FAT32 格式化确认框](docs/images/usb-simulation-2.2.2.png)

*中文 Windows 界面，2.2.2 离屏套件截图。确认框写明目标是 1 TB 的模拟盘，不是真实 U 盘。模拟结果不能证明真实盘可以安全拔出。*

## 运行要求

- **Windows x64。** 压缩包 225 MB，解压后约 562 MB（27 个文件），请预留空间。
- 不用另装 .NET、Node.js，也没有安装程序：.NET 运行时、ffmpeg/ffprobe、音质检测组件和官方 Node.js v24.18.0 都在包里。
- 请完整解压并保留整个文件夹，不要只复制 `HuaiDJ.Converter.exe`。
- Windows 版未签名，SmartScreen 可能提示；请先核对哈希和下载来源。
- 只在 Windows x64 主机上验证过，未另行确认最低 Windows 版本。

## 第一次使用

在下载压缩包的文件夹里打开 PowerShell：

```powershell
Get-FileHash .\HuaiDJ-Toolbox-2.2.2-Windows-x64.zip -Algorithm SHA256
Expand-Archive .\HuaiDJ-Toolbox-2.2.2-Windows-x64.zip -DestinationPath .
.\HuaiDJ-Toolbox-2.2.2-Windows-x64\HuaiDJ.Converter.exe
```

`Get-FileHash` 显示的校验值要与上面的 SHA-256 一致（它是大写）。压缩包会解到 `HuaiDJ-Toolbox-2.2.2-Windows-x64\`，请让其中所有文件和文件夹保持在一起。第一次打开会看到 **坏DJ转换工具箱** 窗口停在 **音频转换** 页，顶部还有 **音质检测** 和 **U 盘工具** 两个标签页——这就是启动成功的标志。

接着：

1. 按 Ctrl+O，加入一首可以随便试的音频（不要用唯一副本）。
2. 在 **音频转换** 里选演出机器，用 **更改** 选一个新的输出文件夹，再点 **转换**。
3. 等该行显示 **已完成**，点 **打开结果** 或 **查看输出文件**，把副本和原件比一比。原文件不会被改动。

## 三个入口

| 页面 | 用途 |
| --- | --- |
| 音频转换 · Convert | 选演出机器，把副本导出到新文件夹；原件保留不动。 |
| 音质检测 · Check | 先看一句结论，结果可能是「无法判断」。它用于筛查，不能证明文件来源。 |
| U 盘工具 · USB | 在模拟设备或临时镜像上预演格式化与弹出。2.2.2 只在模拟模式验证过；选碟机和确认目标盘是两件事。 |

## 2.2.2 改了什么

- **Windows 包已自包含。** 压缩包内带单文件 .NET 程序、ffmpeg/ffprobe、`QualityCheck.exe`、U 盘脚本、许可文件，以及官方 Node.js v24.18.0 win-x64 运行时。不用另装 .NET，也不用装系统 Node.js。U 盘机型建议只会启动程序目录里的 `tools\runtime\node.exe`，不读 `Program Files`，也不走 `PATH`；随包运行时缺失时会直接报错，不会回退到系统 Node。
- **改名后的曲库目录会被拒绝。** 只要音频所在目录或任一上级目录里出现 `master.db`、`master.db-wal`、`master.db-shm`、`rekordbox.xml` 或 `export.pdb`，即使目录本身被改过名，也会按曲库拒绝。程序只看目录项名称，从不打开数据库内容。
- **文件名含 “rekordbox” 的普通音频重新放行。** 例如 `my rekordbox mix.wav` 可以正常检测与转换。符号链接和 junction 会先解析，再同时检查原路径和真实目标：指向普通音频的别名放行，指向受保护路径的别名仍然拒绝。
- **测试套件恢复并补强。** 38 项 WPF 离屏集成测试恢复可运行，走真实窗口逻辑并拉起真实的 `QualityCheck.exe` 子进程；U 盘模拟 29 项全部通过。macOS 的测试源码和构建步骤也恢复了，但只做了静态核对，没有重编 macOS 程序。
- **离屏参数改为白名单。** 只接受 `--offscreen <dest> [<input> [--smoke|--suite|--simulation]]`，其他参数一律以退出码 2 拒绝；`--suite`、`--simulation` 只存在于测试构建，发布包运行它们同样以退出码 2 结束。
- **不再包含 2.2.1 的旧 WAV 附件人工核对。** 2.2.2 只保留三个入口；没有试听、备注审核、CSV 回导，也不直接访问 rekordbox 曲库。

## 验证到哪一步

对 2.2.2 构建（fix4-r2）的独立复核只对 **离线自包含打包与证据链** 给出了 PASS，不等于真机、真实桌面、真实曲库、干净系统或签名验收。

以下在单台 Windows x64 主机、合成音频与虚拟镜像上验证：

| 项目 | 结果 |
| --- | --- |
| 独立复核 | PASS：静态 125/125、动态 44/44、`verify_fix4.py` 67/67、DELIVERABLES 141/141 |
| WPF 离屏套件 | 38/38：真实 WPF 窗口流程 + 真实 `QualityCheck.exe` 子进程；改名曲库拒绝能在界面显示；1 TB 虚拟 FAT32 的格式化 / 取消 / 拒绝 / 弹出 |
| U 盘模拟 | 29 项 PASS；55 个工作流用例，含 1 TB 与 1 TiB 稀疏 FAT32 镜像；物理磁盘请求 0 次 |
| 边界、CLI、音质 | 边界 v2 探针（Allows 54/54、SourcePath 23/23、AudioFiles 17/17）；Windows CLI 30/30；Mac 共享核心 CLI 在 Windows 宿主上 41/41；17 个音质样本、5 次同路径重试和取消 |
| 包完整性 | 27/27 个解压文件与包内一致；包内 `SHA256SUMS` 26/26 通过；干净重建得到逐字节相同的 DLL 与 EXE |
| 随包 Node.js | 官方 v24.18.0 win-x64；“无系统 Node”受控运行；把随包运行时改名后，相关链路直接失败，没有回退 |

尚未验证（仍然挂起）：

- 真实 Mac 构建与运行（`swiftc`/Xcode、`.app`、真机）；2.2.2 没有 macOS 包。
- 真实 U 盘、真实格式化或弹出、真实碟机/盘兼容性。
- 在真实桌面窗口里手动操作，以及 DPI、多屏表现。
- 真实的 rekordbox 曲库。
- 干净 OS/VM：这次的干净环境是同一台主机上的全新源码副本、空包缓存和受控环境。
- 代码签名、公证、安装程序；Windows 版未签名，是便携包。
- 测试主机以外的 Windows 版本；2.2.1 的 macOS 构建本轮没有复测。

## 限制与风险

> [!WARNING]
> **只测过模拟 U 盘和临时镜像。模拟结果永远不能证明真实盘可以安全操作。** 格式化会清空选中的分区，弹出会影响整台设备。不要在唯一副本上尝试；操作真实盘前请自行核对目标并备份。本版未验收真实 U 盘、真实格式化或真实碟机兼容性。

- **只有三个入口。** 音频转换、音质检测、U 盘工具。没有试听、备注审核、CSV 回导；不直接访问 rekordbox 数据库，曲库保护只看目录项名称。
- **转换补不回丢失的细节。** 把有损文件转成无损不会提升音质；请把副本和原件对比。转换只写新文件，原件不动。
- **音质检测只是筛查。** 结论可能是「无法判断」，也不能用来证明文件来源。
- **曲库保护按名称判断。** 目录名恰为 `PIONEER`、`PIONEER DJ`、`PioneerDJ`、`AlphaTheta`，名字含 `rekordbox`，带数据库扩展名，或含那五个标记文件名的目录都会被拒绝。如果标记文件本身也被改名，仅凭名称无法识别曲库；其他名称变体不会按名称拦下。
- **未签名、便携包。** Windows 可能弹出 SmartScreen 提示；请先核对 SHA-256 与来源。
- **卸载与回退。** 关闭程序后删除解压出来的文件夹即可；没有安装器或系统级安装。导出到别处的音频副本留在你保存的位置。需要旧版时见下一节；2.2.1 的 Windows 版需要本机安装 Node.js。

## 旧版本 2.2.1

2.2.1 仍是目前最新的 macOS 版本，也留作回退。它比 2.2.2 旧，本轮没有复测；2.2.2 没有 macOS 包。

| 平台 | 下载 |
| --- | --- |
| macOS 13 及以上，Apple 芯片 | [HuaiDJ-Toolbox-2.2.1-Mac-Apple-Silicon.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.1/HuaiDJ-Toolbox-2.2.1-Mac-Apple-Silicon.zip) |
| macOS 13 及以上，Intel | [HuaiDJ-Toolbox-2.2.1-Mac-Intel.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.1/HuaiDJ-Toolbox-2.2.1-Mac-Intel.zip) |
| Windows x64（已被 2.2.2 取代） | [HuaiDJ-Toolbox-2.2.1-Windows-x64.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.1/HuaiDJ-Toolbox-2.2.1-Windows-x64.zip) |

[2.2.1 发行说明](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.2.1) · [2.2.1 对应源码](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.1) · [SHA256SUMS-2.2.1.txt](SHA256SUMS-2.2.1.txt)

2.2.1 的 Mac 版使用临时签名、未经 Apple 公证；2.2.1 的 Windows 版需要本机安装 Node.js。上一版指南里的 [2.2.1 macOS 截图](docs/images/quality.png) 仍保留给旧版，它不是 2.2.2 的截图。

## 帮助与参与

- **反馈问题：** [提交 issue](https://github.com/huaidj/huaidj-toolbox-mac-ci/issues)。请写明 Windows 版本、包版本，以及用合成音频或临时镜像复现的步骤；不要附私人音乐、日志或真实曲库数据。
- **源码范围：** 本仓库包含 macOS 构建项目和共享核心；Windows 2.2.2 以二进制形式在本仓库发布。上一版的 macOS 与共享源码见 [v2.2.1](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.1)。
- **参与贡献：** 欢迎聚焦的修复和文档 PR；请保持三入口范围，使用合成夹具，并写清实际跑过的检查。
- **界面语言：** 程序界面为中文；英文与简体中文 README 内容对应。

## 许可

坏DJ转换工具箱以 GNU 通用公共许可证第 3 版（GPL-3.0）发布，见 [LICENSE](LICENSE)。Windows 压缩包内含 ffmpeg/ffprobe、.NET 运行时、Node.js v24.18.0 等第三方组件，各自许可和声明见包内 `licenses\` 与 `THIRD_PARTY_NOTICES.md`。

© 2026 坏DJ
