# 坏DJ转换工具箱 · Mac 23101.8

此目录是普通音频宿主的源码草稿，含十个 Swift 文件和三组独立测试。尚未接入现有构建或工作流，不提供可安装版本。未合并时可关闭草稿，合并后可回退新增此目录的提交。

- 转换、检测和 U 盘空白页保留原有三层动效。开启减少动态效果、暂停、窗口失焦或隐藏时停止。
- 选择下载目录只建立索引。点击载入才加入当天的普通音频。此审查稿的下载索引跳过带扩展名的目录。手动导入与工作进程仅接受 AIFF、AIF、WAV、MP3、M4A、FLAC、AAC、Opus 和 Ogg。
- 切到检测页会追加已核对的成功成品，保留手动行与已有结果。最多 500 项。移除后可主动恢复。点击开始检测才执行。替换文件、源文件、失败结果和取消批次不可作为新成品自动送检。
- 手动检查更新打开[中文版本页](https://huaidj.club/updates/toolbox/)。后台检查仅查看版本信息，不自动安装。忙碌、取消或网址不符时不打开页面。网络返回的版本信息不构成安装授权。
- 格式化只涉及已选的一个可写数据分区，保留分区表。父盘不超过 2 TB 时优先 FAT32，超过时使用 exFAT。单文件达到 4 GiB 时排除 FAT32。需核对备份并输入分区标识，确认限用一次，120 秒过期。卸载失败、目标变化和结果不明时停止。未确认的操作不可自动重试。

## 边界与复核

- 每次调用工作程序前后都核对原件。空闲时仅记录目录身份，写入前重新打开核对，结束时释放句柄。规格、原件和工作程序检查通过后才创建输出层级。报告以独占方式新建。保留子目录时拒绝链接和受保护目录。工作程序仍须在实际打开文件时独立核验路径并禁止覆盖。
- 无法确认结果或返回 `unknown_commit` 时标为「待核对」，不自动重试。所有批次输入均排除在自动送检之外。Finder 文件到达与入队时均核验身份，停止导入时取消待追加项。取消与结果未知同时发生时，整批不送检，未知项仍须手动核对。
- 正常卸载不消耗第二次授权。睡眠或离开时撤销待执行操作。卸载后重新比对卷名、文件系统及分区身份。格式化超时或读回不明时保留锁定。请勿重复操作。若仅记录准备失败且已清理，界面会提示检查本机空间和权限。
- 本次修订可单独回退，保留原草稿及现有构建。

## 复核范围

macOS 15，Apple Silicon，Swift 5 语言模式。生产文件位于 `source/macOS`。三份测试分别提供独立入口，须分开使用 `-D QA` 与对应隔离测试包标识。QA 下设备命令不可用。测试通过临时工作目录、手工构造的最小样本、模拟设备和注入的网页打开函数运行。请保留测试入口的环境检查。

[依赖清单](DEPENDENCIES.md)列出缺少的外部组件。此稿不含媒体工作程序、设备数据库、安装器、签名资料或发布流程。没有可用的工作程序时，不会借用已安装的旧版。真实转换、系统卷操作和安装均不在审查范围内。

# HuaiDJ Toolbox · Mac 23101.8

This draft contains ten Swift host files and three separate tests for ordinary audio. It is independent of the existing build and workflows. There is no installable release. Close the draft before merge or revert the commit that adds this directory after merge.

- Three empty states retain their layered motion. Reduce Motion, pause, loss of focus and occlusion stop motion.
- Selecting a folder indexes it. An explicit load adds files modified today. This review skips directories with filename extensions in the download index. Accepted files use AIFF, AIF, WAV, MP3, M4A, FLAC, AAC, Opus or Ogg extensions.
- Opening inspection appends verified exports while preserving manual entries and results. The limit is 500. Removed rows require explicit restoration. Analysis starts only on request. Replacements, inputs, failed results and cancelled batches cannot become new automatic entries.
- Manual update checks open the [English release notes](https://huaidj.club/updates/toolbox/en/). Background checks read metadata only. Busy state, cancellation and unexpected URLs block navigation. No automatic installation is included.
- Formatting is scoped to one selected writable data partition. FAT32 is preferred through 2 TB of parent device capacity. Larger devices require exFAT. A file of 4 GiB or more rules out FAT32. Backup acknowledgement and the partition identifier are required. Single-use confirmation expires after 120 seconds. An unresolved outcome stays locked.

## Review scope

The host targets Apple Silicon on macOS 15 in Swift 5 language mode. Each test has its own entry point. Build it separately with the ten host sources, the QA flag and its isolated bundle identifier. Retain all environment checks. Device commands are disabled in QA. The tests use temporary fixtures, simulated devices and injected browser actions.

See [Dependencies](DEPENDENCIES.md) for the missing host components. This tree includes no media workers, device database, installer, signing materials or deployment workflow. It cannot substitute an installed copy. Real media conversion, live volume operations and installation remain unverified.

## Safety and rollback

- Source identity is checked before and after each worker call. At rest, only the directory identity is retained. The host verifies it on reopen and releases handles after work. Source, settings and worker checks precede subfolder creation. Preserved subfolders reject links and protected paths. Reports use exclusive creation. Workers must independently validate paths at open time and prevent overwrites.
- An ambiguous response or `unknown_commit` requires manual verification and is excluded from retry. Automatic inspection excludes every batch input. Finder files are checked on arrival and admission. A cancelled batch with an uncertain write cannot publish any exports for inspection. Stopping an import also cancels queued events.
- A matching unmount is expected. Sleep and departure revoke pending approval. The volume name, filesystem and partition identity are verified after unmount. A timeout or unclear format readback retains the lock. Do not retry. A preparation error that leaves no reservation is reported separately.
- Revert the safety revision separately to retain the original draft and existing build.
