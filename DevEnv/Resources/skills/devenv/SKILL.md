---
name: devenv
description: Manage local development services through DevEnv on macOS. Use whenever starting, checking, restarting, stopping, inspecting logs, or allocating ports for any local dev server, frontend, backend, API, worker, or project service (本地开发服务、启动/重启/检查服务运行状态、查看服务日志、分配本地端口、创建工作区或运行配置). All local development services should be managed by DevEnv instead of ad-hoc background shells.
---

# DevEnv 本地服务管理

本机所有开发任务运行的本地服务统一由 **DevEnv** 托管。不要直接用 `nohup`、后台 `&` 或散落终端私自启动长期运行的本地服务；统一通过 `devenv` CLI 查询、创建、启停并查看终端日志。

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
2. **添加并关联 Project Record**（便于复用项目需求检查与环境变量注入）：
   ```bash
   devenv project add --workspace <ws-id> --path "<项目根目录绝对路径>" --json
   ```
   若项目需要统一前置开发环境变量（如 `source .env.development`），设置项目级注入：
   ```bash
   devenv project env --project <project-id> --command "source .env.development" --json
   ```
3. **安排无冲突端口**（见第 4 节）后，**创建运行配置并启动**：
   ```bash
   devenv config create \
     --workspace <ws-id> \
     --project <project-id> \
     --name "<清晰服务名，如 Web Dev / API Dev>" \
     --command "<开发环境启动命令>" \
     --cwd "<工作目录>" \
     --web-url "http://localhost:<PORT>" \
     --json
   devenv start <config-id> --wait 3 --json
   ```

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

## 5. 常用命令速查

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
| 启动 / 停止 / 重启 | `devenv start\|stop\|restart <config-id> [--wait <sec>] --json` |
| 读取最近终端日志 | `devenv logs <config-id> [--tail <lines>] --json` |
| 查看双源端口 / 推荐端口 | `devenv ports --json` / `devenv port find [--prefer <port>] --json` |
| 管理本 SKILL 同步 | `devenv skill status\|install\|uninstall [--force] --json` |

## 6. 权限与边界

- 控制接口仅通过当前用户私有 Unix Socket（`0600`）提供服务，且**不提供删除工作区、项目或运行配置等破坏性操作**；如需删除请提示用户在 DevEnv 界面确认操作。
- 启动服务后务必检查 `devenv logs` 与 `devenv status` 中的 `listeners`，确认服务真正就绪后再告知用户访问地址；若配置已设置 `data.status.configurations[].webURL`，优先汇报该关联网页，未配置时结合 `listeners` 与日志给出实际访问地址。
