---
status: accepted
---

# 为工作区增加多关联账号并支持本地控制面按需查询登录

> **演进注记**：`project-records.json` schema 已由 [ADR-0020](0020-focus-on-local-service-hosting.md) 从 `10` 演进至 `11`（`v1`–`v10` 及早期 v10 配置级账号仍无损自动迁移至所属工作区，控制面 `ping` 返回 `schemaVersion = 11`）；工作区关联账号模型、私有权限存储与最小暴露只读查询契约继续有效。

开发与测试本地服务时，同一个产品或项目组通常包含前端、管理后台、API 服务等多个运行配置，它们共用同一套测试角色账号（例如管理员、普通用户、商家端，或带固定短信验证码/租户码的测试账号）。AI Agent 在帮助开发或验证页面时，若浏览器处于未登录状态，此前无法从 DevEnv 获悉该工作区对应的测试账号，往往只能中断流程向用户反复索要；而将账号分散挂在单条运行配置上则会导致前后端重复维护、查账号时必须记住挂在哪个配置下。

本决定在 [ADR-0014](0014-organize-independent-runs-in-workspaces.md) 与 [ADR-0018](0018-expose-local-control-api-and-sync-agent-skill.md) 的基础上，将多关联账号（Associated Account）统一归属到 **Workspace（工作区）** 维度管理，并在安全边界内向本地控制面与内置 `devenv` SKILL 暴露最小必要的只读查询路径。

## 已确认的决定

- **实体模型与默认选取规则**：关联账号隶属于 `Workspace` 的有序列表（`Workspace.accounts: [WorkspaceAccount]`），单条记录包含 `id`、`label`（可选角色/标签）、`username`（必填）、`password`（可选，保留原样不裁剪首尾空格，兼容免密或固定验证码场景）、`loginURL`（可选专属登录页）、`note`（可选，记录固定验证码、租户码等登录说明）和 `isDefault`（单个工作区内最多 1 条为默认）。未指定角色时优先选用默认账号，否则回退第 1 条。账号供同工作区所有服务共用，不参与 Shell 命令执行，也不注入进程环境变量。
- **持久化存储与文件权限（为何不采用 Keychain）**：DevEnv 当前以非沙盒、ad-hoc 签名（`CODE_SIGN_IDENTITY = "-"`，无 Apple Developer 证书及 Keychain Entitlement）分发：macOS Data Protection Keychain 不可用，而 Legacy Login Keychain 将 ACL 绑定到二进制 CDHash，每次重编或版本升级都会弹出系统授权框，阻塞 AI 通过 `--background` 静默拉起查询。因此将关联账号元数据与密码统一随 `project-records.json` 原子持久化，同时将 `~/Library/Application Support/DevEnv/` 目录收紧为 `0700`，并将 `project-records.json`（以 `O_CREAT | O_EXCL | O_CLOEXEC` + `0600` 临时文件原子替换写入，无 `0644` 窗口期）及备份文件（`lstat` + `S_IFREG` + `getuid()` 校验）均收紧为 `0600`。
- **Schema 升级（v9 → v10）与平滑迁移**：沿用 [ADR-0016](0016-inject-project-environment-before-run-commands.md) 的降级保护契约，`project-records.json` 的 `schemaVersion` 由 9 升级至 10；v1~v9 旧文档无缝读取为 `workspaces[].accounts = []` 并自动迁移落盘，旧版 DevEnv（v9 及以前）按既定契约拒绝加载 v10，避免降级打开后保存时静默丢失关联账号。同时兼容解码早期未发布 v10 草稿中的 `runConfigurations[].accounts`：加载时无损提升合并至所属工作区的 `workspaces[].accounts`（去重 ID、按顺序保留唯一默认项、`loginURL` 保持原值），并立即原子回写落盘以移除配置级旧字段。
- **控制面与 CLI 最小暴露原则（只读 + 强制显式定位 + 显式 `--reveal`）**：
  - `status`、`list` 等通用查询接口仅在 `workspaces[]` 返回脱敏账号摘要（含 `id`、`label`、`username`、`loginURL`、`note`、`isDefault`、`hasPassword`，结构上不含明文 `password`），`configurations[]` 不再携带 `accounts`。
  - 提供只读动作 `workspace.accounts` 及 CLI 子命令 `devenv accounts (<workspace-id|name> | --workspace <id|name> | --project <path> | --config <config-id>) [--account <id|label>] [--reveal] [--json]`：
    - **强制显式定位（fail-closed）**：必须显式指定至少一个定位条件（工作区 ID/名称、项目路径或运行配置 ID），绝不隐式读取“当前选中工作区”，杜绝用户在 App 切换工作区导致后台 AI 跨工作区串号取错凭证；参数空白、多个定位条件冲突、或 `--project` 同路径命中多个工作区时一律 fail-closed 拒绝。
    - 显式传入空白 `--account` 时同样在 CLI 与服务端双层 fail-closed 拒绝，严禁回退返回全部账号明文密码。
    - 默认仍返回脱敏结果，仅显式传入 `--reveal` 时返回明文密码；本期不开放 CLI/控制面增删改账号接口，避免密码经 CLI 参数残留在 Shell 历史或进程列表。
- **设置页独立开关**：在「设置 → AI 技能与本地控制」提供独立开关「允许 AI 读取工作区账号凭证」（默认开启，沿用 `DevEnv.localControlAllowAccountCredentials`，随「启用本地控制服务」总开关生效）。关闭后拒绝 `--reveal` 请求并返回明确错误（`credentials_disabled`），但仍保留 `status`/`list` 与不带 `--reveal` 的脱敏摘要查询。
- **App UI 与工作区生命周期**：
  - 在工作区顶部 `workspaceTabs` 中新增第 3 个同级 Tab「关联账号 (K)」（与「运行配置」「项目」并列），并在「工作区设置」菜单提供快捷直达入口；页内支持多账号列表浏览、默认 `••••••••` 掩码、单条密码显隐切换（切换工作区/切 Tab/离开页面自动复位）、一键复制账号/密码、新增/编辑/删除与设默认。
  - 运行配置编辑弹窗与右侧「详情」Tab 保持洁净，不再包含配置级账号维护；跨工作区移动项目/运行配置不迁移原工作区账号；删除单个运行配置不影响工作区账号；删除工作区时随工作区一并删除关联账号，并在删除确认弹窗明确展示将被删除的关联账号数量，同时在 `ProjectRunDeletionIntent` 校验确认前后账号集合未发生并发变更。

## 对现有模型与安全边界的影响

- `ProjectRecordDocument.currentSchemaVersion` 为 `10`，`ping` 接口返回 `schemaVersion = 10`。
- 内置 `DevEnv/Resources/skills/devenv/SKILL.md` 更新为工作区级账号发现（`data.status.workspaces[].accounts`）与显式定位按需取密工作流，并明确约束 AI 不得在无需登录时调用 `--reveal`，不得将明文密码输出到用户回复、日志、提交信息或截图中。
- 仍须注意 `project-records.json` 虽已限定为当前用户私有 `0600`，但明文存储开发测试账号密码；若未来 DevEnv 引入正式 Apple Developer ID 签名与 Keychain Entitlement，可将密码层平滑迁移至系统 Data Protection Keychain。
