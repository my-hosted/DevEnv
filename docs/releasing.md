# DevEnv 发版流程

状态：发版自动化已实现；最新已发布版本为 `v0.8.1` Private Preview（Build `24`），2026-12-30。

## 本地发布通道（自 v0.1.1 起）

经仓库所有者明确授权，可使用本地 Apple Silicon Mac 完成发布。此通道优先于下文要求专用 Runner、PR Hosted CI 全绿及 Actions Dry Run 的条款；其他版本、分支、签名、产物和不可移动 Tag 约束不变。GitHub Actions 通道仍可选用，不能把未执行的 CI 记为通过。

本地通道允许使用所有者批准的当前用户，不需要注册 Runner。必须满足 Xcode `26.6 (17F113)`、`arm64`、至少 50 GiB 可用空间和无本次发布残留挂载。不得使用现成 Debug App 或未经验证的旧产物。

### v0.2.2（Build 8）本地构建与发布例外

2026-10-06，仓库所有者明确选择本机 Xcode `27.0 (27A266a)`，授权本地完整验证替代 Hosted CI 后合并 `develop → master`。此工具链例外仅适用于本次本地构建与发布；GitHub Actions 与专用 Runner 的 Xcode `26.6 (17F113)` 锁定值保持不变，不将失败或未运行的 CI 视为通过。

本次先按所有者要求完成本地安装包交付，随后同日由所有者追加要求发布到 GitHub Releases。安装包来源为已通过四组发布契约测试、284 项 XCTest、Release 构建及 DMG 校验的 `master` 合并提交 `a745242cfe48131603ab7c0f4681aba80cc287b0`，依赖锁文件未改变。发布复用该安装包，不重新构建；annotated Tag `v0.2.2` 指向上述提交且不可移动。上传到 Draft Prerelease 后下载附件并重新验证内容和 SHA-256，通过后按所有者授权发布为 Prerelease。产物、dSYM、日志、工具链与源码 SHA 证据保存在本地下载目录至少 90 天，完成后恢复 `develop`。

### v0.2.3（Build 9）本地构建与发布例外

2026-10-06，仓库所有者在使用本机 Xcode `27.0 (27A266a)` 完成菜单栏修复预览后，授权提交、推送并发布新版。沿用本轮已批准的本地完整验证替代 Hosted CI 方式，合并 `develop → master` 后从精确合并 SHA 重新执行四组发布契约、完整 XCTest 和 Release 打包验收。例外仅适用于本次本地构建，GitHub Actions 固定工具链保持 Xcode `26.6 (17F113)`，未执行或失败的 CI 不记为通过。

macOS 27 新增的菜单图标显示属性通过运行时访问，使旧 SDK 可以继续编译；正式产物在 macOS 27 本机验证该属性及运行状态。依赖锁与 schema 8 不变。安装包、校验文件、dSYM、源码 SHA 及日志保存至少 90 天。发布采用不可移动 annotated Tag、Draft Prerelease 附件下载复验、随后发布的流程。

v0.2.3 已于 2026-10-06 发布为 Prerelease。annotated Tag 指向 master 合并提交 `f60419669599dd26369511cc1270b13592ec2212`（[PR #103](https://github.com/my-hosted/DevEnv/pull/103)），候选和合并提交分别通过四组发布契约、285 项 XCTest 和 Release 构建；正式 DMG 与 Draft 附件回下载复验全部通过。DMG SHA-256 为 `36b6bd9bdd93bfe7329dadbbd210bfd8deda96ce1ed0c6ca35aa60b45a6df001`。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.2.3) 提供安装包及校验文件；本地证据保留至少 90 天，已恢复 develop 与原有未跟踪文件。

### v0.2.4（Build 10）本地构建与发布例外

2026-10-19，仓库所有者明确要求提交主窗口修复、推送、创建并合并 PR，再使用本地构建流程发版。本次使用当前本机 Xcode `27.1 (27A9275)`，以四组发布契约、完整 XCTest、arm64 Release 构建与最终 DMG 验收替代 Hosted CI；该工具链例外仅适用于本次本地发布。GitHub Actions 与专用 Runner 的 Xcode `26.6 (17F113)` 锁定值保持不变，未执行或失败的 CI 不记为通过。

正式产物必须从 `develop → master` 的精确合并提交重新验证和构建。依赖锁与 schema 8 不变，保留源码 SHA、工具链、日志、dSYM、安装包与校验文件至少 90 天。验证后创建不可移动 annotated Tag，上传 Draft Prerelease，下载附件复验后按本次发版授权发布。

v0.2.4 已于 2026-10-19 发布为 Prerelease。annotated Tag 指向 master 合并提交 `84320283942a922f84507c314dd916137820d638`（[PR #106](https://github.com/my-hosted/DevEnv/pull/106)）；候选和精确合并提交分别通过四组发布契约、287 项 XCTest 与 arm64 Release 构建。正式 DMG 与 Draft 附件回下载复验全部通过。DMG SHA-256 为 `599c2456aad9a60ec3997a80eb64a05b9e85fc44916ec780b81432d8c408e8dd`。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.2.4) 提供安装包及校验文件；本地保留产物、dSYM 与完整验收证据至少 90 天。

### v0.2.5（Build 11）本地构建与发布记录

2026-11-10，仓库所有者授权在本机（Xcode `27.1`、arm64）完成 `v0.2.5` 的本地验证并发布，以本地完整验证替代 Hosted CI。本版本累计 `v0.2.4` 以来的变更：应用内检查更新与下载并限制检查频率（#114）、项目级环境变量注入（#113）、运行配置平铺视图与拖拽排序（#111）、工作区运行配置拖拽分栏（#110）等。

源码为 `master` 合并提交 `3385db4`，annotated Tag `v0.2.5` 指向该提交。四组发布契约测试通过；`UpdateCheckerTests`（15 项）、`ProjectRunSessionsTests`（93 项）等通过。已知环境问题：`EnvironmentScannerTests.testMachineToolSearchPathSupportsRealCshLoginInitialization` 在本机 `/bin/csh`(tcsh) 下因 `setenv: Too many arguments` 失败；该测试自 `v0.2.4` 起未改动，属本机 tcsh 行为差异，与本次变更无关，未记作已通过。Release 构建、ad-hoc 严格签名、arm64 架构、dSYM UUID（`9E143D9A-6515-38EA-BC9A-19281A859050`）与 DMG 挂载/内容校验通过；DMG SHA-256 为 `c28afc606d059f48858c462e6f2cdb61c7eff5061e7172c20eef8e414bd4ac6d`。上传 Draft Prerelease 后回下载复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.2.5)。

### v0.2.6（Build 12）本地构建与发布记录

2026-11-11，仓库所有者确认功能后授权在本机（Xcode `27.1`、arm64）完成 `v0.2.6` 的本地验证并发布，以本地完整验证替代 Hosted CI。本版本累计 `v0.2.5` 以来的变更：运行配置平铺视图交互优化（#115）——卡片顶部启动/停止/重启与名称同排、宽度不足时 hover 显示，平铺入口上移到顶部工具栏并显示每行数量。

源码为 `master` 合并提交 `efd04e0f6ba98a088adba6bab3712f78c715e876`（[PR #116](https://github.com/my-hosted/DevEnv/pull/116)），annotated Tag `v0.2.6` 指向该提交。四组发布契约测试通过；XCTest 共 310 项：`EnvironmentScannerTests`（107 项，1 项已知本机 csh 失败，与 `v0.2.4` 起一致）、`ProjectRunSessionsTests`（93 项，其中真实并发终端测试在负载下波动一次、单独重跑通过）、`ProjectRecordsTests`（51 项）、`ProjectRequirementsTests`（20 项）、`UpdateCheckerTests`（15 项）、`OverviewAttentionTests`（13 项）、`HomebrewServiceManagerTests`（11 项）。Release 构建、ad-hoc 严格签名、arm64 架构、dSYM UUID（`07C37A08-3204-38E0-A66A-0DC145D132E2`）与 DMG 挂载/内容校验通过；DMG SHA-256 为 `e3305b33f70d2899df43ddb7920eb7e98e6b88f6981652af3d000b02ad0ff243`。上传 Draft Prerelease 后回下载复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.2.6)。

### v0.2.7（Build 13）本地构建与发布记录

2026-11-12，仓库所有者要求提交平铺全屏空白修复、合并主分支并发布新版，授权在本机（Xcode `27.1`、arm64）完成 `v0.2.7` 的本地验证并发布，以本地完整验证替代 Hosted CI。本版本累计 `v0.2.6` 以来的变更：修复平铺模式下运行配置卡片全屏后终端空白（#117，issue #117）——`updateNSView` 不再跨容器抢占共享终端，避免僵尸更新把终端挂到即将销毁的卡片上。

源码为 `master` 合并提交 `fe37cdcb3b9ccf9a347f19df8bcf18d4e8ea588e`，annotated Tag `v0.2.7` 指向该提交。四组发布契约测试通过；本机可运行的 XCTest 类共 204 项通过：`ProjectRunSessionsTests`（94 项，含新增全屏回归测试）、`ProjectRecordsTests`（51 项）、`ProjectRequirementsTests`（20 项）、`UpdateCheckerTests`（15 项）、`OverviewAttentionTests`（13 项）、`HomebrewServiceManagerTests`（11 项）；`EnvironmentScannerTests` 属整机扫描、本轮未改动，未计入本地通过项。Release 构建、ad-hoc 严格签名、arm64 架构、dSYM UUID（`78333F81-C274-3B7A-9AA6-C8916D18E459`）与 DMG 挂载/内容校验通过；DMG SHA-256 为 `126fa6508deaa3c43f836c2d7f4379a0be3e5462b5ed5490438911c5a003b7fa`。上传 Draft Prerelease 后回下载复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.2.7)。

### v0.2.8（Build 14）本地构建与发布记录

2026-11-12，仓库所有者要求提交更新检查与运行终端修复、在 `dev` 分支提交并合并主分支后发布新版；授权在本机（Xcode `27.1`、arm64）完成 `v0.2.8` 的本地验证并发布，以本地完整验证替代 Hosted CI。本版本累计 `v0.2.7` 以来的变更：更新日志区域高度（#118）、非限流 403 误报（#119）、平铺终端右键配置菜单（#120）、列表切换平铺后终端白屏（#121）。

源码为 `master` 合并提交 `1834dd3ea9fb40a65ce2c51076737182dce8c6b9`（[PR #122](https://github.com/my-hosted/DevEnv/pull/122)），annotated Tag `v0.2.8` 指向该提交。四组发布契约测试通过；XCTest 共 319 项：`EnvironmentScannerTests`（107 项，1 项已知本机 csh 失败，与 `v0.2.4` 起一致）、`ProjectRunSessionsTests`（95 项）、`ProjectRecordsTests`（51 项）、`ProjectRequirementsTests`（20 项）、`UpdateCheckerTests`（22 项）、`OverviewAttentionTests`（13 项）、`HomebrewServiceManagerTests`（11 项）。Release 构建、ad-hoc 严格签名、arm64 架构、dSYM UUID（`C0ADC811-6BB2-3D55-8010-F61311B83523`）与 DMG 挂载/内容校验通过；DMG SHA-256 为 `7573ec737297612f1548d0f8024ecaf9bc54553d8cddb83b4ef339718f0c507d`。上传 Draft Prerelease 后回下载复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.2.8)。按所有者要求，本机继续保留已安装的 `v0.2.7`，不安装新版本，用于验证应用内更新。

### v0.2.9（Build 15）本地构建与发布记录

2026-11-12，仓库所有者在测试终端工具栏时发现按钮失效与复制内容异常，要求创建 issue、提交 `dev`、合并主分支并发布新版，同时明确不要更新本机已安装版本，保留用于手动测试应用内更新。授权在本机（Xcode `27.1`、arm64）完成 `v0.2.9` 的本地验证并发布，以本地完整验证替代 Hosted CI。本版本累计 `v0.2.8` 以来的变更：修复列表态终端工具栏按钮被容器透明区域吞掉点击，以及「复制」内容包含不可见 NUL/首尾空行且忽略选区的问题（#123）。

源码为 `master` 合并提交 `3215dc7f95f15803fc535661a9a2f9ea067147ff`（[PR #124](https://github.com/my-hosted/DevEnv/pull/124)），annotated Tag `v0.2.9` 指向该提交。四组发布契约测试通过；`ProjectRunSessionsTests` 97 项通过（含新增容器命中测试与复制文本测试），其余测试类本轮未改动，沿用 `v0.2.8` 的验证结果。Release 构建、ad-hoc 严格签名、arm64 架构、dSYM UUID（`F65E01E1-773D-387C-B103-7F5880E201A5`）与 DMG 挂载/内容校验通过；DMG SHA-256 为 `cbf14728618774503a17c93f8c1f25fb9463e86049d8702ba05e531d72bb3c18`。上传 Draft Prerelease 后回下载复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.2.9)。按所有者要求，本机继续保留已安装的 `v0.2.7`，不安装新版本，用于手动验证应用内更新。

### v0.2.10（Build 16）本地构建与发布记录

2026-11-17，仓库所有者报告重启 Mac 勾选「重新打开窗口」后，菜单栏有 DevEnv 图标但无主窗口，点「打开 DevEnv」无效，要求创建 issue、在 `dev` 修复、合并主分支并发布。授权在本机（Xcode `27.1`、arm64）完成 `v0.2.10` 的本地验证并发布，以本地完整验证替代 Hosted CI。本次修复：主窗口唤起唯一依赖 SwiftUI 单例 `Window` 场景在 `onAppear` 注册的回调，登录恢复/后台启动路径下 SwiftUI 不自动建窗导致回调缺失、菜单栏与 Dock 唤起静默失败；现改为 opener 缺失时由 AppKit 兜底建窗（SwiftUI 场景窗口出现后自动关闭兜底窗口），并在窗口落到所有屏幕之外时校正回主屏（#125）。

源码为 `master` 合并提交 `7c804afd23d5dc82fe39f3d70fe2b283cd940333`（[PR #126](https://github.com/my-hosted/DevEnv/pull/126)），annotated Tag `v0.2.10` 指向该提交。四组发布契约测试通过；完整 XCTest 通过，排除两项与本次改动无关的本机既有环境失败（`testRealConcurrentSessionsRetainLongOutputAcrossWindowRecreationAndExitCleanly` 真实 shell/PTY 集成测试，基线同样失败；`testMachineToolSearchPathSupportsRealCshLoginInitialization` 本机 tcsh 行为差异，自 `v0.2.4` 起既有），并含新增兜底建窗回归测试 `testOpenMainWindowFallsBackToAppKitWindowWhenSwiftUIOpenerIsMissing`。Release 构建、ad-hoc 严格签名、arm64 架构、dSYM UUID（`3648997F-BB17-3776-AF1B-E944468338C6`）与 DMG 挂载/内容校验通过；DMG SHA-256 为 `9ac7865e8cb8ecc7a99049b36f3ee049df7a337489e178b85ad197e869c60852`。上传 Draft Prerelease 后回下载复验摘要与 DMG 内容一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.2.10)。

### v0.3.0（Build 17）本地构建与发布记录

2026-12-07，仓库所有者授权在本机（`Xcode 27.2 (27B52)`、arm64）采用本地发布通道完成 `v0.3.0`（Build `17`）的完整验证与发布，以本地完整验证替代 Hosted CI（GitHub Actions 与专用 Runner 锁定值 `Xcode 26.6 (17F113)` 保持不变，未执行的 CI 不记为通过）。本版本累计 `v0.2.10` 以来的变更：新增本地受限 Unix Domain Socket 控制服务（目录 `0700`、Socket `0600`、`getpeereid` 同用户核验，不开放破坏性删除接口、不强杀外部进程）、内置原生 `arm64` `devenv` CLI（`Contents/Helpers/devenv`，支持后台静默拉起 `--background` 且不抢焦点）及 AI SKILL 自动同步与冲突保护管理（[ADR-0018](adr/0018-expose-local-control-api-and-sync-agent-skill.md)）；`project-records.json` schema 保持 v9 与 `Package.resolved` 不变。

源码为 `master` 合并提交 `eb3bc22012296db057572d2483895217b57fd61b`（[PR #127](https://github.com/my-hosted/DevEnv/pull/127)），不可移动 annotated Tag `v0.3.0`（对象 SHA `2b3b714254a3706113f051e438359931d4b4c06e`）指向该提交。候选提交（`58a7ddf6fe987e5a159f28b4c1b579529d7d8bf0`）与精确合并提交均通过四组发布契约测试与完整 XCTest 套件（9 个测试类共 `347` 项测试，`0` 失败，含新增 `LocalControlServerTests` 14 项与 `SkillInstallerTests` 11 项）。Release 构建、ad-hoc 严格签名（含内置 `Contents/Helpers/devenv`：`arm64`、`devenv 0.3.0 (Build 17)`、`codesign --verify --strict` 通过）、仅 `arm64` 架构、dSYM UUID（`A71100E1-E687-31DE-BC8B-EB6FBA802A00`）与 DMG 挂载/内容校验全部通过；DMG SHA-256 为 `792678630be39d8db733eb5f9c6f4c1bc6651c5d176781c71c6e635a99ef5a90`。上传 Draft Prerelease 后回下载附件完成字节比对与 `verify-release-artifacts.sh` 复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.3.0)。本地产物、dSYM 与完整日志证据保存在 `/Users/zhonghao/Downloads/DevEnv-v0.3.0-release-evidence`（保留至少 90 天）。按所有者要求，本机继续保留运行中的 `/Applications/DevEnv.app`（`v0.2.10`），未退出或覆盖安装。

### v0.4.0（Build 18）本地构建与发布记录

2026-12-09，仓库所有者授权在本机（`Xcode 27.2 (27B52)`、arm64）采用本地发布通道完成 `v0.4.0`（Build `18`）的完整验证与发布，以本地完整验证替代 Hosted CI（GitHub Actions 与专用 Runner 锁定值 `Xcode 26.6 (17F113)` 与 `Package.resolved` 保持不变，未执行的 CI 不记为通过）。本版本累计 `v0.3.0` 以来的变更：将多关联账号统一上移至工作区维度管理（工作区顶部新增「关联账号 (K)」Tab、掩码/显隐/复制、删除工作区账号计数与并发校验）、本地控制面 `workspace.accounts` 与 CLI `devenv accounts`（强制显式定位与 fail-closed 护栏、`--reveal` 受设置页开关控制）、`project-records.json` schema 单向升级至 v10（兼容 v1~v9 与早期 v10 草稿账号提升去重，数据目录 `0700`、数据与备份文件 `0600` + `O_CLOEXEC`，见 [ADR-0019](adr/0019-associate-accounts-with-workspaces.md)）、CLI 纯文本展示关联网页 `webURL`、内置 `devenv` SKILL 同步升级、`README.md` 重构，以及在 Release 构建显式关闭覆盖率插桩（`CLANG_COVERAGE_MAPPING=NO`、`ENABLE_CODE_COVERAGE=NO`）彻底消除正式版 `devenv` CLI 调用后遗留 `default.profraw` 的问题。

源码为 `master` 精确合并提交 `34248a7876c19980ec421da0ae26357c7b847529`（[PR #129](https://github.com/my-hosted/DevEnv/pull/129) 与 [PR #130](https://github.com/my-hosted/DevEnv/pull/130)），不可移动 annotated Tag `v0.4.0`（对象 SHA `027b5db7c511c9f9174a0e21b4dd037b141fcc55`）指向该提交。候选提交（`402f1a0a6716fc1df48c6f986e8d71ac19bf4d5b` / `d6f8e766e98fd20b121d1ac3197de4eac14ebe0d`）与精确合并提交均通过四组发布契约测试与完整 XCTest 套件（9 个测试类共 `357` 项测试，`0` 失败，含 `LocalControlServerTests` 18 项、`ProjectRecordsTests` 56 项、`ProjectRunSessionsTests` 99 项）。Release 构建、零覆盖率插桩与零 `default.profraw` 校验、ad-hoc 严格签名（含内置 `Contents/Helpers/devenv`：`arm64`、`devenv 0.4.0 (Build 18)`、`codesign --verify --strict` 通过）、仅 `arm64` 架构、dSYM UUID（`9C1EC0D8-3E78-37F7-BD14-20EA05D89E53`）与 DMG 挂载/内容校验全部通过；DMG SHA-256 为 `9ef59d1224bade1c0ef050146e25dd23d354b7b44c52d4f20d2d9cd6a764dce7`。上传 Draft Prerelease 后回下载附件完成字节比对与 `verify-release-artifacts.sh` 复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.4.0)。本地产物、dSYM 与完整日志证据保存在 `/Users/zhonghao/Downloads/DevEnv-v0.4.0-release-evidence`（保留至少 90 天）。按所有者要求，已使用该正式 DMG 替换安装本机 `/Applications/DevEnv.app`（`0.4.0` Build `18`）并启动验证通过（`devenv ping` 返回 `schemaVersion: 10`，工作区账号脱敏查询、`~/.local/bin/devenv` 软链与 `SKILL.md` 自动同步均正常，无 `default.profraw` 残留）。

### v0.4.1（Build 19）本地构建与发布记录

2026-12-09，仓库所有者授权沿用本地发布通道在本机（`Xcode 27.2 (27B52)`、arm64）完成 `v0.4.1`（Build `19`）的完整验证与发布，以本地完整验证替代 Hosted CI（GitHub Actions 与专用 Runner 锁定值 `Xcode 26.6 (17F113)`、`.github/workflows/release.yml` 锁定值及 `Package.resolved` 保持不变，未执行的 CI 不记为通过）。本版本累计 `v0.4.0` 以来的变更：根治多会话批量停止/删除无限转圈卡死（共享单定时器进程快照与 `pollGeneration` 防过期投递、过滤 `SZOMB` 并主动 `reapChild`、交互 Shell 优先 `SIGHUP`、顶部 `X/N` 停止进度、6 秒超时及 `.stopFailed` 逃生口与显式资源释放）；明确 DevEnv 仅托管长期常驻开发服务的定位边界并在本地控制面 `config.create` 新增防滥建护栏（硬拒绝明显随机后缀名称、单工作区 CLI 上限 30 个、疑似一次性命令非阻断提醒，维持 ADR-0018 禁删护栏）；新增一键启动 >5 二次确认与分批异步拉起及运行配置页多选批量清理/启禁用；修复工作区运行配置搜索终端抢焦（保护活跃输入框与中文 IME 组词）、新增 `RunSearchMatcher` 7 字段多词 AND 匹配与隐藏列命中提示、运行建议同步过滤、平铺筛选条与原生 `Cmd+F` 聚焦；`project-records.json` schema 保持 `v10` 不升级。

源码为 `master` 精确合并提交 `0dd4ace1128056a4fde301b1f0533b1cef7eb6a6`（[PR #132](https://github.com/my-hosted/DevEnv/pull/132)），不可移动 annotated Tag `v0.4.1`（对象 SHA `387c2100440d43c99f8d90b482f98864ac860f07`）指向该提交。候选提交（`4daada95ba19cddcdcc83947deac122eef88cfe3`）与精确合并提交均通过四组发布契约测试与完整 XCTest 套件（9 个测试类共 `373` 项测试，`0` 失败，含 `LocalControlServerTests` 22 项、`ProjectRecordsTests` 56 项、`ProjectRunSessionsTests` 111 项）。Release 构建、零覆盖率插桩（`CLANG_COVERAGE_MAPPING=NO`、`ENABLE_CODE_COVERAGE=NO`，`__llvm_prf` 节均不存在且执行内置 CLI 无 `default.profraw` 残留）、ad-hoc 严格签名（含内置 `Contents/Helpers/devenv`：`arm64`、`devenv 0.4.1 (Build 19)`、`codesign --verify --strict` 通过）、仅 `arm64` 架构、dSYM UUID（`AA016AF8-DE5A-37A6-995D-8F42563266A3`）与 DMG 挂载/内容校验全部通过；DMG SHA-256 为 `93ddf66a8d427b4c2e750d4bc530027614634a212fb0fb81d6150d550748266d`。上传 Draft Prerelease 后回下载附件完成逐字节比对与 `verify-release-artifacts.sh` 复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.4.1)。本地产物、dSYM 与完整日志证据保存在 `/Users/zhonghao/Downloads/DevEnv-v0.4.1-release-evidence`（保留至少 90 天）。按所有者安全约束，本机运行中的 `/Applications/DevEnv.app`（托管运行中服务）本次暂未退出或覆盖替换。

### v0.5.0（Build 20）本地构建与发布记录

2026-12-12，仓库所有者授权沿用本地发布通道在本机（`Xcode 27.2 (27B52)`、macOS `27.2.1 (26B131)`、arm64）完成 `v0.5.0`（Build `20`）的完整验证与发布，以本地完整验证替代 Hosted CI（GitHub Actions 与专用 Runner 锁定值 `Xcode 26.6 (17F113)`、`.github/workflows/release.yml` 锁定值及 `Package.resolved` 保持不变，未执行的 CI 不记为通过）。本版本累计 `v0.4.1` 以来的变更：围绕长期常驻本地开发服务托管核心定位完成聚焦瘦身重构（#134、#135、#136、#137、#138，见 [ADR-0020](adr/0020-focus-on-local-service-hosting.md)）；抽离独立只读 `PortScanner`（固定 `/usr/sbin/lsof`，大输出防死锁与超时保护），移除冷启动全机环境扫描与启动加载阻塞，收紧 UI 端口轮询为空闲零 `lsof`；精简项目锚点与单页详情、移除 `ProjectRequirements` / 批量目录扫描 / `Ignored Projects` / `Project Notices` / `Project Run Suggestions`，升级 `project-records.json` 至纯净 `schemaVersion = 11`（无损原子迁移 `v1`–`v10` 并留备份、`0700`/`0600` + `O_CLOEXEC` 护栏，拒绝 `v12+`），并改为纯内存启动命令关键词推断品牌 Logo；彻底删除 `EnvironmentScanner`、`HomebrewServiceManager`、`OverviewAttention`、系统信息页、通知铃铛与 11 套闲置图标，将侧边栏收敛为「工作区 / 运行监控（全部运行中、端口占用）/ 设置」，外部端口进程严格只读；同步重写 `CONTEXT.md`、`README.md`、更新历史 ADR 状态并修正内置 `SKILL.md`。

源码为 `master` 精确合并提交 `f84f1d1090c46c65821043e68dd931a02320d5ae`（[PR #139](https://github.com/my-hosted/DevEnv/pull/139)，同步关闭 `#134`–`#138`），不可移动 annotated Tag `v0.5.0`（对象 SHA `acde744b2c66baa916b22b3e077a8d3c8142ffe0`）指向该提交。候选提交（`c54c0e8e5b891612144d14a3fc90eccb8bae181d`）与精确合并提交均通过四组发布契约测试与完整 XCTest 套件（6 个测试类共 `226` 项测试，`0` 失败：`LocalControlServerTests` 22 项、`PortScannerTests` 24 项、`ProjectRecordsTests` 38 项、`ProjectRunSessionsTests` 109 项、`SkillInstallerTests` 11 项、`UpdateCheckerTests` 22 项）。Release 构建、零覆盖率插桩（`CLANG_COVERAGE_MAPPING=NO`、`ENABLE_CODE_COVERAGE=NO`，`__llvm_prf` 节均不存在且在可写与只读目录执行内置 CLI 均无 `default.profraw` 残留）、ad-hoc 严格签名（含内置 `Contents/Helpers/devenv`：`arm64`、`devenv 0.5.0 (Build 20)`、`codesign --verify --strict` 通过）、仅 `arm64` 架构、dSYM UUID（`C8F2B303-D56A-3F0B-B169-AB39841066FA`）与 DMG 挂载/内容校验全部通过；DMG SHA-256 为 `151a35df8047a7ea1a892d72bbd84d5215b816a7e153742cc36d915c78b531f3`。上传 Draft Prerelease 后回下载附件完成逐字节比对与 `verify-release-artifacts.sh` 复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.5.0)。本地产物、dSYM 与完整日志证据保存在 `/Users/zhonghao/Downloads/DevEnv-v0.5.0-release-evidence`（保留至少 90 天）。按所有者要求，已使用该正式 DMG 替换安装本机 `/Applications/DevEnv.app`（`0.5.0` Build `20`）并启动验证通过（`devenv --version` 返回 `devenv 0.5.0 (Build 20)`，`devenv ping` 返回 `schemaVersion: 11`，`~/.local/bin/devenv` 软链与 `SKILL.md` 自动同步均为 `upToDate`，只读目录执行零 `default.profraw` 残留）。

### v0.6.0（Build 21）本地构建与发布记录

2026-12-14，仓库所有者授权沿用本地发布通道在本机（`Xcode 27.2 (27B52)`、macOS `27.2.1 (26B131)`、arm64）完成 `v0.6.0`（Build `21`）的完整验证与发布，以本地完整验证替代 Hosted CI（GitHub Actions 与专用 Runner 锁定值 `Xcode 26.6 (17F113)`、`.github/workflows/release.yml` 锁定值及 `Package.resolved` 保持不变，未执行的 CI 不记为通过）。本版本累计 `v0.5.0` 以来的变更：完成「终端优先」主窗口界面与交互体系全面重构（方案 T1），拆分 `ContentView.swift` 为 `DevEnv/UI/*` 模块；左侧收敛为可 `⌘\` 折叠的工作区服务树与底部 2×2 紧凑管理入口，启用 `.fullSizeContentView` 与 46pt 单行融合顶栏并通过 `WindowTrafficLightsAligner` 保障非全屏与改高/缩放下交通灯居中可见，移除侧栏冗余 AI 徽标；引入四态终端舞台（单屏 / 双屏 / 导播台 / 网格）、终端内日志搜索（`⌘F`）、自动滚动/暂停跟随锁（含满 Scrollback 防漂移与精确触底）、`🔑 账号速查` Popover、`⌘I` Inspector 详情抽屉与两档内容内边距（右侧 0pt 贴紧滚动条）；升级浅/深色双模终端配色（浅色默认柔和浅色画布 + WCAG AA 16 色板、深色矿物炭蓝协调色板）并在设置页新增「终端外观：跟随应用 / 始终深色」热切换；统一 6 个全幅管理页 46pt 顶栏并移除重复分段 Tab（折叠态标题自动升级为分组下拉切换器），下线配置页遗留平铺视图与放大弹窗，统一运行监控计数口径、端口与 PID 去千分位展示并保持空闲零周期重绘；同步将新增 `WorkspaceNavigationTests` 纳入 `scripts/test/run-xctest-suite.sh` 与发布契约测试，更新 `README.md` 图形工作台说明；`project-records.json` 保持 `schemaVersion = 11`，`Package.resolved`、CLI 与内置 `SKILL.md` 均无破坏性变更。

源码为 `master` 精确合并提交 `41f4339f0b3c4d2f47d7bf1ee54e9fa6edc86091`（[PR #141](https://github.com/my-hosted/DevEnv/pull/141)），不可移动 annotated Tag `v0.6.0`（对象 SHA `7a812e12cfd46f25b2bc2680a7b8d3066f7ec7b3`）指向该提交。候选提交（`639d17b6654338dbb6995c447b1f2277b9a9fab2`）与精确合并提交均通过四组发布契约测试与完整 XCTest 套件（7 个测试类共 `255` 项测试，`0` 失败：`LocalControlServerTests` 22 项、`PortScannerTests` 27 项、`ProjectRecordsTests` 38 项、`ProjectRunSessionsTests` 109 项、`SkillInstallerTests` 11 项、`UpdateCheckerTests` 22 项、`WorkspaceNavigationTests` 26 项）。Release 构建、零覆盖率插桩（`CLANG_COVERAGE_MAPPING=NO`、`ENABLE_CODE_COVERAGE=NO`，`__llvm_prf` 节均不存在且在可写与只读目录执行内置 CLI 均无 `default.profraw` 残留）、ad-hoc 严格签名（含内置 `Contents/Helpers/devenv`：`arm64`、`devenv 0.6.0 (Build 21)`、`codesign --verify --strict` 通过）、仅 `arm64` 架构、dSYM UUID（`28B2781B-B1E3-31C5-94AB-CCD60BA446CD`）与 DMG 挂载/内容校验全部通过；DMG SHA-256 为 `9c71ef66609e780d548163c7ed0f5093405a12417709de008b2e6cbaf952e7f5`。上传 Draft Prerelease 后回下载附件完成逐字节比对与 `verify-release-artifacts.sh` 复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.6.0)。本地产物、dSYM 与完整日志证据保存在 `/Users/zhonghao/Downloads/DevEnv-v0.6.0-release-evidence`（保留至少 90 天）。按所有者要求，已使用该正式 DMG 替换安装本机 `/Applications/DevEnv.app`（`0.6.0` Build `21`）并启动验证通过（主窗口正常打开，`devenv --version` 返回 `devenv 0.6.0 (Build 21)`，`devenv ping` 返回 `appVersion: 0.6.0` / `appBuild: 21` / `schemaVersion: 11`，`~/.local/bin/devenv` 软链与 `SKILL.md` 自动同步均为 `upToDate`，只读目录执行零 `default.profraw` 残留）。

### v0.7.0（Build 22）本地构建与发布记录

2026-12-14，仓库所有者授权沿用本地发布通道在本机（`Xcode 27.2 (27B52)`、macOS `27.2.1 (26B131)`、arm64）完成 `v0.7.0`（Build `22`）的完整验证与发布，以本地完整验证替代 Hosted CI（GitHub Actions 与专用 Runner 锁定值 `Xcode 26.6 (17F113)`、`.github/workflows/release.yml` 锁定值及 `Package.resolved` 保持不变，未执行的 CI 不记为通过）。本版本累计 `v0.6.0` 以来的变更：围绕「GUI 聚焦终端查看、Menu Bar 负责一键快捷操作、CLI + Skill 面向 AI Agent 自动化控制」完成三端分工收口；将菜单栏升级为自控 `NSStatusItem` + SwiftUI `NSPopover` 一键操作面板（左键面板 + 右键精简原生菜单、关闭态卸载宿主视图零渲染、跨工作区胶囊筛选与多词搜索、单行一键启停/重启/开网页、确证监听端口直开/复制、`>5` 内联确认批量启动与工作区关联账号速查且收起强制清零明文态）；升级本地控制面、`devenv` CLI 与内置 `SKILL.md`（`managedSkillRevision = 2`），落实 `stop --wait`，新增 `--wait-port` / `--wait-log` 与 `wait` 子命令、`logs --grep` 与 `--since-current-run`（顶部重叠对齐精准切片当次运行输出）、`close [--force]`、`clear`、`focus [--inspector]`、`open`（`http`/`https` 协议白名单）、可逆 `config disable/enable`、`workspace rename`、`project list/rename/move`、`config move`、`config create --start`、`config update` 重绑及工作区批量 `start/stop`（`>5` 须 `--yes`），修复端口归属 `state.isLive` 核验与同名实体 fail-closed 消歧；补齐主窗口终端字号热缩放（`⌘+`/`⌘-`/`⌘0`）、`⌘K` 清屏、`⌘↓` 滚底恢复跟随锁、日志搜索 `⌘G`/`⇧⌘G` + 正则/整词 + 最新反向定位 + 网格全屏 `⌘F`、`⌘P` 侧栏键盘直达、双屏拖拽调宽与导播台副屏换槽，移除运行配置页内嵌终端 Tab 并将侧栏底部收敛为单行紧凑图标栏，为运行配置页与项目页统一接入可拖拽分栏及独立宽度持久化；新增 `StatusBarTests` 纳入隔离测试套件与发布契约测试，更新 `README.md`；`project-records.json` 保持 `schemaVersion = 11`，`Package.resolved` 不变。

源码为 `master` 精确合并提交 `0f7b0e11baef1fd84727299d827bc668e9a92842`（[PR #143](https://github.com/my-hosted/DevEnv/pull/143)），不可移动 annotated Tag `v0.7.0`（对象 SHA `3f8ab3edb4fc48c8331a0a8718dc3b8c1a42662d`）指向该提交。候选提交（`cfc0b989e65fab4f6849a8607d40f29ea8c4b6c7`）与精确合并提交均通过四组发布契约测试与完整 XCTest 套件（8 个测试类共 `293` 项测试，`0` 失败：`LocalControlServerTests` 32 项、`PortScannerTests` 27 项、`ProjectRecordsTests` 38 项、`ProjectRunSessionsTests` 110 项、`SkillInstallerTests` 12 项、`StatusBarTests` 14 项、`UpdateCheckerTests` 22 项、`WorkspaceNavigationTests` 38 项）。Release 构建、零覆盖率插桩（`CLANG_COVERAGE_MAPPING=NO`、`ENABLE_CODE_COVERAGE=NO`，`__llvm_prf` 节均不存在且在可写与只读目录执行内置 CLI 均无 `default.profraw` 残留）、ad-hoc 严格签名（含内置 `Contents/Helpers/devenv`：`arm64`、`devenv 0.7.0 (Build 22)`、`codesign --verify --strict` 通过）、仅 `arm64` 架构、dSYM UUID（`C04B6B12-00A1-3682-A4D3-61C189F07EA9`）与 DMG 挂载/内容校验全部通过；DMG SHA-256 为 `fcd3d2e586fa7c11592f992259c1b0e37b2633909af4c04901d984a6a2e689dd`。上传 Draft Prerelease 后回下载附件完成逐字节比对与 `verify-release-artifacts.sh` 复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.7.0)。本地产物、dSYM 与完整日志证据保存在 `/Users/zhonghao/Downloads/DevEnv-v0.7.0-release-evidence`（保留至少 90 天）。按所有者要求，已优雅退出旧版 Debug 进程并使用该正式 DMG 替换安装本机 `/Applications/DevEnv.app`（`0.7.0` Build `22`，挂载卷干净卸载零残留），前台启动验证通过（运行进程 `/Applications/DevEnv.app/Contents/MacOS/DevEnv`，`devenv --version` 返回 `devenv 0.7.0 (Build 22)`，`devenv ping` 返回 `appVersion: 0.7.0` / `appBuild: 22` / `schemaVersion: 11`，`~/.local/bin/devenv` 软链与 `SKILL.md` v2 自动同步均为 `upToDate`，只读目录执行零 `default.profraw` 残留）。

### v0.8.0（Build 23）本地构建与发布记录

2026-12-15，仓库所有者授权沿用本地发布通道在本机（`Xcode 27.3 (27C47)`、macOS `27.2.1 (26B131)`、arm64）完成 `v0.8.0`（Build `23`）的完整验证与发布，以本地完整验证替代 Hosted CI（GitHub Actions 与专用 Runner 锁定值 `Xcode 26.6 (17F113)`、`.github/workflows/release.yml` 锁定值及 `Package.resolved` 保持不变，未执行的 CI 不记为通过）。本版本累计 `v0.7.0` 以来的变更：新增 5 套浅/深色配套主题配色预设（`AppThemePreset`：默认 `Graphite Studio`、以及 `Connected Depth`、`Warm Paper`、`Emerald Console`、`Nordic Indigo`），在「设置 → 外观」提供可视化预设卡片网格并支持主窗口、菜单栏 Popover 与全部运行中终端零重启热切换；新增零子进程异步项目指纹引擎（`ProjectProfile`，识别主运行时、包管理器、框架、Monorepo / 多目录复合项目），在 `Assets.xcassets` 补齐 `RuntimeFlutterLogo` / `RuntimeSwiftLogo` / `RuntimeDockerLogo` 矢量模板，升级运行配置图标三级兜底（L1 命令解析含 `\\\n` 续行符修复 → L2 项目内相对脚本轻读 → L3 关联项目主运行时），升级项目页 Runtime 图标、技术栈标签与搜索并在新建/编辑运行配置时提供快捷启动命令建议；`project-records.json` 保持 `schemaVersion = 11`，`Package.resolved` 不变。

源码为 `master` 精确合并提交 `8367ff7f6862dbb256bb2446b050934ee8329d70`（[PR #145](https://github.com/my-hosted/DevEnv/pull/145)），不可移动 annotated Tag `v0.8.0`（对象 SHA `1ca2590de0ece8987520615aaca200a8a60d016f`）指向该提交。候选提交（`e993b5dcb8d67baf940482f0f792de83af4fe30f`）与精确合并提交均通过四组发布契约测试与完整 XCTest 套件（8 个测试类共 `296` 项测试，`0` 失败）。Release 构建、零覆盖率插桩（`CLANG_COVERAGE_MAPPING=NO`、`ENABLE_CODE_COVERAGE=NO`）、ad-hoc 严格签名、仅 `arm64` 架构、dSYM UUID（`E5D1E38B-673B-3DAC-88CB-62563CE46D6C`）与 DMG 挂载/内容校验全部通过；DMG SHA-256 为 `6ac5b86d61c1ab547bc6c9da89e0e8e987ba65ea14c91569be295a4ca2e88c95`。上传 Draft Prerelease 后回下载附件完成逐字节比对与 `verify-release-artifacts.sh` 复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.8.0)。本地产物、dSYM 与完整日志证据保存在 `/Users/zhonghao/Downloads/DevEnv-v0.8.0-release-evidence`（保留至少 90 天）。

### v0.8.1（Build 24）本地构建与发布记录

2026-12-30，仓库所有者授权沿用本地发布通道在本机（`Xcode 27.3 (27C47)`、macOS `27.3.1 (26C91)`、arm64）完成 `v0.8.1`（Build `24`）的完整验证与发布，以本地完整验证替代 Hosted CI（GitHub Actions 与专用 Runner 锁定值 `Xcode 26.6 (17F113)`、`.github/workflows/release.yml` 锁定值及 `Package.resolved` 保持不变，未执行的 CI 不记为通过）。本版本累计 `v0.8.0` 以来的变更：全面修复状态栏 Menu Bar 稳定性与全屏 Space 兼容——支持其他应用原生全屏 Space 下正常弹出左键 Popover 与 macOS 27 Liquid Glass 右键菜单（宿主 `NSPanel` 纳管与 `activeSpaceDidChangeNotification` 自动关闭），新增 `StatusBarClickActionPolicy.mouseEventNumber(from:)` 防护非鼠标 `NSEvent` 读取 `eventNumber` 触发 AppKit 崩溃并收敛全局点击监听为主队列派发，消除 `popoverWillClose` / `popoverDidClose` 约 150ms 关闭动画死区与异步点击监听代次竞态，支持工作区筛选胶囊栏左键拖动（4pt 阈值防误触）与纯垂直滚轮横滑、边缘渐隐及自动滚入视野；修复四态终端舞台顶栏按钮与徽标换行变形与窄宽挤压截断，引入 `TerminalStageHeaderDensity` 宽度分档策略并解耦 `StageHeaderWidthReader` 单屏顶栏宽度测量与内部固定宽控件簇；同步涵盖已合入 `master` 的 `README.md` 精简（PR #146）；`project-records.json` 保持 `schemaVersion = 11`，`Package.resolved` 与内置 `SKILL.md`（`managedSkillRevision = 2`）不变。

源码为 `master` 精确合并提交 `387c92ac15f3f744f071506fcd0b05abafe88808`（[PR #147](https://github.com/my-hosted/DevEnv/pull/147)），不可移动 annotated Tag `v0.8.1`（对象 SHA `13247fa6fbf6dd0777aea744cbfd494f0380bc86`）指向该提交。候选提交（`d5ebe845b85c02ca90079cf31bee39f617114896`）与精确合并提交均通过四组发布契约测试与完整 XCTest 套件（8 个测试类共 `318` 项测试，`0` 失败：`LocalControlServerTests` 32 项、`PortScannerTests` 27 项、`ProjectRecordsTests` 39 项、`ProjectRunSessionsTests` 110 项、`SkillInstallerTests` 12 项、`StatusBarTests` 33 项、`UpdateCheckerTests` 22 项、`WorkspaceNavigationTests` 43 项）。Release 构建、零覆盖率插桩（`CLANG_COVERAGE_MAPPING=NO`、`ENABLE_CODE_COVERAGE=NO`，`__llvm_prf` 节在主二进制与内置 CLI 中均不存在且零 `default.profraw` 残留）、ad-hoc 严格签名（含内置 `Contents/Helpers/devenv`：`arm64`、`devenv 0.8.1 (Build 24)`、`codesign --verify --deep --strict` 通过）、仅 `arm64` 架构、dSYM UUID（`A074E426-DE63-3DA1-AB27-E0E8927A58F3`）与 DMG 挂载/内容校验全部通过；DMG SHA-256 为 `7dd0a84c1d877a17f1d4889cca5bdd6fccb3f21d6a1ee0830850a89506ab9f9b`。上传 Draft Prerelease 后回下载附件完成逐字节 `cmp`、`shasum -a 256 -c` 与 `verify-release-artifacts.sh` 复验一致，再发布为 Prerelease。[Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.8.1)。本地产物、dSYM、回下载副本与完整日志证据保存在 `/Users/zhonghao/Downloads/DevEnv-v0.8.1-release-evidence`（保留至少 90 天）。按所有者要求，确认无活跃服务后使用该正式 DMG 覆盖安装本机 `/Applications/DevEnv.app`（`0.8.1` Build `24`，挂载卷干净卸载零残留）并启动验收通过（运行进程 `/Applications/DevEnv.app/Contents/MacOS/DevEnv`，`devenv --version` 返回 `devenv 0.8.1 (Build 24)`，`devenv ping` 返回 `appVersion: 0.8.1` / `appBuild: 24` / `schemaVersion: 11`，`~/.local/bin/devenv` 软链有效且零 `default.profraw` 残留）。

1. 在 `develop` 更新版本、Build、工作流锁定值和 Release Notes，提交并推送。
2. 运行四组 `scripts/tests/*-contract-tests.sh` 发布契约测试及完整 XCTest，记录候选 SHA。只有已明确授权使用本地验证替代 Hosted CI，且本地验证通过时，才允许合并 `develop → master` Release PR；在 PR 记录替代原因和证据，不修改失败 CI 的结果。
3. 取得远端 `master` 完整 SHA，在当前检出目录切换到该精确提交（可 detached HEAD），确认工作区干净。重新执行全部契约测试、XCTest 和下列 Release 构建；依赖锁文件不得改变。所有正式产物必须来自这个 SHA。
4. 使用新的本次发布输出目录，运行现有脚本（以下变量由操作人设置为本次实际值，`RELEASE_ROOT` 应由 `mktemp -d` 创建）：

   ```bash
   bash scripts/test/run-xctest-suite.sh \
     --project DevEnv.xcodeproj --scheme DevEnv \
     --destination 'platform=macOS,arch=arm64' \
     --derived-data "$RELEASE_ROOT/TestDerivedData" \
     --source-packages "$RELEASE_ROOT/SourcePackages" \
     --test-log "$RELEASE_ROOT/DevEnvTests.log"
   bash scripts/release/build-release-artifacts.sh \
     --version "$VERSION" --build "$BUILD" \
     --output-dir "$RELEASE_ROOT/artifacts" \
     --derived-data "$RELEASE_ROOT/ReleaseDerivedData" \
     --source-packages "$RELEASE_ROOT/SourcePackages"
   ```

5. 构建脚本必须完成 ad-hoc 严格签名、dSYM UUID、版本与 Build、arm64 架构、最终 DMG 只读挂载/卸载、内容和 SHA-256 校验；这是本地通道的 Dry Run 验证。失败时不得创建 Tag。
6. 发布前再次确认 `HEAD` 和远端 `master` 均等于已验证 SHA、工作区和依赖锁未变，且同名 Tag/Release 不存在。创建指向该 SHA 的 annotated Tag 并推送，不允许覆盖或移动。
7. 通过 `gh release create --verify-tag --draft --prerelease` 创建 Draft，使用对应中文 Release Notes，上传已验证的 DMG 和 SHA-256 文件，不重新打包。下载 Draft 附件，再复核摘要与 DMG 内容；在 PR 留下目标 SHA、工具链、测试结果和摘要证据。
8. 仓库所有者最终核对并发布 Draft。保留本次日志、dSYM 和证据至少 90 天；核对无残留挂载，恢复开发分支。只有 Draft 实际发布后才更新当前已发布版本状态。

本地验证后若代码、依赖、版本或目标 SHA 改变，必须重新执行完整验证；若 Tag 已创建则不得重打同名版本。此通道不依赖 GitHub Actions 账单或 Runner 服务，但仍需要 GitHub 仓库发布权限。

本文定义 DevEnv 从 `develop` 晋级到 `master`、生成安装产物并发布 GitHub Release 的可复用流程。首个适用版本是 `v0.1.0` Private Preview。

执行规划由 GitHub 原生父子任务和依赖关系跟踪：

- [v0.1.0 Milestone](https://github.com/my-hosted/DevEnv/milestone/1)
- [发布 v0.1.0 Private Preview（#68）](https://github.com/my-hosted/DevEnv/issues/68)
- [v0.1.0 中文 Release Notes](releases/v0.1.0.md)
- [后续接入 Developer ID、公证与 Stapling（#77）](https://github.com/my-hosted/DevEnv/issues/77)

## 1. 版本定位

**Private Preview（私有预览版）**面向获得仓库访问权限的受邀测试者，不等同于稳定正式版。

`v0.1.0` 的发布边界：

| 项目 | 约定 |
| --- | --- |
| GitHub 仓库 | Private |
| GitHub Release | Prerelease |
| App 版本 | `0.1.0` |
| Build | `1` |
| 最低系统 | macOS 15.0 |
| 架构 | Apple Silicon `arm64`，不包含 `x86_64` |
| 签名 | 完整 ad-hoc App Bundle 签名 |
| Apple 公证 | 不执行 |
| 主产物 | `DevEnv-0.1.0-arm64.dmg` |
| 校验文件 | `DevEnv-0.1.0-arm64.dmg.sha256` |
| 自动更新 | 应用内检查更新与下载安装包（见 [ADR-0017](adr/0017-check-and-download-updates-from-github-releases.md)）；不自动替换安装 |

Private Preview 必须在 Release Notes 中明确说明：

- App 未使用 Developer ID 签名，也未经过 Apple 公证。
- Gatekeeper 阻止首次打开属于当前版本的已知分发限制。
- 测试者只应通过“系统设置 → 隐私与安全性”确认打开；不引导全局关闭 Gatekeeper，也不提供递归移除隔离属性的命令。
- 新版本通过 Private GitHub Release 手动下载，不提供 App 内更新。

## 1.1 应用内检查更新与下载

自引入更新检查起，DevEnv 启动时会在后台静默检查一次公开仓库的 GitHub Releases，并在菜单栏和应用菜单提供「检查更新…」入口。实现见 [ADR-0017](adr/0017-check-and-download-updates-from-github-releases.md)：

- 使用 `/repos/my-hosted/DevEnv/releases` **列表**端点，而不是 `/releases/latest`；因为所有发布都是 `prerelease`，`/latest` 只返回最新稳定版会得到 404。
- 过滤 `draft`，按语义化版本挑选最新且带 `.dmg` 的版本；默认接受 `prerelease`。
- 下载在应用内完成：把匹配的 DMG 下载到用户「下载」目录并显示进度，优先用同名 `.sha256` 资源校验，其次使用资产 `digest`。
- **不自动安装**：下载完成后由用户打开 DMG 手动替换 App。自动替换安装需等 Developer ID 签名与 Apple 公证（issue #77）具备条件后再评估。
- 「跳过此版本」记录在 `UserDefaults`，不进入发布流程，也不改变任何持久化 schema。

发布时仍需同时上传 `DevEnv-<version>-arm64.dmg` 与 `DevEnv-<version>-arm64.dmg.sha256`，更新检查才能完成校验。

## 2. 范围冻结与 Release Blocker

`v0.1.0` 以确认规划时的 `develop` 提交 `f9434dc` 为功能冻结基线。后续发版工程提交可以继续推进分支，但不得扩大产品功能范围；冻结后只允许：

- 修复 Release Blocker；
- 建立 CI、Release Runner、打包与发布自动化；
- 补充发版文档和 Release Notes；
- 修复自动化验证发现的阻塞问题。

以下问题属于 Release Blocker：

- XCTest、Release 构建或最终 DMG 校验失败；
- 已知会导致 App 崩溃的问题；
- Project Record 丢失，或 schema 1–4 无法按现有迁移语义升级；
- 未经用户确认执行项目命令；
- 无法安全停止已经可靠归属于 Project Run Session 的进程；
- 最低系统、CPU 架构、Bundle ID、版本号、Build 或 Tag 不一致；
- DMG 缺少 App、`Applications` 符号链接、可执行文件或必需资源；
- App Bundle 的 ad-hoc 签名或资源完整性校验失败。

普通 UI 瑕疵、非核心扫描缺失，以及能够被清楚解释的证据不足可以记录为 Known Limitations，不阻止 Private Preview。

## 3. 分支、版本与 Tag

### 3.1 分支晋级

- 日常业务代码直接在 `develop` 开发。
- 发版变更也先合入 `develop`。
- Release Blocker 清零后，通过一个 `develop → master` Pull Request 晋级发布内容。
- `master` 的目标合并提交是发布工作流唯一允许接受的正式目标 SHA。
- 不为 `v0.1.0` 增加 `release/*` 分支。

Private 免费仓库当前不能依赖 Branch Protection 或 Ruleset 强制门禁，因此发布工作流必须重新执行全部硬门禁，不能只信任 PR 页面状态。

### 3.2 版本来源

Xcode 项目中的以下值是版本元数据的唯一真相来源：

- `MARKETING_VERSION = 0.1.0`
- `CURRENT_PROJECT_VERSION = 1`

CI 不在构建时动态改写版本。正式发布工作流必须校验：

- 输入版本为 `0.1.0`；
- App 的 `CFBundleShortVersionString` 为 `0.1.0`；
- App 的 `CFBundleVersion` 为 `1`；
- Tag 名为 `v0.1.0`。

后续版本继续使用语义化版本号；Build 使用提交到 Xcode 项目中的单调递增整数。

### 3.3 Tag 策略

- 使用 annotated Tag。
- `v0.1.0` 必须指向已经通过发布门禁的 `master` SHA。
- 首版不把 GPG 或 SSH Tag 签名私钥引入 GitHub Actions。
- 工作流不得覆盖、移动或重新创建已经存在的同名 Tag。
- 正式工作流先创建 Tag，再创建 Draft Prerelease。
- 如果 Draft 被否决，不能移动 Tag；必须放弃该版本号并发布新的 Patch 版本。
- 已发布版本出现阻塞问题时，保留原 Tag 和审计记录，修复后发布新的 Patch 版本，例如 `v0.1.1`。

## 4. Runner 与工具链

### 4.1 日常 CI Runner

日常 CI 使用 GitHub Hosted macOS Runner，负责尽早发现测试和编译问题。它不是最终 arm64 发布产物的信任来源。

### 4.2 Release Runner

正式发布使用按需启停的专用 Apple Silicon Self-hosted Runner：

- 标签至少包含 `self-hosted`、`macOS`、`ARM64`、`release`；
- 只在 Dry Run 和正式发版窗口启动；
- 不作为长期在线的通用开发 Runner；
- 每次运行前确认工作目录干净、磁盘空间充足且没有残留挂载卷；
- 运行完成后停止 Runner，并清理包含未发布产物的工作目录。

Release Runner 固定：

- `Xcode 26.6`
- Build `17F113`

发布工作流开始时必须执行并校验 `xcodebuild -version`。不匹配时立即失败，不自动接受 Runner 当前默认 Xcode。

当前 Xcode 项目直接固定 SwiftTerm `1.11.2`。用于 CI 与发版的 `DevEnv.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` 必须在 #70 启用日常 CI 前纳入版本控制，并锁定其传递依赖 swift-argument-parser `1.8.2`；自锁文件提交起，依赖解析不得改写它。

### 4.3 Runner 生命周期操作手册

Runner 的首次注册、启动、停止、更新、发版前检查、发版后清理和故障恢复命令统一记录在 [Apple Silicon Release Runner 操作手册](release-runner.md)。核心约束如下：

- 常态下 Runner 服务停止，GitHub 页面显示 `Offline`；
- 发版窗口开始时启动服务并确认 `Idle`、四个标签、`arm64` 和 `Xcode 26.6 (17F113)`；
- 先运行 `.github/workflows/release-runner-validation.yml`，通过后才允许 Dry Run 或正式发布；
- 工作流预检至少要求 50 GiB 可用磁盘、干净 Checkout、无 DevEnv 残留挂载卷且 Runner 服务正在运行；
- 发版窗口结束后清理未发布产物并停止服务，不在宿主机长期保留日志、测试结果或 dSYM 副本；
- Runner 或工具链异常时不得改派到普通开发机或 GitHub Hosted Runner，恢复后必须从干净 Checkout 重新执行完整门禁。

## 5. GitHub Actions 结构

以下供应链约束同时适用于日常 CI 与 Release workflow：

- 工作流默认权限为 `contents: read`，只在明确需要的 Job 提升权限；
- 所有外部 Actions 固定完整 Commit SHA，并在注释中记录对应版本；
- 不使用可移动的 `@main`、`@master` 或仅主版本标签。

### 5.1 `.github/workflows/ci.yml`

触发范围：

- Pull Request 指向 `develop` 或 `master`；
- Push 到 `develop` 或 `master`。

职责：

1. Checkout 精确 Commit；
2. 校验 Release Runner 预检脚本与受控工作流契约；
3. 在 `macos-26` arm64 镜像上校验 Xcode `26.6 (17F113)`，并输出 Swift 版本；
4. 校验 `Package.resolved` 未被解析过程改写；
5. 执行 XCTest；
6. 执行 Release 编译检查；
7. 保存失败时需要的测试结果和构建日志。

三个工作流统一调用 `scripts/test/run-xctest-suite.sh`：先通过 `xcodebuild build-for-testing` 编译测试宿主，再使用 Xcode 自带的 `xctest` 直接加载测试 Bundle，并把完整结果写入 `DevEnvTests.log`。这样保留全部 XCTest 覆盖，同时避免无交互 Runner 在 LaunchServices 启动 App 测试宿主时无限等待；测试进程启动后会清除仅用于加载宿主动态库的 `DYLD_*` 环境，并按 XCTestCase 类使用独立进程，防止 Shell、工具子进程和进程级测试状态相互污染。

CI 专属权限约束：

- 工作流保持 `contents: read`；
- 不授予 Release、Issues、Pull Requests 或 Packages 写权限。

### 5.2 `.github/workflows/release-runner-validation.yml`

只允许 `workflow_dispatch`，使用 `self-hosted`、`macOS`、`ARM64`、`release` 四个标签的交集选择专用 Runner。该受控验证工作流负责：

1. 执行 Release Runner 服务、架构、固定 Xcode、磁盘、工作区和挂载卷预检；
2. 使用锁定依赖在 `arm64` 上运行全部 XCTest；
3. 生成 Release App，并确认可执行文件仅包含 `arm64`；
4. 失败时上传诊断日志与测试结果；
5. 无论成功或失败都清理宿主机上的未发布产物。

该工作流不切换 Xcode、不创建 DMG、不写入 Tag 或 GitHub Release，也不能替代正式 Dry Run。

### 5.3 `.github/workflows/release.yml`

只允许 `workflow_dispatch`。输入至少包括：

- `mode`: `dry-run` 或 `release`；
- `version`: 例如 `0.1.0`；
- `target_sha`: 完整 Commit SHA。

共同前置校验：

1. `target_sha` 必须存在；
2. `target_sha` 必须等于远端 `master` 当前 HEAD；
3. 工作区必须精确 Checkout 到 `target_sha`；
4. 工作区必须干净；
5. Xcode 必须为 `26.6 (17F113)`；
6. Xcode 项目版本必须与输入版本和预期 Build 一致；
7. 正式模式下，同名 Tag 和 Release 必须不存在。

共同构建步骤：

1. 使用锁定依赖执行全部 XCTest；
2. 生成仅含 `arm64` 的 Release App；
3. 对完整 App Bundle 执行 ad-hoc 签名；
4. 执行 `codesign --verify --deep --strict`；
5. 生成 dSYM；
6. 制作简洁 DMG；
7. 挂载并验证最终 DMG；
8. 生成并复核 SHA-256；
9. 上传构建日志、测试结果与 dSYM，保留 90 天。

权限分层：

- 测试、构建和校验 Job 使用 `contents: read`；
- 只有正式模式的 Tag/Release Job 使用 `contents: write`；
- 正式写入步骤必须依赖全部门禁成功，不允许使用 `continue-on-error` 绕过。

## 6. App 与 DMG 产物契约

### 6.1 App

最终 App 必须满足：

- 路径为 `DevEnv.app`；
- Bundle ID 为 `io.github.zh826256645.DevEnv`；
- `CFBundleShortVersionString` 为发布版本；
- `CFBundleVersion` 为对应 Build；
- 主可执行文件存在且具有执行权限；
- 主可执行文件只包含 `arm64`；
- 不包含测试 Bundle 或 XCTest Framework；
- App Icon 来自项目现有 `AppIcon.appiconset`；
- 完整 App Bundle 已做 ad-hoc 签名并通过严格校验。

ad-hoc 签名只提供 Bundle 内部完整性校验，不构成开发者身份信任，也不会让 App 通过 Gatekeeper 分发评估。发布说明不得把它描述成 Developer ID 签名或 Apple 公证。

### 6.2 DMG

DMG 采用不依赖 Finder 或 AppleScript 的简洁结构：

- `DevEnv.app`
- 指向 `/Applications` 的 `Applications` 符号链接

首版不加入自定义背景、Finder 窗口尺寸或图标坐标。目标是让 CI 稳定生成和验证结构一致的安装卷，而不是保证不同运行之间的 DMG 字节完全相同。

最终校验必须挂载发布文件本身，并验证：

- 卷能够只读挂载；
- App 和 `Applications` 链接存在；
- 链接目标准确；
- App 版本、Build、Bundle ID 和架构准确；
- App 可执行文件与资源完整；
- ad-hoc Bundle 签名有效；
- SHA-256 文件与 DMG 实际摘要一致；
- 校验完成后卷能够正常卸载。

### 6.3 构建与校验脚本

Release workflow 必须调用仓库脚本，而不是在 YAML 中复制签名或 DMG 逻辑：

```bash
scripts/release/build-release-artifacts.sh \
  --version 0.1.0 \
  --build 1 \
  --output-dir "$RUNNER_TEMP/release-artifacts" \
  --derived-data "$RUNNER_TEMP/ReleaseRunnerDerivedData" \
  --source-packages "$RUNNER_TEMP/SourcePackages"
```

脚本把 `--version` 与 `--build` 仅作为期望值校验，不会改写 Xcode 项目的 `MARKETING_VERSION` 或 `CURRENT_PROJECT_VERSION`。它在临时目录中构建并签名 App、核对 dSYM UUID、创建 DMG 和 SHA-256，调用 `verify-release-artifacts.sh` 挂载最终 DMG 完成验收后，才把三个产物发布到输出目录。若需独立复核已有产物，运行：

```bash
scripts/release/verify-release-artifacts.sh \
  --dmg DevEnv-0.1.0-arm64.dmg \
  --checksum DevEnv-0.1.0-arm64.dmg.sha256 \
  --version 0.1.0 \
  --build 1
```

两个脚本均为非交互式；已有同名输出时构建脚本会拒绝覆盖。

## 7. 数据兼容边界

`v0.1.0` 保留现有开发构建中的 Project Record、Project Run Configuration 和 Project Trust：

- Project Record schema 1–4 的迁移测试必须通过；
- 不允许静默丢弃或覆盖不兼容的 Project Record；
- Machine Snapshot 是可重建缓存；旧 schema 无法读取时可以重新执行 Environment Scan；
- Machine Snapshot 重建不应被描述成 Project Record 数据丢失。

## 8. 发版步骤

### 8.1 准备

1. 在 `develop` 完成 CI、Release Runner、打包脚本、发布工作流和文档；
2. 确认 `v0.1.0` Milestone 中没有开放的 Release Blocker；
3. 确认版本为 `0.1.0 (1)`；
4. 准备中文 Release Notes，至少包含版本定位、系统要求、架构、安装限制、安装步骤、主要变更、Known Limitations 和校验方法；
5. 创建并合并 `develop → master` Release PR；
6. 记录目标 `master` 完整 SHA。

### 8.2 Dry Run

1. 启动专用 Apple Silicon Release Runner；
2. 手动触发 `release.yml`，选择 `dry-run`；
3. 输入 `0.1.0` 和目标 `master` SHA；
4. 等待全部测试、构建、签名、DMG 和校验步骤通过；
5. 确认 Actions Artifact 中存在 DMG、SHA-256、dSYM、测试结果和构建日志；
6. Dry Run 不创建 Tag 或 GitHub Release。

Dry Run 失败时，修复必须先进入 `develop`，再通过新的 `develop → master` PR 晋级；随后使用新的 `master` SHA 重新 Dry Run。

### 8.3 正式发布

1. 确认 Dry Run 已对当前 `master` SHA 成功；
2. 再次触发 `release.yml`，选择 `release`；
3. 工作流重新执行全部硬门禁，不复用未经重新验证的本地输出；
4. 门禁通过后创建 `v0.1.0` annotated Tag；
5. 创建 Draft GitHub Prerelease，上传 DMG 和 SHA-256；
6. 仓库所有者核对 Tag、目标 SHA、文件名、摘要和中文 Release Notes；
7. 在 GitHub UI 发布 Prerelease；
8. 停止专用 Runner，并清理未发布工作目录；
9. 关闭 Milestone 中已完成的发版任务。

当前规划不要求人工功能冒烟。实际发布的 arm64 App 必须由专用 Apple Silicon Runner 执行 XCTest，并通过最终 DMG 自动校验。

## 9. 发布失败与后续修订

### 9.1 Draft 被否决

正式工作流已创建 Tag 后，如果 Draft 因产物或内容问题被否决：

- 不移动或删除后重打同名 Tag；
- 记录否决原因；
- 修复后增加 Patch 版本并重新执行完整流程。

### 9.2 已发布版本出现严重问题

- 保留原 Release 和 Tag 的审计记录；
- 在 Release Notes 顶部标明已知严重问题；
- 必要时撤下 DMG，但保留版本说明；
- 修复从 `develop` 晋级到 `master`；
- 发布新的 Patch 版本，不替换旧二进制。

## 10. 不属于 v0.1.0 的工作

以下工作不阻塞 `v0.1.0`，应单独跟踪：

- Developer ID Application 签名；
- Hardened Runtime 正式分发配置；
- Apple Notary Service 公证；
- DMG Stapling 与 Gatekeeper 正向评估；
- 自动更新（自动替换安装）；应用内检查更新与下载已在 [ADR-0017](adr/0017-check-and-download-updates-from-github-releases.md) 中实现；
- 面向公开仓库或公众分发的许可证、隐私和支持政策。

在测试范围扩大到非仓库成员之前，应优先完成 Developer ID 签名、公证与 Stapling。
