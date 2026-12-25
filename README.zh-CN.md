# 坏DJ转换工具箱

[English](README.md) · 简体中文 · [v2.3.0 发行说明](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.3.0) · [校验值](SHA256SUMS-2.3.0.txt)

出门演出前，把曲目转成碟机可用的副本，快速筛出可疑音频，再用模拟盘预演 U 盘操作。

## 下载 2.3.0

### Windows x64

[**HuaiDJ-Toolbox-2.3.0-Windows-x64.zip**](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.3.0/HuaiDJ-Toolbox-2.3.0-Windows-x64.zip) — 225,136,301 字节 · 29 个文件 · 免安装压缩包，解压即用。

压缩包的 SHA-256：

```text
6047302875a3a47f0dbe635b250402650c16fc1843f7506835f084c896dcdc13  HuaiDJ-Toolbox-2.3.0-Windows-x64.zip
```

包内另附随包文件的 `SHA256SUMS.txt`（发行运行中 29/29 通过）；`HuaiDJ.Converter.exe` 的 SHA-256 为 `21c3bec920163d108980a121b6690c301b574590d40f9a4de64556122a35aafc`。

### macOS 13 及以上 · Apple 芯片与 Intel

按 Mac 的芯片选择对应压缩包。点击屏幕左上角的苹果菜单 →「关于本机」：显示「芯片」一栏（如 Apple M1、M2、M3、M4）的选 Apple 芯片版；显示「处理器」一栏且为 Intel 的选 Intel 版。

| 版本 | 下载 | 字节数 | 压缩包 SHA-256 |
| --- | --- | ---: | --- |
| Apple 芯片（arm64） | [HuaiDJ-Toolbox-2.3.0-Mac-Apple-Silicon.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.3.0/HuaiDJ-Toolbox-2.3.0-Mac-Apple-Silicon.zip) | 69,879,994 | `811659085aecfbb7e3b7cbe8bf51fde7b36b77f4a8a31cdfbbb595b5afc95b8b` |
| Intel（x86_64） | [HuaiDJ-Toolbox-2.3.0-Mac-Intel.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.3.0/HuaiDJ-Toolbox-2.3.0-Mac-Intel.zip) | 85,393,589 | `c141bb2a89a17fc16d045a28207e13b8d704f845b699eaba1ac0751ea6a2c0f0` |

两个 Mac 压缩包解压后都是 `HuaiDJ.app`。它们使用 **临时签名，未经 Apple 公证**；**只在 GitHub 托管的 macOS 15 CI 运行器（arm64 与 x86_64）上构建和测试，未在真实 Mac 上实测**。

`Get-FileHash` 输出大写，`shasum -a 256` 输出小写，比对时忽略大小写即可。相同的值保存在 [SHA256SUMS-2.3.0.txt](SHA256SUMS-2.3.0.txt)。

2.3.0 提供 **Windows x64、macOS Apple 芯片和 macOS Intel** 三个平台的包。

![中文 Windows 界面的音质检测页：my rekordbox mix.wav 的结论为「无法判断」](docs/images/quality-2.2.2.png)

*中文 Windows 界面，沿用 2.2.2 离屏套件截图（2.3.0 中该界面未变）。文件名含 “rekordbox” 的普通音频不再被误拒；这条测试曲目的结论是「无法判断」。*

![U 盘工具的模拟盘模式：1 TB 虚拟盘的 FAT32 格式化确认框](docs/images/usb-simulation-2.2.2.png)

*中文 Windows 界面，沿用 2.2.2 离屏套件截图（2.3.0 中模拟盘确认框未变）。确认框写明目标是 1 TB 的模拟盘，不是真实 U 盘。模拟结果不能证明真实盘可以安全拔出。*

## 运行要求

### Windows x64

- 压缩包 225 MB，解压后约 562 MB（29 个文件），请预留空间。
- 不用另装 .NET、Node.js，也没有安装程序：.NET 运行时、ffmpeg/ffprobe、音质检测组件和官方 Node.js v24.18.0 都在包里。
- 请完整解压并保留整个文件夹，不要只复制 `HuaiDJ.Converter.exe`。
- Windows 版未签名，SmartScreen 可能提示；请先核对哈希和下载来源。
- 只在 Windows x64 主机上验证过，未另行确认最低 Windows 版本。

### macOS 13 及以上

- **Apple 芯片（arm64）或 Intel（x86_64）：** 下载对应版本。压缩包解压后得到 `HuaiDJ.app`，请保留完整的应用包。
- 应用内含 Swift 外壳、自包含 .NET 的共享 C# 音频 helper、Rust 音质检测 helper 以及 ffmpeg/ffprobe；不用另装 .NET、Rust 或 Node.js。
- Mac 版使用临时签名（`codesign --sign -`），**未经 Apple 公证**。Gatekeeper 可能阻止首次打开；请先核对 SHA-256 和下载来源。
- 只在 GitHub 托管的 macOS 15 运行器（arm64 与 x86_64）上构建和测试，**未在真实 Mac 上实测**。其他 macOS 版本、真实 U 盘/碟机和真人桌面交互都未验收。

## 第一次使用

### Windows

在下载压缩包的文件夹里打开 PowerShell：

```powershell
Get-FileHash .\HuaiDJ-Toolbox-2.3.0-Windows-x64.zip -Algorithm SHA256
Expand-Archive .\HuaiDJ-Toolbox-2.3.0-Windows-x64.zip -DestinationPath .
.\HuaiDJ-Toolbox-2.3.0-Windows-x64\HuaiDJ.Converter.exe
```

`Get-FileHash` 显示的校验值要与上面的 SHA-256 一致（它是大写）。压缩包会解到 `HuaiDJ-Toolbox-2.3.0-Windows-x64\`，请让其中所有文件和文件夹保持在一起。第一次打开会看到 **坏DJ转换工具箱** 窗口停在 **音频转换** 页，顶部还有 **音质检测** 和 **U 盘工具** 两个标签页——这就是启动成功的标志。

接着：

1. 按 Ctrl+O，加入一首可以随便试的音频（不要用唯一副本）。
2. 在 **音频转换** 里选演出机器，用 **更改** 选一个新的输出文件夹，再点 **转换**。
3. 等该行显示 **已完成**，点 **打开结果** 或 **查看输出文件**，把副本和原件比一比。原文件不会被改动。

### macOS

核对压缩包、解压并打开应用：

```bash
shasum -a 256 ~/Downloads/HuaiDJ-Toolbox-2.3.0-Mac-Apple-Silicon.zip
ditto -x -k ~/Downloads/HuaiDJ-Toolbox-2.3.0-Mac-Apple-Silicon.zip ~/Desktop
open ~/Desktop/HuaiDJ.app
```

Intel Mac 请改用对应的 Intel 压缩包。第一次打开会看到 **坏DJ转换工具箱** 窗口停在 **音频转换** 页，顶部还有 **音质检测** 和 **U 盘工具**。⌘O 添加音频，⌥1 转换，⌥2 检测，⌥3 打开 U 盘工具。若 Gatekeeper 阻止首次打开，请先核对 SHA-256；确认来源可信后，才在访达中按住 Control 点按应用并选择「打开」。

## 三个入口

| 页面 | 用途 |
| --- | --- |
| 音频转换 · Convert | 选演出机器，把副本导出到新文件夹；原件保留不动。 |
| 音质检测 · Check | 先看一句结论，结果可能是「无法判断」。它用于筛查，不能证明文件来源。 |
| U 盘工具 · USB | 在模拟设备或临时镜像上预演格式化与弹出；2.3.0 也能列出真实单分区 U 盘，支持检查 / 安全弹出、预览并快速格式化为 FAT32（需管理员）。多分区盘不会被列出；真实格式化与弹出仍未验收。 |

## 2.3.0 改了什么

- **Windows 支持本地解密：** NCM、QQ QMC/QTag/MusicEx、酷狗 KGM/VPR/KGG、酷我 KWM；NCM 导入只读文件头，转换时才逐首解密。
- **macOS 2.3.0 新增 NCM：** 纯 C# 本地解密。NCM 拖入只读头信息，转换时解密并写回标题/艺人/专辑/封面；Mac 暂不含 QQ/酷狗/酷我加密。
- **统一文件名/标签规则：** 输出保留“艺人 - 歌名”原名；缺标签时从文件名补齐；AIFF 导出后回读校验 title/artist/album。
- **多音轨文件不再静默只取第一轨：** 检测到 2 条及以上音轨时，在读取阶段直接报错“仅支持单音轨文件”，不产生输出。
- **Windows 音质检测接入 K1–K9 取证内核**（`huaidj-quality-forensics`）：结果并入现有五字段“说明”，有转码/升采样/增强线索时升级为“需复核”；K8 无配对样本时不执行。仍只报可复核线索，不证明真无损或母带来源。
- **Windows 真实 U 盘工具仅保留真实路径：** 自动发现单分区 USB，可检查/安全弹出或直接预览并快速格式化为 FAT32（需管理员）；不再强制先选演出设备。
- **二次启动转发：** 程序已运行时再次用文件启动，会转发到已有窗口的导入队列。
- **随包完整性：** Node、usb 脚本、ffmpeg/ffprobe、RekordRipperHelper、QualityCheck、HuaiFat 均做固定 SHA-256 校验（发行运行 29/29 通过）。

## 2.2.2 改了什么

- **Windows 包已自包含。** 压缩包内带单文件 .NET 程序、ffmpeg/ffprobe、`QualityCheck.exe`、U 盘脚本、许可文件，以及官方 Node.js v24.18.0 win-x64 运行时。不用另装 .NET，也不用装系统 Node.js。U 盘机型建议只会启动程序目录里的 `tools\runtime\node.exe`，不读 `Program Files`，也不走 `PATH`；随包运行时缺失时会直接报错，不会回退到系统 Node。
- **改名后的曲库目录会被拒绝。** 只要音频所在目录或任一上级目录里出现 `master.db`、`master.db-wal`、`master.db-shm`、`rekordbox.xml` 或 `export.pdb`，即使目录本身被改过名，也会按曲库拒绝。程序只看目录项名称，从不打开数据库内容。
- **文件名含 “rekordbox” 的普通音频重新放行。** 例如 `my rekordbox mix.wav` 可以正常检测与转换。符号链接和 junction 会先解析，再同时检查原路径和真实目标：指向普通音频的别名放行，指向受保护路径的别名仍然拒绝。
- **测试套件恢复并补强。** 38 项 WPF 离屏集成测试恢复可运行，走真实窗口逻辑并拉起真实的 `QualityCheck.exe` 子进程；U 盘模拟 29 项全部通过。macOS 恢复的 QA 探针（队列/媒体检查、模拟 U 盘与界面截图）、parity 检查、RC4/WmaCheck/matrix 套件以及 17 个样本的 quality04 套件，现已在 GitHub macOS 15 CI 的 arm64 和 x86_64 上编译并通过。
- **macOS 2.2.2 包。** Apple 芯片与 Intel 版由 `macOS/build.sh` 在 GitHub 托管的 macOS 15 运行器上从 fix4-r2 源码组装：编译 Swift/C 与 Rust helper、发布自包含 C# helper、临时签名、深度校验、打包并回读压缩包。
- **离屏参数改为白名单。** 只接受 `--offscreen <dest> [<input> [--smoke|--suite|--simulation]]`，其他参数一律以退出码 2 拒绝；`--suite`、`--simulation` 只存在于测试构建，发布包运行它们同样以退出码 2 结束。
- **不再包含 2.2.1 的旧 WAV 附件人工核对。** 2.2.2 只保留三个入口；没有试听、备注审核、CSV 回导，也不直接访问 rekordbox 曲库。

## 验证到哪一步

2.3.0 发行运行的验证摘要（更早的 2.2.2 证据表保留在下方作历史记录）：

- **Windows：** 7 种输出格式、8 种额外输入格式矩阵通过；真实 NCM（FLAC/MP3 载荷）与合成 QMC 冒烟通过；合成 NCM 回归通过；双音轨 MP4 明确被拒且 0 输出；100 个 NCM 导入并渲染队列约 1–2 秒；新版 QualityCheck 在 WAV/MP3 上输出 K1–K9 结果并保持五字段。
- **macOS：** GitHub Actions 两个架构 `scope=all` 合成 CLI 回归（547 矩阵、RC4、WmaCheck、统一命名/AIFF、合成 NCM）通过；`scope=desktop` 原生构建/临时签名与 LaunchCheck 通过。相关运行：all `51733390096` / `51733398931`，desktop `51733406687` / `51733414485`，launch `51737471809` / `51737481347`。
- **随包完整性：** Windows 包内 `SHA256SUMS.txt` 29/29 通过；`HuaiDJ.Converter.exe` SHA-256 `21c3bec920163d108980a121b6690c301b574590d40f9a4de64556122a35aafc`。

两者都不等于真机、真实桌面、真实曲库、干净系统或 Apple 签名/公证验收。历史记录：对 2.2.2 Windows 构建（fix4-r2）的独立复核只对 **离线自包含打包与证据链** 给出了 PASS；两个 macOS 2.2.2 包只在 GitHub 托管的 macOS 15 运行器上构建和测试。

以下在单台 Windows x64 主机、合成音频与虚拟镜像上验证（2.2.2）：

| 项目 | 结果 |
| --- | --- |
| 独立复核 | PASS：静态 125/125、动态 44/44、`verify_fix4.py` 67/67、DELIVERABLES 141/141 |
| WPF 离屏套件 | 38/38：真实 WPF 窗口流程 + 真实 `QualityCheck.exe` 子进程；改名曲库拒绝能在界面显示；1 TB 虚拟 FAT32 的格式化 / 取消 / 拒绝 / 弹出 |
| U 盘模拟 | 29 项 PASS；55 个工作流用例，含 1 TB 与 1 TiB 稀疏 FAT32 镜像；物理磁盘请求 0 次 |
| 边界、CLI、音质 | 边界 v2 探针（Allows 54/54、SourcePath 23/23、AudioFiles 17/17）；Windows CLI 30/30；Mac 共享核心 CLI 在 Windows 宿主上 41/41；17 个音质样本、5 次同路径重试和取消 |
| 包完整性 | 27/27 个解压文件与包内一致；包内 `SHA256SUMS` 26/26 通过；干净重建得到逐字节相同的 DLL 与 EXE |
| 随包 Node.js | 官方 v24.18.0 win-x64；“无系统 Node”受控运行；把随包运行时改名后，相关链路直接失败，没有回退 |

以下在 GitHub 托管的 macOS 15 CI 运行器上验证，不是实体 Mac（2.2.2）：

| 项目 | Apple 芯片，运行 51324700276（`macos-15`） | Intel，运行 51324718674（`macos-15-intel`） |
| --- | --- | --- |
| 构建 | 编译 Swift/C 与 Rust helper；发布自包含 C# helper；组装 arm64 的 `HuaiDJ.app` 2.2.2 | 同样流程，x86_64 |
| 签名与打包 | 临时签名；`codesign --verify --deep --strict` 通过；重新解压压缩包并复核；`LaunchCheck` GUI PASS（访达启动、单一主窗口、再次打开保持同一 PID、干净退出） | x86_64 同样通过 |
| QA 探针 | `USB PASS: simulations only`；`QUEUE PASS`（元数据、转换、重复添加、并行、保护、取消、报告、改名、复核、界面截图） | x86_64 同样通过 |
| parity 与套件 | `PARITY PASS`（标签/职责/发行日期/封面、AAC 44.1/48k、边界 v2）；quality04 17 个样本 + 5 次同路径重试 + GUI stdin 取消；RC4、WmaCheck、matrix 套件退出码 0 | x86_64 同样通过 |
| 回执 | `MAC RECEIPT arm64 ab8448f5… 69877763` | `MAC RECEIPT x86_64 cdd30423… 85394695` |

尚未验证（2.3.0 仍然挂起）：

- 实体 Mac 硬件与真人访达/GUI 操作：Mac 应用只在 GitHub 托管的 macOS 15 运行器上运行过。
- 真实 U 盘、真实格式化或弹出、真实碟机/盘兼容性。实测过的爱国者 U350 是双分区（29 GB FAT32 + 0.29 GB 隐藏分区）且含 PIONEER rekordbox 曲库，2.3.0 扫描器只接受单分区，因此不会列出它。未实际清空任何真实 U 盘。
- 酷狗/酷我真实样本、需要显式密钥的 QQ MusicEx/KGG 未实测（按用户要求不作为重点）。
- 在真实桌面窗口里手动操作，以及 DPI、多屏表现。
- 真实的 rekordbox 曲库。
- 干净 OS/VM：目前的干净环境只是同一台主机上的受控重建。
- Apple 代码签名/公证、安装程序；Mac 版是临时签名、未公证；Windows 版未签名，是便携包。
- 测试主机以外的 Windows 版本；旧构建本轮没有复测。

## 限制与风险

> [!WARNING]
> **只完整测过模拟 U 盘和临时镜像。模拟结果永远不能证明真实盘可以安全操作。** 格式化会清空选中的分区，弹出会影响整台设备。不要在唯一副本上尝试；操作真实盘前请自行核对目标并备份。本版未验收真实 U 盘、真实格式化或真实碟机兼容性。

- **只有三个入口。** 音频转换、音质检测、U 盘工具。没有试听、备注审核、CSV 回导；不直接访问 rekordbox 数据库，曲库保护只看目录项名称。
- **解密范围。** Windows 支持 NCM、QQ QMC/QTag/MusicEx、酷狗 KGM/VPR/KGG、酷我 KWM；Mac 版只支持 NCM（不含 QQ/酷狗/酷我加密）。酷狗/酷我真实样本与需要显式密钥的 QQ 变体未实测。
- **转换补不回丢失的细节。** 把有损文件转成无损不会提升音质；请把副本和原件对比。转换只写新文件，原件不动。
- **音质检测只是筛查。** 结论可能是「无法判断」，也不能用来证明文件来源。K1–K9 取证内核只把线索升级成「需复核」，不证明真无损或母带来源；机型建议仍是 13 个硬编码型号，K1–K9 目前只接入 Windows QualityCheck。
- **曲库保护按名称判断。** 目录名恰为 `PIONEER`、`PIONEER DJ`、`PioneerDJ`、`AlphaTheta`，名字含 `rekordbox`，带数据库扩展名，或含那五个标记文件名的目录都会被拒绝。如果标记文件本身也被改名，仅凭名称无法识别曲库；其他名称变体不会按名称拦下。
- **未签名/临时签名、便携包。** Windows 可能弹出 SmartScreen 提示；Mac 版是临时签名、未公证，Gatekeeper 可能阻止首次打开。请先核对 SHA-256 与来源。
- **卸载与回退。** 关闭程序后删除解压出来的文件夹即可（macOS 为 `HuaiDJ.app`）；没有安装器或系统级安装。导出到别处的音频副本留在你保存的位置。需要旧版时见下一节。

## 旧版本 2.2.2

2.2.2 留作回退。2.3.0 在 Windows 和 macOS 上均已取代它；2.2.2 的资产本轮没有复测。

| 平台 | 下载 |
| --- | --- |
| macOS 13 及以上，Apple 芯片 | [HuaiDJ-Toolbox-2.2.2-Mac-Apple-Silicon.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.2/HuaiDJ-Toolbox-2.2.2-Mac-Apple-Silicon.zip) |
| macOS 13 及以上，Intel | [HuaiDJ-Toolbox-2.2.2-Mac-Intel.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.2/HuaiDJ-Toolbox-2.2.2-Mac-Intel.zip) |
| Windows x64（已被 2.3.0 取代） | [HuaiDJ-Toolbox-2.2.2-Windows-x64.zip](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.2/HuaiDJ-Toolbox-2.2.2-Windows-x64.zip) |

[2.2.2 发行说明](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.2.2) · [2.2.2 对应源码](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.2) · [SHA256SUMS-2.2.2.txt](SHA256SUMS-2.2.2.txt) · 更早的 2.2.1 资产：[发行页](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.2.1) · [SHA256SUMS-2.2.1.txt](SHA256SUMS-2.2.1.txt)

2.2.x 的 Mac 版使用临时签名、未经 Apple 公证；2.2.1 的 Windows 版需要本机安装 Node.js。

## 帮助与参与

- **反馈问题：** [提交 issue](https://github.com/huaidj/huaidj-toolbox-mac-ci/issues)。请写明 Windows 或 macOS 版本、Mac 芯片（如适用）、包版本，以及用合成音频或临时镜像复现的步骤；不要附私人音乐、日志或真实曲库数据。
- **源码范围：** 主分支包含当前 macOS 构建项目（`macOS/`、`engine/`、`detector/`、`tests/`）和共享核心；CI 从 `release/toolbox-2.3.0-unified` 分支构建 Mac 包。Windows 版以二进制形式在本仓库发布；更早的源码见 [v2.2.2](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.2) / [v2.2.1](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.1)。
- **参与贡献：** 欢迎聚焦的修复和文档 PR；请保持三入口范围，使用合成夹具，并写清实际跑过的检查。
- **界面语言：** 程序界面为中文；英文与简体中文 README 内容对应。

## 许可

坏DJ转换工具箱以 GNU 通用公共许可证第 3 版（GPL-3.0）发布，见 [LICENSE](LICENSE)。Windows 压缩包内含 ffmpeg/ffprobe、.NET 运行时、Node.js v24.18.0 等第三方组件，各自许可和声明见包内 `licenses\` 与 `THIRD_PARTY_NOTICES.md`。Mac 压缩包内含 ffmpeg/ffprobe 与 .NET 运行时组件，适用各自的许可。

© 2026 坏DJ
