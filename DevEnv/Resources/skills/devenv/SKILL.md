---
name: devenv
description: Manage long-running local development services through DevEnv on macOS. Use ONLY for persistent dev servers, frontends, backends, APIs, workers, watchers, or long-running project services (长期常驻的本地开发服务、启动/重启/等待就绪/检查服务运行状态、查看与过滤服务日志、分配本地端口、管理工作区/项目/常驻运行配置、查询工作区关联账号并在未登录时自动登录). Do NOT use DevEnv for one-shot commands, ephemeral tests, probes, health checks, diagnostics, builds, migrations, or `docker run --rm` short-lived jobs — run those directly in a normal foreground shell instead.
---

# DevEnv 本地服务管理

本机所有**长期常驻的本地开发服务**统一由 **DevEnv** 托管。不要直接用 `nohup`、后台 `&` 或散落终端私自启动长期运行的本地服务；统一通过 `devenv` CLI 查询、创建、启停、等待就绪并查看终端日志。

## 0. 定位边界与三端分工（必须遵守）

**DevEnv 只用于托管长期常驻的本地开发服务（dev server、前端、后端 API、worker、watcher、需持续监听的本地容器），绝不用于运行一次性配置或短生命周期任务。**

### 三端分工
- **CLI / AI Skill（你的主入口）**：面向 AI 自动化与脚本的**默认静默后台控制面**。`start` / `restart` 默认在后台静默运行，**绝不抢占用户窗口焦点**；仅在用户明确要求查看终端/打开网页，或需要人工接管（如手工登录、交互排查）时，才显式调用 `devenv focus` 或 `devenv open`。
- **GUI 主窗口（面向用户看终端）**：聚焦查看活跃终端——左侧为可 `⌘\` 折叠的跨工作区终端树，右侧为四态终端舞台（单屏 / 双屏 / 导播台 / 网格，支持 `⌘+`/`⌘-`/`⌘0` 字体缩放、`⌘F` 搜日志、`⌘K` 清屏、`⌘I` 配置详情抽屉、`🔑` 账号速查）。左侧栏底部保留「全部运行中」常驻快捷条与单行紧凑管理图标栏（`运行配置 / 项目 / 关联账号 / 端口占用` + `设置`；折叠侧栏时管理页顶栏标题自动变为分组下拉切换器）。「运行配置」页已移除内嵌终端，右侧直出配置详情与「前往终端查看」主按钮。
- **Menu Bar 菜单栏（面向用户一键操作）**：左键弹出跨工作区一键操作面板（支持启/停/重启/开网页/跳终端、确证端口胶囊、工作区账号速查，以及 `≤5` 静默 / `>5` 内联确认批量启动）；右键弹出精简原生菜单。

### 禁止场景与防滥建红线
- **严禁为以下一次性命令创建或运行 DevEnv 配置**，请直接在普通前台终端/命令工具中执行：
  - 一次性测试与校验：`pytest`、`vitest run`、`jest`、`go test`、`cargo test`、`npm/pnpm/yarn/bun test`、E2E 单次脚本；
  - 一次性探测、健康检查、诊断与读取：`health`、`probe`、`diagnostics`、`curl`、一次性 `docker run --rm` 探测/读取容器、一次性数据库迁移或脚本；
  - 一次性构建/打包/安装命令：`build`、`lint`、`install`、`generate`。
- **严禁给 `--name` 拼接随机哈希、UUID、时间戳或批次号**（如 `service-probe-fe253f2038`、`app-1733708000`）。控制面在 `config create` 与 `config update` 时均会直接拒绝带随机后缀的名称（`ephemeral_configuration_rejected`），且单工作区通过 CLI 最多允许保存 30 个运行配置（超限返回 `config_limit_exceeded`）。
- **必须复用已有配置**：同一服务只需微调启动命令、端口、工作目录或项目关联时，使用 `devenv config update` 更新原配置，不要重复 `config create` 新建一堆配置；暂不使用某配置时可用 `devenv config disable` 可逆停用（CLI 严禁删除任何持久化记录，彻底删除请在 DevEnv 主窗口「运行配置」页操作）。

## 1. 调用 CLI（含路径回退）

- 优先直接执行 `devenv ...`。
- 若当前 Shell 的 `PATH` 未包含 `devenv`，按顺序回退使用绝对路径：
  1. `/Applications/DevEnv.app/Contents/Helpers/devenv ...`
  2. `~/Applications/DevEnv.app/Contents/Helpers/devenv ...`
- 所有查询和变更命令支持 `--json` 与 `--flag=value` 写法，**优先加 `--json`** 获取结构化结果；任意子命令追加 `--help` 可查看详细参数。
- 若 DevEnv 当前未运行，CLI 会自动在后台静默拉起 `DevEnv.app`（不抢占焦点）并等待控制服务就绪；若报错提示本地控制服务未开启，请告知用户在 DevEnv「设置 → AI 技能与本地控制」中开启。

## 2. 标准工作流（先查、再启、原生等就绪、缺失才建）

### 第一步：检查是否已有配置及是否已运行

```bash
# 按项目目录查询（推荐加 --compact 过滤无关工作区噪音）
devenv status --project-path "<项目根目录绝对路径>" --compact --json
# 仅查看运行中 / 就绪 / 失败态配置
devenv status --state running,ready,failed --compact --json
# 或查看全部工作区与配置（--project 仍作为 --project-path 的兼容别名保留）
devenv list --json
```

判断规则（严格区分会话状态与扩展字段）：
- `sessionState == "running"` 且监听端口/日志正常：**服务已在运行，直接复用**，不要重复启动。
- `sessionState == "ready"`（终端就绪）：仅表示交互 Shell 空闲，**不代表服务正在运行**，需执行启动。
- `sessionState == "inactive" / "stopped" / "exited" / "launchFailed" / "stopFailed" / "restartFailed"`：服务未运行或异常。
- 关联网页：优先读取 `data.status.configurations[].webURL`（原始配置值；纯文本输出中显示为 `网页: ...`）；未设置关联网页时该 JSON 字段会省略，此时结合 `listeners` 与 `logs` 判断实际访问地址。
- 新增可选字段：`projects[].gitBranch`（当前分支或 `detached@<sha>`）、`configurations[].hasInvalidProjectAssociation`（关联失效标记）、`configurations[].autoOpenWebDelaySeconds`、`configurations[].effectiveEnvironmentInjection`（生效的项目级环境注入）。
- 关联账号摘要：`data.status.workspaces[].accounts` 返回各工作区的脱敏账号列表（含 `id`、`label`、`username`、`loginURL`、`note`、`isDefault`、`hasPassword`，**绝不含明文密码**；按工作区统一管理，可供该工作区下多个前后端服务共用）。仅在页面未登录且确实需要执行登录时，再按第 5 节按需提取明文凭证。

### 第二步：已有配置但未运行 → 原生等待就绪与日志排查

所有单配置运行命令均支持 `<config-id>`，或通过 `--workspace` / `--project-path` / `--project-id` + `--name` 精确消歧定位（多命中 fail-closed 返回 `ambiguous_configuration`）：

```bash
# 启动并原生等待端口监听或启动日志就绪（上限 60s，遇退出/失败立即早退）
devenv start <target> --wait 30 --wait-port --json
devenv start --workspace "<ws>" --name "API Dev" --wait 30 --wait-port 8080 --wait-log "listening on" --json

# 单独等待已启动服务就绪（与 start/restart 复用同一等待引擎）
devenv wait <target> --wait 30 --wait-port 8080 --json

# 查看本次执行日志（隔离上次运行历史，支持正则 --grep）
devenv logs <target> --since-current-run --tail 80 --json
devenv logs <target> --since-current-run --grep "ERROR|listening" --tail 50 --json
```

常用运维操作：
- 重启并等待就绪：`devenv restart <target> --wait 30 --wait-port --json`
- 停止并真实等待退出（发送 Ctrl+C，保留终端）：`devenv stop <target> --wait 10 --json`
- 清屏：`devenv clear <target> --json`
- 关闭终端会话（默认仅允许非运行态 `ready`/`stopped`/`exited`/失败态；运行中须先 `stop` 或显式 `--force` 仅结束 DevEnv 托管会话，绝不碰外部进程）：`devenv close <target> [--force] --json`
- 工作区批量启停（超过 5 个待操作配置须显式加 `--yes`，逐项返回 `results` 数组）：
  - `devenv start --workspace "<ws-id|name>" [--yes] --json`
  - `devenv stop --workspace "<ws-id|name>" [--yes] --wait 10 --json`
- **显式切前台 / 打开网页（仅用户要求或需人工接管时调用）**：
  - `devenv focus <target> [--inspector] --json`：激活 DevEnv 主窗口并聚焦该终端（保留用户当前分屏/导播台布局）。
  - `devenv open <target> --json`：用默认浏览器打开该配置的 `webURL`。
  - **严格约束**：日常后台启动、重启、查状态、读日志时**不要**调用 `focus` 或 `open`，避免打断用户工作。

### 第三步：尚无配置 → 组织工作区、项目与运行配置

1. **复用优先**：先用 `devenv list --json` / `devenv project list --json` 按项目根目录查找是否已有对应的 `Project Record` 或所属产品的 `Workspace`。
   - 已有项目或同产品工作区：复用该 `workspaceID`（同一产品的前端、后端、辅助服务归入同一工作区）。
   - 无对应工作区：按项目/产品名新建工作区：
     ```bash
     devenv workspace create --name "<产品或项目名>" --json
     ```
2. **添加并关联 Project Record**（便于 `--project-path` 匹配与复用项目级环境变量注入）：
   ```bash
   devenv project add --workspace <ws-id> --path "<项目根目录绝对路径>" --json
   ```
   若项目需要统一前置开发环境变量（如 `source .env.development`），设置项目级注入：
   ```bash
   devenv project env --project-id <project-id> --command "source .env.development" --json
   ```
3. **安排无冲突端口**（见第 4 节）后，**仅为长期常驻服务创建稳定命名的运行配置并可选 `--start` 一步启动**：
   ```bash
   devenv config create \
     --workspace <ws-id> \
     --project-id <project-id> \
     --name "<清晰稳定的服务名，如 Web Dev / API Dev>" \
     --command "<开发环境常驻启动命令>" \
     --cwd "<工作目录>" \
     --web-url "http://localhost:<PORT>" \
     --start --wait 30 --wait-port \
     --json
   ```
   - 复用提示：当 `project add` / `config create` 命中复用且传入参数与现值不一致时，响应会附带 `warnings`/`hints`（不覆盖现值）。
   - 修改配置：使用 `devenv config update --id <config-id>` 原地更新（支持 `--name`、`--command`、`--cwd`、`--web-url` / `--clear-web-url`、`--auto-open` / `--no-auto-open`、`--auto-open-delay <0-60>`、`--project-id <id>` / `--project-path <path>` / `--clear-project`）。
   - 跨工作区迁移与停用：`workspace rename`、`project rename`、`project move --to-workspace <ws>`、`config move --to-workspace <ws>`、`config disable` / `config enable`。

## 3. 默认运行开发环境（强制约束）

- **除非用户明确指定** staging、production、preview 或其他环境，否则一律运行**开发环境**：
  - 优先选用开发启动入口（如 `npm/pnpm/yarn/bun run dev`、热重载/watch 模式命令、`uvicorn --reload`、`go run`、`cargo run` 等）。
  - 环境变量优先开发环境（如 `.env.development` / `.env.local`、`NODE_ENV=development`、`APP_ENV=dev` 等）。
  - 严禁未经用户要求修改生产配置文件或以生产模式启动本地开发服务。

## 4. 双源端口检查与安全分配

创建新服务或排查端口冲突前，必须做**双源查重**（本机实时 TCP 监听 + DevEnv 全部已保存配置已声明的端口）：

```bash
# 查看所有已占用端口（实时监听仅对活动会话确证归属 + 已保存配置）
devenv ports --json

# 基于项目默认开发端口推荐空闲端口
devenv port find --prefer <项目默认端口> --json
```

冲突处理规则：
- 若项目默认开发端口未被占用，优先沿用默认端口。
- 若存在冲突，使用 `port find` 返回的 `data.portRecommendation.recommendedPort` 推荐空闲端口，在启动命令参数或环境变量中显式指定该端口，并同步写入 `--web-url`。
- **绝不强杀非 DevEnv 托管的外部进程**：当 `data.portRecommendation.preferredPortConflict.hasExternalProcess == true`（或 `preferredPortConflict.liveListeners[].ownedByConfigurationID` 为空，表示端口被外部进程占用）时，禁止 `kill` 外部进程；直接改用 `recommendedPort` 并在最终回复中明确告知用户原端口冲突信息与实际分配的新端口。

## 5. 未登录时查询工作区关联账号并自行登录

关联账号统一挂在**工作区（Workspace）**下供同工作区多个服务共用。当访问本地服务页面发现处于未登录状态或需要切换测试角色时，按以下最小暴露流程获取账号并完成登录：

1. **先看脱敏摘要选账号**：先从 `devenv status` / `devenv list --json` 的 `data.status.workspaces[].accounts`（或显式指定定位条件的 `devenv accounts ... --json`）确认目标工作区可用账号与角色标签：
   - 用户明确指定了角色或账号：按 `label` 或 `username` 匹配；
   - 用户未指定角色：优先选用 `isDefault == true` 的默认账号（对应 `data.accounts.defaultAccountID`），若未设默认则选用第 1 条。
2. **仅在真正需要登录时显式定位并取密**（必须显式指定 `--workspace`、`--project-path`/`--project`、`--project-id` 或 `--config` 之一，绝不隐式依赖当前选中工作区；同路径跨多工作区时显式加 `--workspace`）：
   ```bash
   # 查询工作区关联账号（脱敏，不含明文密码；支持 --workspace / --project / --project-path / --project-id / --config）
   devenv accounts --workspace "<workspace-id 或名称>" --json
   devenv accounts --project "<项目根目录绝对路径>" --json
   devenv accounts --project-id "<project-id>" --json
   devenv accounts --config "<config-id>" --json

   # 按需显式读取单个账号明文凭证（推荐加 --account 缩小范围）
   devenv accounts --workspace "<workspace-id 或名称>" --account "<account-id 或 label>" --reveal --json
   devenv accounts --config "<config-id>" --account "<account-id 或 label>" --reveal --json
   ```
3. **执行登录**：优先打开账号自带的 `loginURL`，未设置时使用对应运行配置的 `webURL` 或实际监听地址；结合 `username`、`password`（允许为空，如免密或固定验证码）及 `note` 中的登录说明（如固定短信验证码、租户码、Tab 切换提示）完成登录。
4. **权限与安全约束**：
   - 若返回 `credentials_disabled`，说明用户在 DevEnv「设置 → AI 技能与本地控制」中关闭了「允许 AI 读取工作区账号凭证」，请如实提示用户手动开启或由用户自行登录。
   - 仅在需要登录时调用 `--reveal`，不要在日常状态巡检中盲目取密；传入空白定位参数或空白 `--account` 会被 fail-closed 拒绝。
   - **严禁**将明文密码回显到对用户的回复、终端日志、测试报告、提交信息或截图中；如需确认使用的身份，仅汇报角色标签或账号名。
   - 账号的新增、编辑与删除均在 DevEnv 主窗口左侧栏底部「关联账号」管理页维护，CLI 严格保持只读查询。

## 6. 常用命令速查

| 目的 | 命令 |
|---|---|
| 连通性检查 / 版本 | `devenv ping --json` / `devenv version --json` |
| 查看状态（支持状态筛选与精简） | `devenv status [config-id] [--workspace <id\|name>] [--project-path <dir>] [--project-id <id>] [--state running,ready,failed] [--compact] --json` |
| 列出工作区/项目/配置 | `devenv list [--workspace <id\|name>] [--project-path <dir>] [--running] --json` |
| 工作区管理 | `devenv workspace list\|create\|rename ... --json` |
| 项目管理 | `devenv project list\|add\|rename\|move\|env ... --json` |
| 创建运行配置（可选一步启动） | `devenv config create --name <n> --command <cmd> [--workspace <ws>] [--project-id <id>\|--project-path <dir>] [--cwd <dir>] [--web-url <url>] [--start --wait 30 --wait-port] --json` |
| 更新 / 移动 / 启停用配置 | `devenv config update\|move\|disable\|enable <target> ... --json` |
| 查询工作区关联账号（只读） | `devenv accounts (--workspace <id\|name> \| --project-path <dir> \| --project-id <id> \| --config <id>) [--account <id\|label>] [--reveal] [--json]` |
| 启动 / 重启 / 等待就绪 | `devenv start\|restart\|wait <target> [--wait <0-60>] [--wait-port [port]] [--wait-log <regex>] --json` |
| 停止 / 关闭会话 / 清屏 | `devenv stop <target> [--wait <0-60>] --json` / `devenv close <target> [--force] --json` / `devenv clear <target> --json` |
| 工作区批量启停（`>5` 须 `--yes`） | `devenv start\|stop --workspace <id\|name> [--yes] [--wait <0-60>] --json` |
| 显式聚焦终端 / 打开关联网页 | `devenv focus <target> [--inspector] --json` / `devenv open <target> --json`（仅用户要求或需人工接管时） |
| 读取与过滤日志 | `devenv logs <target> [--tail <lines>] [--grep <regex>] [--since-current-run] --json` |
| 双源端口查看与推荐 | `devenv ports --json` / `devenv port find [--prefer <port>] --json` |
| 管理本 SKILL 同步 | `devenv skill status\|install\|uninstall [--force] --json` |

## 7. 常见错误码自愈指引

| 错误码 (`error.code`) | 含义与自愈动作 |
|---|---|
| `ambiguous_workspace` / `ambiguous_project` / `ambiguous_configuration` | 名称或路径匹配多条记录（fail-closed）；先查 `devenv list --json` 获取精确 ID，改传 `--workspace <id>` / `--project-id <id>` / `<config-id>` 消歧。 |
| `run_rejected` | 按 `error.reason` 自愈：`configuration_disabled` → 先 `devenv config enable`；`session_busy` → 改用 `devenv restart` 或先 `devenv stop --wait`；`project_association_invalid` → 用 `devenv config update --project-id <id>` 重绑或 `--clear-project` 解除；`project_unavailable` → 核对项目目录是否存在。 |
| `configuration_session_live` | 禁用配置前存在活动会话；先 `devenv stop <target> --wait 10` 并 `devenv close <target>`，再执行 `devenv config disable`。 |
| `session_running` | `devenv close` 默认保护运行中会话；先 `devenv stop <target> --wait 10`，或确认后执行 `devenv close <target> --force`（仅关闭 DevEnv 托管会话）。 |
| `confirmation_required` | 批量启停超过 5 个服务触发安全阈值；向用户确认范围后追加 `--yes` 执行。 |
| `wait_timeout` / `wait_failed` | 等待超时或服务提前退出/失败；立即执行 `devenv logs <target> --since-current-run --tail 80 --json` 定位原因。 |
| `web_url_not_configured` | `devenv open` 目标未配置 `webURL`；先 `devenv config update --id <id> --web-url "http://localhost:<PORT>"`。 |
| `credentials_disabled` | 用户在「设置 → AI 技能与本地控制」关闭了凭证读取；如实告知用户手动开启或由用户自行登录。 |
| `ephemeral_configuration_rejected` / `config_limit_exceeded` | 触发防滥建护栏；一次性命令改回前台终端运行，已有服务改用 `devenv config update` 复用。 |

## 8. 权限与安全边界

- 控制接口仅通过当前用户私有 Unix Socket（`0600` + `getpeereid` 同用户校验）提供服务，**严禁开放任何删除工作区、项目或运行配置等破坏性操作**，亦不开放通过 CLI 增删改关联账号；如需清理无用配置请提示用户在 DevEnv 主窗口「运行配置」页使用「多选」批量删除。
- 启动服务后务必通过 `--wait-port` / `--wait-log` 或检查 `devenv logs --since-current-run` 与 `devenv status` 中的 `listeners`，确认服务真正就绪后再告知用户访问地址；若配置已设置 `data.status.configurations[].webURL`，优先汇报该关联网页，未配置时结合 `listeners` 与日志给出实际访问地址。
