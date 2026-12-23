# 坏DJ转换工具箱

[English](README.md) · 简体中文 · [2.2.1 发行说明](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.2.1) · [校验值](SHA256SUMS-2.2.1.txt)

出门演出前，按碟机转换音乐副本，快速筛出需要复核的文件，用模拟盘练习 U 盘操作。

[Mac · Apple Silicon](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.1/HuaiDJ-Toolbox-2.2.1-Mac-Apple-Silicon.zip) · [Mac · Intel](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.1/HuaiDJ-Toolbox-2.2.1-Mac-Intel.zip) · [Windows x64](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.1/HuaiDJ-Toolbox-2.2.1-Windows-x64.zip)

![macOS 中文版用测试曲目显示音质检测结果](docs/images/quality.png)

## 第一次使用

- **Windows x64** 完整解压后打开 `HuaiDJ.Converter.exe`，保留旁边的文件夹。机型建议需要本机安装 Node.js。
- **macOS 13 及以上** 在「关于本机」确认芯片，解压对应版本，打开 `HuaiDJ.app`。Mac 版使用临时签名，未经 Apple 公证。Windows 版未签名。请先核对校验值。
- 按 Ctrl+O 或 ⌘O 添加一首测试曲目，选择演出机器，导出到新文件夹。核对副本和原件。转换无法补回已经丢失的声音细节。

## 三个入口

| 页面 | 怎么用 |
| --- | --- |
| 音频转换 | 选机器，导出副本。2.2.1 也保留了手动核对旧 WAV 附件的入口。 |
| 音质检测 | 先看一句结论，标记需复核时再展开详情。无法仅凭检测证明文件来源。 |
| U 盘工具 | 先保持模拟模式。选择碟机与确认目标盘是两件事。 |

> [!WARNING]
> 格式化会清空选中的分区，弹出影响整台设备。只测试过模拟设备和临时镜像，包括 1 TB 和 1 TiB FAT32。模拟结果不能作为拔出真实 U 盘的依据。

## 源码和反馈

这里维护 Mac 构建项目，可查看 [2.2.1 对应源码](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.1)。Windows 在本仓库提供成品。程序内仍有旧名称，双语说明对应中文界面。[反馈问题](https://github.com/huaidj/huaidj-toolbox-mac-ci/issues)时请注明系统、版本与合成样本复现方法，勿附私人音乐或日志。

© 2026 坏DJ · 第三方许可见随包声明。
