# 依赖与许可 / Dependencies and permissions

| 范围 / Scope | 中文 | English |
|---|---|---|
| Swift 与平台框架 | 使用 macOS SDK 自带的 SwiftUI、AppKit、Combine、Foundation、Darwin、ImageIO、UniformTypeIdentifiers、JavaScriptCore、DiskArbitration 与 IOKit。FoundationNetworking 有条件导入。没有复制 SDK 或引入第三方包。 | Uses system SDK modules only, with a conditional FoundationNetworking import. No SDK files or third-party packages are bundled. |
| 系统命令 | 生产代码调用系统 diskutil。没有附带工具二进制。QA 编译排除读盘与执行命令的实现。 | The production code calls system diskutil. No tool binary is shipped. QA excludes both device query and command execution paths. |
| 媒体 | OrdinaryAudio 与 OrdinaryInspection 仅为审查用接口名。未提供可执行文件。接入前须独立核实普通音频范围、内容校验、来源、签名和分发权。扩展名只用于筛选。 | OrdinaryAudio and OrdinaryInspection are review interface names. Executables are absent. Verify content validation, ordinary audio scope, provenance, signatures and redistribution rights before integration. Extensions are only a filter. |
| 设备资料 | devices.json 与 USBPolicy.js 均未随附。缺少它们时无法完成设备匹配与机型兼容性验收。 | Neither devices.json nor USBPolicy.js is included. Player planning and model-specific compatibility remain unverified. |
| 版本检查 | 个人站版本页与 GitHub Releases 元数据分开。没有签名清单验证或自动安装能力。 | Human release notes and GitHub release metadata are separate. This host does not verify a signed update manifest or install updates. |
| 许可 / License | 保留原版权标注。见本仓库的 [GPL v3](../../LICENSE) 和 [第三方声明](../../macOS/NOTICES.md)。未附带外部组件，分发前须另核其许可。 | Existing copyright notices are retained. See the repository [GPL v3 license](../../LICENSE) and [notices](../../macOS/NOTICES.md). External components are absent and require a separate license review before distribution. |

三组测试分别是成品送检与留存、版本页路由和单卷安全策略。它们不提供额外运行时依赖。

The three tests cover export receipts and persistence, release-note routing and single-volume safeguards. They supply no runtime dependencies.
