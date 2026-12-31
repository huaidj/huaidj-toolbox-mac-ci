# HuaiDJ Toolbox for macOS 2.31.1（build 23101.8）版本更新说明（集成草稿）

> **状态：未发布 / 集成草稿。** 本文说明 P01 集成分支准备交付的内容，不是正式 Release 公告，也不表示已经完成生产签名、公证或真机升级验收。最终是否合并、发布及发布时间由项目维护者决定。

## 用户可见的更新门禁行为

- **显式手动流程**：更新菜单保留手动检查，只查看版本信息与说明，不自动下载、不自动安装；新增的独立安全门禁入口需要用户逐次操作与独立确认。安装、重试安装、回滚在缺少用户明确确认（`userConfirmed`）时一律拒绝，自动应用常量硬禁用。
- **先验签、再隔离暂存**：配置了可信通道后，候选更新必须通过固定 Ed25519 公钥与精确原始字节签名、信封严格字段、渠道/架构/系统/bundle 身份、版本与序列号防回放、包长度与 SHA-256 校验；更新包只写入隔离暂存区，不会在下载或“暂存完成”时自动应用。
- **提交点清晰**：提交点前可以取消，取消后清理暂存且重启也不应用；越过提交点（进入安装事务）后不可撤销，门禁会继续完成安装、健康确认或必要的回滚，不留下半应用状态。取消 epoch 会持久化，后台恢复同样遵守。
- **安装后真实探活**：新实例以 `--update-health-probe` 无界面启动，校验自身 bundle 身份、版本、build 与数据 schema；不加载旧用户状态、不开窗、不联网、不读写用户数据。超时、崩溃、标记缺失/不符，或旧版本根本不支持探针，均判为不健康，进入 `rollbackPending` **等待用户显式确认回滚**，不会假定健康，也不会自动回滚或盲目重试。
- **恢复与回滚**：回滚只恢复经过重新验签的 known-good bundle，并保留备份与持久化 journal，使用同卷原子替换；数据迁移不兼容时阻断自动回滚并保留现场。已封印的坏包摘要会被拉黑，不能靠重试再次应用。
- **前向修复**：在需要从失败/回滚待决状态恢复时，门禁只接受**更高 sequence 且更高 version、摘要不同、重新通过完整签名与策略校验**的新包；旧坏包仍被拒绝。该路径是受约束的状态机恢复能力，不代表本版本提供无人工介入的自动修复或后台轮询。
- **启动不自动应用**：启动只做 `prepareOnLaunch` 与恢复处理；遇到待回滚或待前向修复决定时停在明确状态，不自动安装、自动回滚或自动修复。

## 忙态保护与应用安全

- 转换、质检、预览/读取、磁盘格式化与弹出等业务通过**跨进程文件锁租约**与安装/回滚 overlay 互斥：业务进行中更新/回滚被拒绝，更新或回滚进行中新业务被拒绝，并在界面给出“后台更新或回滚正在进行，请稍后再试”一类的明确提示。
- 取消或清理流程会先等待 worker 退出并清理完成，再释放 in-flight 忙态与业务租约，避免旧工作仍在写盘时放开更新；租约持有者进程退出后由内核释放，陈旧元数据会清理。
- 更新安装/回滚只在显式配置的安装根内工作：根必须为已存在的绝对路径且不是符号链接，应用必须位于根内；默认拒绝触碰 `/Applications`。包必须是已签名 `.zip` 解出的唯一 `.app`，并要求系统 `codesign --verify --deep --strict` 通过；可进一步固定 Team Identifier。
- 保留并叠加了并行修复：严格祖先路径校验、Finder/文件身份固定、输入输出与候选/今日下载的安全边界、异步下载 drop 预筛选、更新/回滚身份绑定等既有保护。

## 当前限制与升级注意

- **默认未配置即可用更新关闭（fail-closed）**：当前 `source/macOS/Info.plist` 故意不包含 `SUFeedURL`、`SUPublicEDKey`、`HuaiDJUpdateInstallRoot`、`HuaiDJUpdateInstalledAppPath`，不内置假生产公钥。Sparkle 自动检查、自动下载、自动安装全部关闭，强制签名 feed、提取前校验、禁用不安全更新；缺少可信配置时 `ManualUpdateSecurityGate.live()` 拒绝授权，安装/回滚入口不可用。
- **正式发布前必须由发布流程注入受信配置**：真实生产 Ed25519 公钥、签名 appcast/feed URL、渠道、key id 与吊销策略，以及显式安装根、已安装 app 路径、`HuaiDJUpdateRequireCodeSignature=true`、生产 `HuaiDJUpdateRequiredTeamIdentifier`。不得把临时测试密钥或假公钥提交到仓库或发行包。
- **签名/公证边界**：本分支本地构建仅使用 ad-hoc 测试签名。正式发布仍需 Developer ID Application 签名、hardened runtime、notary 公证、staple、Gatekeeper 实机校验与发布流程审批；当前不具备可公开下载的生产发行物。
- **Sparkle 依赖**：测试使用官方 Sparkle 2.11.2 归档（SHA-256 固定校验），未把 `vendor/sparkle/`（约 107 MB）或 `test-results/` 提交进仓库；CI 在 runner 内临时下载并只上传测试日志。正式分发前须确认框架分发许可与第三方声明。
- 本版本仍是 **2.31.1（build 23101.8）** 的集成分支草稿，未创建或发布正式 Release，不改变既有版本号策略；升级前请保留现有数据备份，真机回滚与迁移验证尚待发布前完成。

## 验证记录与可复现命令

以下为冻结实现在本机（macOS 27.4 arm64、Swift 5 语言模式、隔离 `/private/tmp`/临时安装根）的真实结果，集成分支保留相同源码并额外经过合并后无 Sparkle 头文件 typecheck；这不是生产签名或真机验收。

```bash
cd review/mac-23101.8

# 无/有 Sparkle 2.11.2 头文件的宿主 typecheck
swiftc -typecheck -swift-version 5 source/macOS/*.swift
swiftc -typecheck -swift-version 5 -F vendor/sparkle/2.11.2 source/macOS/*.swift

# 真实 host app（ad-hoc、链接/嵌入官方 Sparkle 2.11.2）及集成 QA 构建
tests/build_host_app.sh
tests/build_update_bundle_integration_qa.sh

# 官方归档 SHA-256 + 真实 Sparkle 2.11.2 签名/双层 EdDSA 离线 QA（临时 seed 退出即删）
tests/run_sparkle_eddsa_offline.sh

# 真实 bundle 安装/重启不自动应用/取消/健康失败/显式回滚/Sparkle fixture QA
test-results/UpdateBundleIntegrationQA.app/Contents/MacOS/UpdateBundleIntegrationQA

# 安全核心：签名、严格解析、反回放、暂存、跨进程 lease、事务恢复、前向修复
swiftc -O -swift-version 5 -o test-results/UpdateSecurityQA.app/Contents/MacOS/UpdateSecurityQA \
  source/macOS/UpdateSecurity.swift source/macOS/UpdateLease.swift source/macOS/UpdateTransaction.swift \
  source/macOS/UpdateBundleAdapter.swift source/macOS/UpdateHealthProbe.swift \
  source/macOS/UpdateSecurityBridge.swift source/macOS/SparkleIntegration.swift \
  tests/UpdateSecurityQA.swift tests/UpdateSecurityQASupport.swift tests/UpdateSecurityQATestsCore.swift
test-results/UpdateSecurityQA.app/Contents/MacOS/UpdateSecurityQA
```

| 检查 | 结果 |
|---|---|
| 无 Sparkle / 带 Sparkle 头文件 typecheck | 均 exit 0 |
| 真实 host app 构建、链接并嵌入 Sparkle 2.11.2、ad-hoc `codesign --verify --deep --strict` | exit 0（仅 ad-hoc 测试签名） |
| `UpdateSecurityQA` | 21/21 tests，476/476 checks，`UPDATE_SECURITY_QA_PASS` |
| `UpdateBundleIntegrationQA` | 119/119 checks（含真实 bundle stage/install/rollback/健康失败变体、真实 `SPUUpdater` 手动信息检查） |
| Sparkle 离线 EdDSA QA | 15 项 PASS，`SPARKLE_EDDSA_LAYER_QA_PASS` / `SPARKLE_OFFLINE_QA_PASS`，临时 seed 删除 |
| 既有回归 `UpdateNotesQA`、`QCRegression`、`USB18` | 通过（USB18 为 81 项 PASS） |

云端只读验证由仓库根 `.github/workflows/mac-update-bundle-qa.yml` 执行：在 `macos-15` 下载并校验官方 Sparkle 2.11.2，真实构建 host app，运行真实 bundle 集成 QA、安全核心 QA 与离线 EdDSA QA，并上传日志（不签名生产包、不公证、不发布、不安装到 `/Applications`）。**CI 实际运行结果以本集成分支对应的 GitHub Actions run 与 PR 描述为准，不写在本文件里冒充实测结论。**

## NOT_RUN（明确未验证 / 未执行）

- **NOT_RUN**：生产 Developer ID 签名、硬化的生产 Team ID、notary 公证、staple、Gatekeeper 实机校验；本轮只有 ad-hoc 测试签名。
- **NOT_RUN**：真实生产安装、真实 `/Applications` 替换、真实用户数据迁移、真机升级/回滚/重启验收；只验证了临时安装根与 ad-hoc 测试 app（包括故意构造的健康失败与回滚）。
- **NOT_RUN**：真实生产 feed 网络访问、真实生产下载/安装/`installUpdate`、自动更新或后台自动检查、生产密钥签名 appcast；临时测试信任已在测试结束删除，不代表生产信任。
- **NOT_RUN**：Sparkle 正式分发打包与第三方许可审批；legacy macOS 打包脚本未改动，未由 legacy 脚本构建。

## 待用户完成的发布门禁

1. 提供并批准生产 Ed25519 公钥、签名 feed URL、更新渠道及签名/吊销/key id 流程，并配置可信 appcast 服务端；真实密钥不得写入本公开仓库。
2. 配置正式安装根、已安装 app 路径与 Team Identifier，完成 Developer ID 签名、hardened runtime、公证、staple、Gatekeeper 与正式分发依赖/许可确认。
3. 在受支持的真机（含真实用户数据备份、重启、断网/超时/磁盘异常、坏版撤回与前向修复场景）验收安装、恢复和回滚，留存原始日志后再由维护者决定合并与发布。

跨平台对应草稿说明：[Windows 23101.8.6 版本更新说明](https://github.com/huaidj/huaidj-toolbox-windows/blob/integration/p01-update-gate-windows/eng/WindowsPort/RELEASE-NOTES-23101.8.6.md)（位于独立 Windows 仓库，随其集成分支提交）。
