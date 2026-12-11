---
name: devenv
description: Manage long-running local development services through DevEnv on macOS. Use ONLY for persistent dev servers, frontends, backends, APIs, workers, watchers, or long-running project services (长期常驻的本地开发服务、启动/重启/检查服务运行状态、查看服务日志、分配本地端口、创建工作区或常驻运行配置、查询工作区关联账号并在未登录时自动登录). Do NOT use DevEnv for one-shot commands, ephemeral tests, probes, health checks, diagnostics, builds, migrations, or `docker run --rm` short-lived jobs — run those directly in a normal foreground shell instead.
---

# DevEnv 本地服务管理

本机所有**长期常驻的本地开发服务**统一由 **DevEnv** 托管。不要直接用 `nohup`、后台 `&` 或散落终端私自启动长期运行的本地服务；统一通过 `devenv` CLI 查询、创建、启停并查看终端日志。

## 0. 定位与禁止场景（必须遵守）

**DevEnv 只用于托管长期常驻的本地开发服务（dev server、前端、后端 API、worker、watcher、需持续监听的本地容器），绝不用于运行一次性配置或短生命周期任务。**

- **严禁为以下一次性命令创建或运行 DevEnv 配置**，请直接在普通前台终端/命令工具中执行：
  - 一次性测试与校验：`pytest`、`vitest run`、`jest`、`go test`、`cargo test`、`npm/pnpm/yarn/bun test`、E2E 单次脚本；
  - 一次性探测、健康检查、诊断与读取：`health`、`probe`、`diagnostics`、`curl`、一次性 `docker run --rm` 探测/读取容器、一次性数据库迁移或脚本；
  - 一次性构建/打包/安装命令：`build`、`lint`、`install`、`generate`。
- **严禁给 `--name` 拼接随机哈希、UUID、时间戳或批次号**（如 `service-probe-fe253f2038`、`app-1733708000`）。控制面会直接拒绝带随机后缀的名称（`ephemeral_configuration_rejected`），且单工作区通过 CLI 最多允许保存 30 个运行配置（超限返回 `config_limit_exceeded`）。
- **必须复用已有配置**：同一服务只需微调启动命令、端口或工作目录时，使用 `devenv config update --id <config-id>` 更新原配置，不要重复 `config create` 新建一堆配置。

## 1. 调用 CLI（含路径回退）

- 优先直接执行 `devenv ...`。
- 若当前 Shell 的 `PATH` 未包含 `devenv`，回退使用绝对路径：
  `/Applications/DevEnv.app/Contents/Helpers/devenv ...`
- 所有查询和变更命令支持 `--json`，**优先加 `--json`** 获取结构化结果。
- 若 DevEnv 当前未运行，CLI 会自动在后台静默拉起 `DevEnv.app`（不抢占焦点）并等待控制服务就绪；若报错提示本地控制服务未开启，请告知用户在 DevEnv「设置 → AI 技能与本地控制」中开启。

## 2. 标准工作流（先查、再启、缺失才建）

### 第一步：检查是否已有配置及是否已运行

```bash
devenv status --project "<项目根目录绝对路径>" --json
# 或查看全部工作区与配置
devenv list --json
```

判断规则（严格区分会话状态）：
- `sessionState == "running"` 且监听端口/日志正常：**服务已在运行，直接复用**，不要重复启动。
- `sessionState == "ready"`（终端就绪）：仅表示交互 Shell 空闲，**不代表服务正在运行**，需执行启动。
- `sessionState == "inactive" / "stopped" / "exited" / "launchFailed"`：服务未运行。
- 关联网页：优先读取 `data.status.configurations[].webURL`（原始配置值；纯文本输出中显示为 `网页: ...`）；未设置关联网页时该 JSON 字段会省略，此时结合 `listeners` 与 `logs` 判断实际访问地址。
- 关联账号摘要：`data.status.workspaces[].accounts` 返回各工作区的脱敏账号列表（含 `id`、`label`、`username`、`loginURL`、`note`、`isDefault`、`hasPassword`，**绝不含明文密码**；按工作区统一管理，可供该工作区下多个前后端服务共用）。仅在页面未登录且确实需要执行登录时，再按第 5 节按需提取明文凭证。

### 第二步：已有配置但未运行 → 直接启动并验证

```bash
devenv start <config-id> --wait 3 --json
devenv status <config-id> --json
devenv logs <config-id> --tail 80 --json
```

常用运维操作：
- 重启：`devenv restart <config-id> --wait 3 --json`
- 停止（发送 Ctrl+C，保留终端）：`devenv stop <config-id> --json`
- 查日志：`devenv logs <config-id> --tail 100 --json`

### 第三步：尚无配置 → 组织工作区、项目与运行配置

1. **复用优先**：先用 `devenv list --json` 按项目根目录（Git 根或目标目录）查找是否已有对应的 `Project Record` 或所属产品的 `Workspace`。
   - 已有项目或同产品工作区：复用该 `workspaceID`（同一产品的前端、后端、辅助服务归入同一工作区）。
   - 无对应工作区：按项目/产品名新建工作区：
     ```bash
     devenv workspace create --name "<产品或项目名>" --json
     ```
2. **添加并关联 Project Record**（便于 `--project` 路径匹配与复用项目级环境变量注入）：
   ```bash
   devenv project add --workspace <ws-id> --path "<项目根目录绝对路径>" --json
   ```
   若项目需要统一前置开发环境变量（如 `source .env.development`），设置项目级注入：
   ```bash
   devenv project env --project <project-id> --command "source .env.development" --json
   ```
3. **安排无冲突端口**（见第 4 节）后，**仅为长期常驻服务创建稳定命名的运行配置并启动**（严禁为一次性命令创建配置，严禁在 `--name` 中拼接随机后缀/UUID/时间戳）：
   ```bash
   devenv config create \
     --workspace <ws-id> \
     --project <project-id> \
     --name "<清晰稳定的服务名，如 Web Dev / API Dev>" \
     --command "<开发环境常驻启动命令>" \
     --cwd "<工作目录>" \
     --web-url "http://localhost:<PORT>" \
     --json
   devenv start <config-id> --wait 3 --json
   ```
   若同服务配置已存在但需要修改命令/端口/工作目录，使用 `devenv config update --id <config-id> ...` 原地更新，不要另建新配置。

## 3. 默认运行开发环境（强制约束）

- **除非用户明确指定** staging、production、preview 或其他环境，否则一律运行**开发环境**：
  - 优先选用开发启动入口（如 `npm/pnpm/yarn/bun run dev`、热重载/watch 模式命令、`uvicorn --reload`、`go run`、`cargo run` 等）。
  - 环境变量优先开发环境（如 `.env.development` / `.env.local`、`NODE_ENV=development`、`APP_ENV=dev` 等）。
  - 严禁未经用户要求修改生产配置文件或以生产模式启动本地开发服务。

## 4. 双源端口检查与安全分配

创建新服务或排查端口冲突前，必须做**双源查重**（本机实时 TCP 监听 + DevEnv 全部已保存配置已声明的端口）：

```bash
# 查看所有已占用端口（实时监听 + 已保存配置）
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
2. **仅在真正需要登录时显式定位并取密**（必须显式指定 `--workspace`、`--project` 或 `--config` 之一，绝不隐式依赖当前选中工作区；同路径跨多工作区时显式加 `--workspace`）：
   ```bash
   # 查询工作区关联账号（脱敏，不含明文密码；支持 --workspace / --project / --config）
   devenv accounts --workspace "<workspace-id 或名称>" --json
   devenv accounts --project "<项目根目录绝对路径>" --json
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
   - 账号的新增、编辑与删除均在 DevEnv 应用界面「工作区 → 关联账号」Tab 维护，CLI 仅开放只读查询。

## 6. 常用命令速查

| 目的 | 命令 |
|---|---|
| 连通性检查 | `devenv ping --json` |
| 查看全局/单配置状态 | `devenv status [config-id] [--workspace <id\|name>] [--project <path>] --json` |
| 列出工作区/项目/配置 | `devenv list [--workspace <id\|name>] [--project <path>] [--running] --json` |
| 创建工作区（同名复用） | `devenv workspace create --name <name> --json` |
| 添加项目记录（同路径复用） | `devenv project add --path <dir> [--workspace <id\|name>] [--title <t>] [--env-injection <cmd>] --json` |
| 设置项目环境变量注入 | `devenv project env --project <id> (--command <cmd> \| --clear) --json` |
| 创建运行配置（同名复用） | `devenv config create --name <name> --command <cmd> [--workspace <id\|name>] [--project <id>] [--cwd <dir>] [--web-url <url>] --json` |
| 更新运行配置 | `devenv config update --id <config-id> [--name <n>] [--command <cmd>] [--cwd <dir>] [--web-url <url>] --json` |
| 查询工作区关联账号（脱敏 / 显式取密） | `devenv accounts (--workspace <id\|name> \| --project <path> \| --config <id>) [--account <id\|label>] [--reveal] [--json]` |
| 启动 / 停止 / 重启 | `devenv start\|stop\|restart <config-id> [--wait <sec>] --json` |
| 读取最近终端日志 | `devenv logs <config-id> [--tail <lines>] --json` |
| 查看双源端口 / 推荐端口 | `devenv ports --json` / `devenv port find [--prefer <port>] --json` |
| 管理本 SKILL 同步 | `devenv skill status\|install\|uninstall [--force] --json` |

## 7. 权限与边界

- 控制接口仅通过当前用户私有 Unix Socket（`0600`）提供服务，且**不提供删除工作区、项目或运行配置等破坏性操作**，亦不开放通过 CLI 增删改关联账号；如需清理无用配置请提示用户在 DevEnv 运行页使用「多选」批量删除。
- 控制面对 `devenv config create` 实施防滥建护栏：新建配置时硬拒绝带随机十六进制/UUID/时间戳后缀的名称，单工作区通过 CLI 最多保存 30 个配置（命中已有配置复用不受影响）；命中疑似一次性命令特征时返回提醒。
- 启动服务后务必检查 `devenv logs` 与 `devenv status` 中的 `listeners`，确认服务真正就绪后再告知用户访问地址；若配置已设置 `data.status.configurations[].webURL`，优先汇报该关联网页，未配置时结合 `listeners` 与日志给出实际访问地址。
