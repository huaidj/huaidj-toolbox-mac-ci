# HuaiDJ Toolbox

English · [简体中文](README.zh-CN.md) · [Release 2.2.1](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.2.1) · [SHA-256](SHA256SUMS-2.2.1.txt)

Prepare tracks for your DJ player. Convert copies, check suspect audio and rehearse USB operations on a simulated drive.

[Mac · Apple Silicon](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.1/HuaiDJ-Toolbox-2.2.1-Mac-Apple-Silicon.zip) · [Mac · Intel](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.1/HuaiDJ-Toolbox-2.2.1-Mac-Intel.zip) · [Windows x64](https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/v2.2.1/HuaiDJ-Toolbox-2.2.1-Windows-x64.zip)

![Audio checks with sample tracks in the Chinese macOS interface](docs/images/quality.png)

## First run

1. **Windows x64** — Extract the entire ZIP and run `HuaiDJ.Converter.exe`. Keep its companion folders in place. Player recommendations use a local Node.js installation.
2. **macOS 13+** — Check **About This Mac** for your chip. Extract the matching ZIP and open `HuaiDJ.app`. The Mac apps use ad hoc signatures and lack Apple notarization. The Windows build is unsigned. Verify the checksum before opening.
3. Add a disposable track with Ctrl+O or ⌘O. Choose a player in **音频转换** and export to a fresh folder. Compare the copy with your source. Conversion cannot recover missing audio detail.

## Three tools

| Page | Use it for |
| --- | --- |
| 音频转换 · Convert | Choose a player and export copies. Version 2.2.1 also has a manual check for legacy WAV attachments. |
| 音质检测 · Check | Read the short verdict first. Inspect details for tracks flagged for review. A check cannot prove provenance. |
| U 盘工具 · USB | Keep simulation selected. Player choice does not identify a drive. |

> [!WARNING]
> Formatting erases the selected partition. Eject affects the entire device. Only simulated devices and temporary images were tested, including 1 TB and 1 TiB FAT32. A simulation never confirms that a real drive is safe to remove.

## Build and support

This repository contains the Mac build project. [Tagged source](https://github.com/huaidj/huaidj-toolbox-mac-ci/tree/v2.2.1) corresponds to the release. Windows is distributed as a binary here. Older names remain in the applications. These guides cover the Chinese builds. [Report an issue](https://github.com/huaidj/huaidj-toolbox-mac-ci/issues) with the platform, version and synthetic reproduction steps. Omit private music and logs.

© 2026 坏DJ · See the bundled third-party notices.
