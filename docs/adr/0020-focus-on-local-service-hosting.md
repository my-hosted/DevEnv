---
status: accepted
---

# 聚焦本地常驻开发服务托管核心定位，移除本机环境体检与项目要求比对模块

DevEnv 早期同时承载「macOS 本机开发环境体检 + 项目清单要求比对」与「AI 协同开发本地常驻服务统一托管台」两条产品线。随着本地控制面、内置 `devenv` CLI、`devenv` SKILL、工作区关联账号与持续交互终端成为日常高频核心价值，并存的全机环境扫描与静态清单分析导致应用冷启动阻塞、侧边栏信息架构过载、大量低频代码与文档噪声，以及用户对「项目未满足」与「服务能否启动」的持续概念混淆。

本决定明确将 DevEnv 的产品与架构边界收敛为**专注的 macOS 本地常驻开发服务统一托管台**，整体移除全机环境体检与项目清单要求比对模块，并将端口观察、项目模型、持久化 schema 与界面导航重构为单一聚焦架构。

## Considered Options

- **继续双轨并存（维持全机环境扫描 + 本地服务托管）**：否决。两条产品线在冷启动行为、持久化模型、UI 导航与维护成本上持续互相拖累，且环境扫描依赖加载用户登录 Shell `PATH` 与多 Provider 子进程，带来额外不确定性与冷启动等待。
- **保留环境扫描代码但默认折叠隐藏**：否决。未能消除约一万行低频维护负担、多套图标与复杂测试矩阵，也无法简化 `project-records.json` 数据模型。
- **彻底聚焦本地常驻服务托管，抽离轻量 `PortScanner` 并整体移除环境体检与清单比对（采纳）**：核心路径（冷启动、工作区、运行配置、持久终端、工作区账号、本地控制面与双源端口避让）无任何功能减损，同时彻底消除冷启动阻塞与无关复杂度。

## 已确认的决定

1. **抽离轻量 `PortScanner`（纯 TCP 监听与 PID 采集）**：
   - 新增独立 `PortScanner`，仅调用固定绝对路径 `/usr/sbin/lsof`（`-nP -iTCP -sTCP:LISTEN -Fpcftn`），采集本机 TCP 监听进程的 PID、进程名与 `ListenerBinding`（IPv4/IPv6 地址与端口），不依赖登录 Shell `PATH` 初始化，不读取进程 `argv`/工作目录，不执行项目归属、宿主 App 归属或数据库安装路径匹配。
   - 为保持 `devenv ports` / `devenv port find` / `devenv status` 的本地控制面 JSON 契约向后兼容，`LocalControlLivePortItem.attributionName` 与 `attributionPath` 保留为可选字段并输出 `nil`。
2. **移除冷启动扫描阻塞并收敛端口刷新策略**：
   - 应用启动直达默认首页「工作区 → 运行配置」，不再存在全机扫描与首屏加载等待，彻底移除 `machine-snapshot.json` 持久化依赖。
   - 本地控制面与 CLI（`devenv ports` / `port find` / `status`）按需实时扫描；UI 通过 `PortAutoRefreshPolicy` 仅在存在活动会话或当前位于「端口占用」页时按用户配置间隔轮询，空闲时保持零 `lsof` 调用。
3. **精简 `ProjectRecord` 并将 `project-records.json` 升级至 schema v11**：
   - 移除项目清单解析（`ProjectRequirements`）、批量递归目录扫描、`Ignored Projects`、`Project Notices` 与 `Project Run Suggestions`。
   - `ProjectRecord` 精简为轻量项目目录锚点，仅保留 `id`、`workspaceID`、`title`、`path` 与可选 `environmentInjectionCommand`，服务于 `devenv --project` 软链规范化匹配、异步目录可用性检查、`.git/HEAD` 轻量分支显示、项目级前置环境变量注入与运行配置关联。
   - `project-records.json` 升级为纯净的 `schemaVersion = 11`（移除 `ignoredProjects`、`firstDiscoveredAt`、`lastDiscoveredAt`、`isNew`、`boundary`、`sourceIdentity`、`sourceProjectID`）；加载时自动无损迁移 `v1`–`v10`（含早期 v10 配置级 `accounts` 提升至所属工作区）并沿用 `0700`/`0600` + `O_CLOEXEC` 原子落盘，遇到 `v12+` 继续显式拒绝以防降级丢数据。
4. **纯内存运行时品牌推断与资产收敛**：
   - 移除全机运行时/包管理器/数据库/Homebrew 等 11 套无引用图标资产，保留 7 套 `Runtime*Logo`（Node.js、Python、Go、Java、Rust、Ruby、Lua）、`GitLogo`、`AppIcon` 与 `StatusBarIcon`。
   - 运行配置与「端口占用」外部进程的运行时品牌图标改为纯内存按启动命令或进程名关键词推断，复用统一的品牌色、圆角底板与内边距样式。
5. **收敛侧边栏导航、运行监控与设置页**：
   - 侧边栏精简为：**工作区**（默认首页，顶部保留「运行配置 / 项目 / 关联账号」三大同级 Tab；项目页采用精简列表与单页直出详情）、**运行监控**分组（「全部运行中」「端口占用」）、底部**设置**（收敛为「外观」「AI 技能与本地控制」「端口刷新设置」「检查更新」四组）。
   - 「全部运行中」替代旧「总览」：跨工作区展示活动会话与运行失败记录，有失败时顶部按需展示紧凑红色提示条（多条可滚动限高）并支持一键跳转，行内同步展示错误摘要；移除 `OverviewAttention` 风险系统与右上角通知铃铛。
   - 「端口占用」替代旧「本地服务」：基于 `PortScanner` 与活动 `Run Session` 进程树归属区分「DevEnv 托管」与「外部进程」，支持全部/托管/外部筛选与多词搜索，按托管优先 + 最低监听端口升序排序；外部进程严格只读，绝不提供强杀入口。
   - 删除「系统信息」整页、`EnvironmentScanner`、`HomebrewServiceManager`、`OverviewAttention` 与 `EnvironmentViewModel`。

## Consequences

- **被取代（Superseded）的历史 ADR**：[ADR-0002](0002-read-only-environment-scan-snapshot.md)、[ADR-0003](0003-source-aware-runtime-discovery.md)、[ADR-0004](0004-keep-environment-scan-local.md)、[ADR-0005](0005-map-database-listeners-by-installation-path.md)、[ADR-0006](0006-attribute-runtime-services-by-working-directory-and-app-path.md)、[ADR-0007](0007-refresh-dynamic-listening-status.md)、[ADR-0008](0008-model-projects-by-root-and-component.md)、[ADR-0009](0009-group-project-requirements-by-capability.md)、[ADR-0013](0013-initialize-machine-tool-search-path-from-login-shell.md) 与设计文档 [macos-environment-scan.md](../design/macos-environment-scan.md) 均随对应模块移除而废止，仅保留历史记录。
- **同步演进的在生效 ADR**：[ADR-0001](0001-run-without-app-sandbox.md)、[ADR-0010](0010-separate-trusted-project-runs-from-environment-scans.md)、[ADR-0014](0014-organize-independent-runs-in-workspaces.md)、[ADR-0016](0016-inject-project-environment-before-run-commands.md)、[ADR-0018](0018-expose-local-control-api-and-sync-agent-skill.md)、[ADR-0019](0019-associate-accounts-with-workspaces.md) 继续保持核心决定生效，其中涉及已移除扫描模块或旧 schema 版本号的表述以本 ADR 为准。
- **降级兼容边界**：旧版 DevEnv（仅支持 `schemaVersion <= 10`）将拒绝读取迁移后的 `v11` `project-records.json`；这是沿用既有降级保护契约的预期行为，升级前建议备份本机应用数据。
- **非扫描权限边界更清晰**：DevEnv 不再因环境扫描而加载用户登录 Shell 配置文件；仅在用户或本地控制面显式启动运行配置时，以用户默认登录 Shell 在 PTY 中执行已保存命令。
