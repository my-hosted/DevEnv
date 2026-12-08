---
status: accepted
---

# 为运行配置增加多关联账号并支持本地控制面按需查询登录

开发与测试本地服务时，Web 应用通常需要特定角色账号登录（例如管理员、普通用户、商家端，或带固定短信验证码/租户码的测试账号）。AI Agent 在帮助开发或验证页面时，若浏览器处于未登录状态，此前无法从 DevEnv 获悉该服务对应的测试账号，往往只能中断流程向用户反复索要。

本决定在 [ADR-0014](0014-organize-independent-runs-in-workspaces.md) 与 [ADR-0018](0018-expose-local-control-api-and-sync-agent-skill.md) 的基础上，为 Run Configuration 增加多关联账号（Associated Account）能力，并在安全边界内向本地控制面与内置 `devenv` SKILL 暴露最小必要的只读查询路径。

## 已确认的决定

- **实体模型与默认选取规则**：关联账号隶属于 `ProjectRunConfiguration` 的有序列表，单条记录包含 `id`、`label`（可选角色/标签）、`username`（必填）、`password`（可选，保留原样不裁剪首尾空格，兼容免密或固定验证码场景）、`loginURL`（可选，留空回退配置的 `webURL`）、`note`（可选，记录固定验证码、租户码等登录说明）和 `isDefault`（单个配置内最多 1 条为默认）。未指定角色时优先选用默认账号，否则回退第 1 条。账号不参与 Shell 命令执行，也不注入进程环境变量。
- **持久化存储与文件权限（为何不采用 Keychain）**：DevEnv 当前以非沙盒、ad-hoc 签名（`CODE_SIGN_IDENTITY = "-"`，无 Apple Developer 证书及 Keychain Entitlement）分发：macOS Data Protection Keychain 不可用，而 Legacy Login Keychain 将 ACL 绑定到二进制 CDHash，每次重编或版本升级都会弹出系统授权框，阻塞 AI 通过 `--background` 静默拉起查询。因此将关联账号元数据与密码统一随 `project-records.json` 原子持久化，同时将 `~/Library/Application Support/DevEnv/` 目录收紧为 `0700`，并将 `project-records.json`（以 `0600` 临时文件原子替换写入，无 `0644` 窗口期）及备份文件均收紧为 `0600`。
- **Schema 升级（v9 → v10）**：沿用 [ADR-0016](0016-inject-project-environment-before-run-commands.md) 的降级保护契约，`project-records.json` 的 `schemaVersion` 由 9 升级至 10；v1~v9 旧文档无缝读取为 `accounts = []` 并自动迁移落盘，旧版 DevEnv 按既定契约拒绝加载 v10，避免降级打开后保存时静默丢失关联账号。
- **控制面与 CLI 最小暴露原则（只读 + 显式 `--reveal`）**：
  - `status`、`list` 等通用查询接口仅返回脱敏账号摘要（含 `id`、`label`、`username`、`loginURL`、`note`、`isDefault`、`hasPassword`，结构上不含明文 `password`），避免常规服务巡检将全部工作区的明文密码暴露到终端输出或 AI 对话上下文。
  - 新增只读动作 `config.accounts` 及 CLI 子命令 `devenv accounts <config-id> [--account <id|label>] [--reveal] [--json]`：默认仍返回脱敏结果，仅显式传入 `--reveal` 时返回明文密码。
  - 本期控制面与 CLI 仅开放只读查询，不开放账号新增/编辑/删除接口，避免密码经 CLI 参数残留在 Shell 历史或进程列表；账号维护统一在 DevEnv App UI 完成。
- **设置页独立开关**：在「设置 → AI 技能与本地控制」新增独立开关「允许 AI 读取运行配置账号凭证」（默认开启，随「启用本地控制服务」总开关生效）。关闭后拒绝 `--reveal` 请求并返回明确错误（`credentials_disabled`），但仍保留 `status`/`list` 与不带 `--reveal` 的脱敏摘要查询。
- **App UI 与配置生命周期**：
  - 在「编辑/新建运行配置」弹窗中支持多账号增删改、设默认及密码显隐切换；在运行配置右侧「详情」Tab 展示关联账号列表，密码默认以 `••••••••` 掩码，支持单条显隐切换（切换配置或关闭详情自动复位）及一键复制账号/密码。
  - 「复制配置」时带入原关联账号并重新生成账号 `id`，用户在保存前可直接增删；跨工作区移动随配置迁移，删除配置/工作区连带移除；命令草稿（`commandDraft`）延迟保存与 `config.update` 更新路径均保留既有账号不覆写。

## 对现有模型与安全边界的影响

- `ProjectRecordDocument.currentSchemaVersion` 升至 `10`，`ping` 接口同步返回 `schemaVersion = 10`。
- 内置 `DevEnv/Resources/skills/devenv/SKILL.md` 新增未登录按需查账号工作流，并明确约束 AI 不得在无需登录时调用 `--reveal`，不得将明文密码输出到用户回复、日志、提交信息或截图中。
- 仍须注意 `project-records.json` 虽已限定为当前用户私有 `0600`，但明文存储开发测试账号密码；若未来 DevEnv 引入正式 Apple Developer ID 签名与 Keychain Entitlement，可将密码层平滑迁移至系统 Data Protection Keychain。
