# DevEnv

> AI 协同开发时代的 macOS 本地服务统一托管台。

本机所有**长期常驻的本地开发服务**（dev server、前端、后端 API、worker、watcher 等），都应由 **DevEnv** 统一托管。当你用 Claude Code、Codex、Antigravity、Cursor 等 AI 工具改完功能、准备做 E2E 测试或接口验证时，AI 不再盲目用 `nohup` 或散落的后台终端重新拉起一套服务，而是通过内置 **`devenv` SKILL** 与原生 **`devenv` CLI** 自动发现已在运行的对应服务并直接复用现成端口与地址；未运行或尚无配置时，再按需拉起、组织工作区、注入开发环境、查询工作区关联测试账号并分配无冲突端口。**DevEnv 不用于运行一次性配置**——一次性测试、探测、诊断、健康检查或 `docker run --rm` 短生命周期命令应直接在前台终端执行，不要创建 DevEnv 运行配置。

| 常见场景 | 传统散落终端 / 临时后台启动 | DevEnv 统一托管 + AI 自发现 |
| --- | --- | --- |
| AI 改完代码做 E2E 验证 | 找不到已有服务，重复起一套或直接连错端口 | 先查项目运行状态，已在运行即直接复用现成监听端口与 URL |
| 多项目并行开发端口冲突 | 直接撞端口报错，甚至误杀正在运行的外部进程 | 双源查重（实时 TCP 监听 + DevEnv 已保存配置），自动避让且绝不强杀外部进程 |
| 开发环境配置与 `.env` | 漏掉前置环境变量，或误用生产配置启动服务 | 关联项目级环境变量注入，SKILL 强约束默认以开发环境启动 |
| 页面未登录与多角色测试账号 | 前后端分仓账号分散，AI 每次中断向人索要密码 | 工作区统一维护多角色关联账号，AI 按需显式定位只读查询登录 |
| 排错与人机协同接管 | 后台进程黑盒难看日志，关窗就丢上下文 | 所有服务实时同步到 GUI 工作台与菜单栏，AI 读日志、人可随时接管交互终端 |

## AI 改完代码做 E2E 验证时发生了什么

接入 `devenv` SKILL 后，AI 在启动服务或执行 E2E 测试前遵循**“先查、再复用、未运行才启、缺失才建”**的闭环：

```mermaid
flowchart TD
    A["AI 完成代码修改，准备执行 E2E 验证"] --> B["执行 devenv status --project-path 根目录 --json"]
    B --> C{"已有匹配运行配置？"}
    C -->|"是：sessionState == running"| D["直接复用现成监听端口与 webURL 执行 E2E"]
    C -->|"是：ready / inactive / stopped / exited"| E["执行 devenv start config-id --wait-port --json"]
    E --> F["执行 devenv logs --since-current-run 与 status 确认服务就绪"]
    F --> D
    C -->|"否：尚无运行配置"| G["复用或创建工作区与项目记录，按需配置项目级开发环境变量"]
    G --> H["执行 devenv ports 与 port find 双源查重，分配无冲突端口"]
    H --> I["以开发环境命令创建运行配置并等待端口就绪"]
    I --> F
```

### 真实 CLI 闭环示例

```bash
# 1. 先检查当前项目是否已有运行配置及服务是否已在运行
devenv status --project-path "/Users/you/Projects/web-app" --json

# 2a. 若 sessionState == "running" 且 listeners 正常：直接复用对应端口/URL 做 E2E 验证
# 2b. 若已有配置但处于 ready / inactive / stopped / exited：启动并等待监听端口就绪，读取当次启动日志
devenv start <config-id> --wait-port --json
devenv logs <config-id> --since-current-run --tail 80 --json

# 3. 若尚无配置：幂等复用/创建工作区与项目，配置开发环境注入并双源避让端口
devenv workspace create --name "Web App" --json
devenv project add --workspace <ws-id> --path "/Users/you/Projects/web-app" --json
devenv project env --project <project-id> --command "source .env.development" --json
devenv ports --json
devenv port find --prefer 5173 --json

# 使用推荐的空闲端口创建开发环境配置并启动等待端口就绪
devenv config create \
  --workspace <ws-id> \
  --project <project-id> \
  --name "Web Dev" \
  --command "npm run dev -- --port <PORT>" \
  --cwd "/Users/you/Projects/web-app" \
  --web-url "http://localhost:<PORT>" \
  --json
devenv start <config-id> --wait-port <PORT> --json

# 4. 页面未登录时：显式定位工作区按需查询关联账号完成登录
devenv accounts --project-path "/Users/you/Projects/web-app" --json
devenv accounts --workspace <ws-id> --account "管理员" --reveal --json
```

### 关键保障机制

- **严格区分 `running` 与 `ready`**：`sessionState == "ready"` 仅表示交互 Shell 空闲等待输入，不代表服务在运行；只有 `running` 且确认 `listeners` / 日志正常时才直接复用，避免 E2E 请求打空。
- **默认运行开发环境**：`devenv` SKILL 强制约束 AI 在用户未明确指定其他环境时，一律选用开发启动入口（如 `npm/pnpm/yarn/bun run dev`、`uvicorn --reload`、`go run`、`cargo run`）与开发环境配置（如 `.env.development` / `.env.local`），严禁擅自修改生产配置。
- **双源端口查重，绝不强杀外部进程**：`devenv ports` 与 `devenv port find` 同时检查本机实时 TCP 监听（通过固定 `/usr/sbin/lsof` 轻量采集，并含 IPv4/IPv6 loopback bind 探测，自动避开 `3306 / 5000 / 5432 / 6379 / 7000 / 11211 / 27017` 等常见保留端口）和 DevEnv 全部已保存配置中声明的端口；当首选端口被非 DevEnv 外部进程占用（`preferredPortConflict.hasExternalProcess == true`）时，自动改用 `recommendedPort` 并告知用户，**绝不强杀外部进程**。
- **最小暴露的工作区账号查询**：`status` / `list` 仅返回工作区账号脱敏摘要（不含明文密码）；`devenv accounts` 强制要求显式指定 `--workspace` / `--project` / `--config` 定位目标工作区（fail-closed，绝不隐式依赖当前界面选中的工作区），仅显式传入 `--reveal` 且设置页开启允许开关时才返回明文密码。
- **后台静默拉起，不打断开发**：若调用 CLI 时 `DevEnv.app` 尚未运行，CLI 会通过 `open -g -j -a DevEnv --args --background` 后台静默拉起宿主 App（不弹窗、不抢焦点、抑制启动自动更新弹窗），待只读 `ping` 确认控制服务就绪后再单次发送真实业务请求。

## 开箱即用：零配置接入 AI Agent 与 `devenv` CLI

将 `DevEnv.app` 拖入「应用程序」并启动后，无需手动配置 MCP 或复制提示词：

- **自动同步 SKILL**：DevEnv 自动将内置 `devenv` SKILL 安装到 `~/.agents/skills/devenv/`，并仅为本机**已存在**的常见 Agent 目录建立 `skills/devenv` 软链，覆盖以下 6 类工具：
  - **Claude Code**（`~/.claude`）
  - **Codex**（`~/.codex`）
  - **Antigravity**（`~/.gemini/antigravity`）
  - **Cursor**（`~/.cursor`）
  - **OpenCode**（`~/.config/opencode`）
  - **Windsurf**（`~/.codeium/windsurf`）
- **内置原生 `arm64` CLI**：自动尝试将内置 CLI 软链到 `~/.local/bin/devenv`；若当前 Shell 的 `PATH` 未包含该目录，SKILL 会自动回退调用 `/Applications/DevEnv.app/Contents/Helpers/devenv`。
- **冲突保护与图形管理**：托管目录通过 `.devenv-managed.json`（版本与文件 SHA-256 哈希）校验完整性。DevEnv 升级时自动更新未手改的托管文件；若检测到本地手动修改或同名非托管目录，会跳过覆盖并在「设置 → AI 技能与本地控制」中提示，支持一键安装、覆盖更新、重新安装、卸载，或随时关闭自动同步与本地控制服务。

### `devenv` CLI 常用命令速查

所有查询与变更命令均支持 `--json` 结构化输出与 `--flag=value` 写法：

| 目的 | 命令 |
| --- | --- |
| 连通性检查 / 查看版本 | `devenv ping --json` / `devenv version --json` |
| 按项目或配置查看实时状态与监听端口 | `devenv status [config-id] [--workspace <id\|name>] [--project-path <path>] [--running] [--state <states>] [--compact] --json` |
| 列出工作区、项目与运行配置 | `devenv list [--workspace <id\|name>] [--project-path <path>] [--running] [--state <states>] [--compact] --json` |
| 查看、创建或重命名工作区（默认同名复用） | `devenv workspace <list\|create\|rename> ... --json` |
| 管理项目记录与项目级环境变量注入 | `devenv project <list\|add\|rename\|move\|env> ... --json` |
| 创建、更新、迁移或启禁用运行配置（非破坏性） | `devenv config <create\|update\|move\|disable\|enable> ... --json` |
| 启动 / 停止 / 重启 / 等待真就绪 | `devenv start <target> [--wait-port [port]] [--wait-log <regex>] --json` / `devenv stop <target> [--wait <sec>] --json` / `devenv restart <target> [--wait-port [port]] --json` / `devenv wait <target> [--wait-port [port]] [--wait-log <regex>] --json` |
| 工作区批量启动 / 停止（`>5` 个需 `--yes`） | `devenv start --workspace <id\|name> [--yes] --json` / `devenv stop --workspace <id\|name> [--yes] --json` |
| 读取与过滤终端日志（支持仅当次运行切片） | `devenv logs <target> [--tail <lines>] [--grep <regex>] [--since-current-run] --json` |
| 关闭托管会话 / 清空终端 / 显式聚焦主窗或打开网页 | `devenv close <target> [--force] --json` / `devenv clear <target> --json` / `devenv focus <target> [--inspector] --json` / `devenv open <target> --json` |
| 双源查看已占用端口 / 推荐空闲端口 | `devenv ports --json` / `devenv port find [--prefer <port>] [--start <port>] [--end <port>] [--exclude <p1,p2>] --json` |
| 查看工作区关联账号（需显式定位，默认脱敏） | `devenv accounts (<workspace-id\|name> \| --workspace <id\|name> \| --project-path <path> \| --config <config-id>) [--account <id\|label>] [--reveal] [--json]` |
| 检查、同步或卸载 `devenv` SKILL | `devenv skill <status\|install\|uninstall> [--force] --json` |

## 三端协同：终端优先图形工作台与菜单栏一键面板

DevEnv 采用清晰的三端分工——**`devenv` CLI + SKILL 面向 AI Agent 默认静默后台控制**、**菜单栏面板负责日常一键启停与速查**、**主窗口聚焦持续日志与交互排错**（即开即用、零冷启动扫描阻塞）：

- **可折叠工作区服务树与 46pt 融合顶栏**：主窗口采用单行 46pt 融合顶栏与交通灯对齐（支持 `⌘\` 一键收起侧栏，将 82%–100% 窗口面积留给终端，支持 `⌘P` 侧栏搜索键盘 `↑/↓/Return` 直达）；左侧栏聚合工作区与运行服务树（常驻「全部运行中」汇总入口），底部提供单行紧凑管理图标栏（**配置 / 项目 / 账号 / 端口 / 设置**），侧栏折叠时所有全幅管理页顶栏标题自动升级为轻量分组切换器。
- **四态终端舞台与终端查看增强**：支持 **单屏 / 双屏（可拖拽分隔条调宽）/ 导播台（主 + 副，支持快捷换槽）/ 网格（默认跨工作区活跃终端）** 四种布局并自动记忆偏好；提供终端字号热缩放（`⌘+` / `⌘-` / `⌘0`）、`⌘K` 清屏、`⌘↓` 滚底恢复跟随锁、终端内日志搜索（`⌘F` / `⌘G` / `⇧⌘G`，支持正则/整词匹配、最新输出反向定位及网格全屏态搜索）、自动滚动/暂停跟随锁、`🔑 账号速查` Popover、右侧滑出详情抽屉（`⌘I`，不卸载底层终端）以及两档内容内边距；每条配置在内置持续交互终端中运行（支持 `zsh`、`bash`、`fish`、`sh`）。
- **浅/深色双模终端配色与热切换**：跟随系统深/浅色外观（浅色模式默认采用柔和浅色终端画布与 WCAG AA 高对比 ANSI 16 色板，深色模式采用矿物炭蓝协调色板）；设置页提供「终端外观：跟随应用 / 始终深色」热切换，零重启即时刷新全部会话。
- **配置管理、项目锚点与工作区关联账号**：全幅管理页职责纯粹——「配置」与「项目」两页均支持左右自由拖拽分栏与独立宽度持久化（双击分隔条还原默认）；「配置」页直出配置详情与「前往终端查看」（不重复内嵌终端），提供 7 字段多词搜索筛选、7 套运行时品牌图标、批量启停与多选批量清理/启禁用；「项目」页聚焦轻量目录路径锚点（供 AI `--project-path` 精确匹配）、实时 `.git/HEAD` 分支展示与项目级前置环境注入命令；「账号」页在工作区统一维护多角色登录账号（默认掩码、单条显隐与一键复制）。
- **运行监控（「全部运行中」与「端口占用」）**：
  - **全部运行中**：跨工作区聚合活动会话与运行失败记录（与侧栏及菜单栏严格统一运行中 / 就绪 / 异常口径）；出现失败时顶部展示单行紧凑异常提示并支持一键跳转定位。
  - **端口占用**：通过轻量 `PortScanner` 实时展示本机 TCP 监听进程，基于进程树确定性归属区分「DevEnv 托管」与「外部进程」，支持筛选与多词搜索，按托管优先 + 最低端口升序排列，端口与 PID 统一采用无千分位纯数字展示；外部进程严格只读，绝不提供强杀入口。
- **菜单栏 SwiftUI 一键操作面板与常驻保活**：切换工作区或关闭主窗口都不会结束运行中的服务；左键点击菜单栏图标呼出跨工作区一键操作 Popover（支持工作区胶囊筛选与多词搜索、单行一键启停/重启/开网页、确证监听端口直开/复制、`>5` 内联确认批量启动、工作区关联账号速查与一键跳转主窗口终端，收起面板时零后台渲染与零明文残留），右键点击呼出精简原生菜单；仅在完全退出 App 时结束 DevEnv 持有的全部会话。
- **精简设置页**：集中管理外观（浅色 / 深色 / 跟随系统、5 套配色预设与终端外观/字号）、AI 技能与本地控制（含「允许 AI 读取工作区账号凭证」独立开关）、端口刷新设置（仅在存在活动会话或查看端口占用页时轮询，空闲零 `lsof`）与检查更新。

## 下载与安装

当前可下载的预览版本为 [`v0.8.0` Private Preview（Build 23）](https://github.com/my-hosted/DevEnv/releases/tag/v0.8.0)，面向受邀测试者，尚不属于稳定正式版。

发布版要求 **macOS 15.0 及以上、Apple Silicon（arm64）**，不包含 Intel 构建。

1. 从 [v0.8.0 Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.8.0) 下载 `DevEnv-0.8.0-arm64.dmg` 和 `DevEnv-0.8.0-arm64.dmg.sha256`。
2. 将两个文件放在同一目录，在该目录打开终端并执行：

   ```bash
   shasum -a 256 -c DevEnv-0.8.0-arm64.dmg.sha256
   ```

   确认输出 `DevEnv-0.8.0-arm64.dmg: OK` 后再安装。
3. 完全退出旧版 DevEnv，打开 DMG，将 `DevEnv.app` 拖入 `Applications`，然后启动。

发布版使用 ad-hoc 签名，未使用 Developer ID 签名，也未经 Apple 公证。首次打开若被 Gatekeeper 阻止，请先尝试打开，再到“系统设置 → 隐私与安全性”确认打开；不要全局关闭 Gatekeeper 或递归移除隔离属性。

DevEnv 支持在应用内**检查更新**：启动时自动检查一次，也可在菜单栏、应用菜单或设置页中点击「检查更新…」。发现新的预览版后，可在应用内直接下载 DMG 并校验 SHA-256，再打开安装包手动完成更新；DevEnv 不会自动替换已安装的 App。升级前建议备份 App 数据，并结束需要保留的工作后完全退出旧版；运行会话和终端输出不会跨 App 进程恢复。版本变更与已知限制见 [v0.8.0 Release Notes](docs/releases/v0.8.0.md)。

## 安全与使用边界

### 本地控制面边界

- **仅限本机同用户访问**：本地控制服务通过当前用户私有 Unix Domain Socket 提供访问（默认路径 `~/Library/Application Support/DevEnv/run/control.sock`），目录权限严格校验为 `0700`、Socket 文件权限为 `0600`，每次连接通过 `getpeereid` 校验对端有效用户 ID。
- **仅托管长期常驻服务与防滥建护栏**：DevEnv 定位为长期常驻本地开发服务工作台，不用于运行一次性测试/探测/诊断命令；本地控制面对 CLI 新建配置实施防滥建保护，硬拒绝明显带随机哈希/UUID/时间戳后缀的名称，单工作区通过 CLI 最多保存 30 个配置（命中已有配置复用不受影响），并对疑似一次性命令附带提醒。
- **非破坏性接口约束**：仅开放查询、幂等创建/更新及启停/重启/读日志，**明确不开放删除工作区、删除项目记录或删除运行配置等破坏性操作**，不开放通过控制接口增删改关联账号，且**绝不强杀非 DevEnv 托管的外部进程**；需要批量清理配置时请在 DevEnv 运行页使用「多选」操作。
- **随时一键停用**：本地控制服务默认开启，可在「设置 → AI 技能与本地控制」中随时关闭并立即移除 Socket 文件。设计决策见 [ADR-0018](docs/adr/0018-expose-local-control-api-and-sync-agent-skill.md)。

### 应用运行与监听边界

- DevEnv 当前不启用 App Sandbox；通过图形界面或本地控制面启动的命令均以当前用户权限在 PTY 中通过默认登录 Shell 执行。
- DevEnv 不执行全机环境扫描或项目清单静态分析；端口监听仅在需要时调用固定 `/usr/sbin/lsof` 读取本机 TCP 监听进程与端口（不加载登录 Shell 初始化文件、不读取进程参数或做项目归属推断），空闲时零轮询。
- 停止操作相当于发送 Ctrl+C，不强制杀死无响应的命令；必要时可显式关闭终端。进程清理受进程树归属核验与系统权限约束。
- 运行配置卡片仅展示能够通过进程树确证归属于该活动会话的监听端口；「端口占用」页的外部进程严格只读。没有端口信息不代表没有服务，TCP 监听也不等于连接、鉴权和服务健康检查。
- 工作区、项目记录、运行配置与工作区关联账号保存在本机私有文件 `~/Library/Application Support/DevEnv/project-records.json`（目录 `0700`、文件 `0600`，当前 `schemaVersion = 11`，自动无损迁移 `v1`–`v10` 并拒绝更高未知版本）；会话状态、终端输出和退出码只存在于当前 App 进程，重新打开 App 后不会自动恢复执行。

## 从源码运行与架构文档

需要 macOS 15 或更高版本、支持 Swift 6 的 Xcode，以及首次解析 SwiftTerm 依赖时的 GitHub 网络访问。

```bash
git clone https://github.com/my-hosted/DevEnv.git
cd DevEnv
git switch develop
open DevEnv.xcodeproj
```

在 Xcode 中等待 Swift Package Manager 解析依赖，选择 `DevEnv` scheme 和 `My Mac`，然后运行。源码构建使用本地开发签名，并同步构建内置原生 `arm64` `devenv` CLI。运行完整 XCTest 测试套件可使用 `xcodebuild`：

```bash
xcodebuild test -project DevEnv.xcodeproj -scheme DevEnv -destination 'platform=macOS'
```

项目使用 Swift 6、SwiftUI、AppKit、Swift Concurrency、Combine 和 SwiftTerm 1.11.2，通过 macOS Process、PTY、Darwin process API 与轻量 `/usr/sbin/lsof` 端口采集管理本地服务，使用本机 Application Support 保存数据。

领域术语与核心设计决策见 [CONTEXT.md](CONTEXT.md) 和 [ADR 目录](docs/adr/)，重点包括：

- [ADR-0020：聚焦本地常驻开发服务托管核心定位](docs/adr/0020-focus-on-local-service-hosting.md)
- [ADR-0019：工作区多关联账号与最小暴露查询](docs/adr/0019-associate-accounts-with-workspaces.md)
- [ADR-0018：暴露受限本地控制服务并同步安装 AI Agent SKILL](docs/adr/0018-expose-local-control-api-and-sync-agent-skill.md)
- [ADR-0016：运行命令前的项目级环境变量注入](docs/adr/0016-inject-project-environment-before-run-commands.md)
- [ADR-0015：持续交互终端](docs/adr/0015-support-persistent-interactive-run-terminals.md)
- [ADR-0014：工作区与独立运行配置](docs/adr/0014-organize-independent-runs-in-workspaces.md)
- [ADR-0001：为何不启用 App Sandbox](docs/adr/0001-run-without-app-sandbox.md)

## 参与项目与 License

Bug、功能需求和设计讨论请提交到 [GitHub Issues](https://github.com/my-hosted/DevEnv/issues)，代码变更可通过 [Pull Requests](https://github.com/my-hosted/DevEnv/pulls) 提交。版本历史和后续计划以 Git 提交与 GitHub Issues 为准，构建与发布流程见 [发版流程](docs/releasing.md)。

README 截图统一保存在 `docs/images/readme/`；新增或更新界面截图时请确保与现行侧边栏及工作区界面一致，并隐去私人路径与敏感信息。

本项目采用 [MIT License](LICENSE)，Copyright (c) 2026 西瓜树。第三方依赖和 Logo 仍遵循各自的许可证及品牌使用条款。
