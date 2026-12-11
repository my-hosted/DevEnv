---
status: accepted
---

# 暴露受限本地控制服务并同步安装 AI Agent SKILL

> **演进注记**：文中提及的 `Environment Scan` 已由 [ADR-0020](0020-focus-on-local-service-hosting.md) 移除（双源端口检查改由轻量 `PortScanner` 直接采集），`project-records.json` schema 经 [ADR-0019](0019-associate-accounts-with-workspaces.md) 与 [ADR-0020](0020-focus-on-local-service-hosting.md) 演进至 `schemaVersion = 11`；本地控制面、原生 `devenv` CLI、防滥建护栏与托管 SKILL 同步契约继续有效。

本机开发任务常由 AI Agent（Claude Code、Codex、Antigravity、Cursor 等）协同执行。此前 DevEnv 仅提供图形界面与菜单栏入口，运行会话驻留在 App 进程内存且 `project-records.json` 无外部热重载，导致 AI 无法通过 DevEnv 检查服务运行状态、分配无冲突端口或安全启动服务，只能退回散落后台 Shell 进程。

本决定扩展 [ADR-0001](0001-run-without-app-sandbox.md) 与 [ADR-0010](0010-separate-trusted-project-runs-from-environment-scans.md) 的执行边界：在保持只读 Environment Scan 不变、且不升级 `project-records.json` schema v9 的前提下，由 DevEnv 暴露当前用户私有的本地控制面、随 App 打包轻量 CLI，并在启动时同步安装 `devenv` Agent SKILL。

## 已确认的决定

- **本地控制服务（Local Control Service）**：App 内置基于 Unix Domain Socket 的本地控制服务，Socket 位于权限严格校验为 `0700`（真实非软链且属主为当前用户）的私有目录中，Socket 文件权限为 `0600`（不修改进程全局 `umask`），每次连接通过 `getpeereid` 校验对端有效用户 ID 等于当前用户，并为监听与客户端 FD 设置 `FD_CLOEXEC`、并发连接上限与总读取截止时间；默认开启，可在「设置 → AI 技能与本地控制」中一键关闭并立即停用、移除 Socket 文件。
- **非破坏性能力边界**：本地控制接口仅开放查询（`ping`、`status`、`list`、`logs`、`ports`、`port find`）、幂等创建与更新（工作区、项目记录与环境变量注入、运行配置）以及运行控制（启动、停止、重启）；**明确不开放删除工作区、删除项目记录、删除运行配置或强杀外部进程等破坏性操作**。所有写入经由运行中 App 的 `ProjectsViewModel` 与 `ProjectRunCoordinator` 完成，避免直接改写 `project-records.json` 造成的并发覆盖，且创建工作区时不抢占用户当前界面选中的工作区。
- **内置 CLI（`devenv`）与后台静默拉起**：将仅含 `arm64` 的轻量原生 `devenv` CLI 打包至 `DevEnv.app/Contents/Helpers/devenv`，避免与 `Contents/MacOS/DevEnv` 在大小写不敏感文件系统冲突，并避免独立调用时触发 AppKit/Dock 弹跳；CLI 通过 `_NSGetExecutablePath` 解析真实可执行路径，即使经 `PATH` 软链以裸名调用也能准确定位宿主 `.app`。当 DevEnv 尚未运行时，CLI 通过 `open -g -j -a <DevEnv.app> --args --background` 后台静默拉起 App（不弹出主窗口、抑制启动自动更新弹窗、不抢焦点），仅以只读 `ping` 轮询至 Socket 就绪后再发送一次真实业务请求；同步 SKILL 时尝试在 `~/.local/bin/devenv` 建立软链，SKILL 同时提供 `/Applications/DevEnv.app/Contents/Helpers/devenv` 绝对路径回退。
- **双源端口检查与安全分配**：端口检查同时合并本机实时 TCP 监听（含 loopback bind 探测）与 DevEnv 全部已保存运行配置声明的端口（`webURL` 与命令参数）；端口被非 DevEnv 外部进程占用时，控制面明确标记外部占用冲突并递增推荐空闲端口，SKILL 严格禁止 AI 强杀外部进程。
- **默认开发环境约束**：通过 `devenv` SKILL 强约束 AI 默认以开发环境方式启动与配置服务，不在 `project-records.json` 中引入新环境字段，保持持久化 schema v9 兼容不变。
- **Managed Agent Skill 自动同步与冲突保护**：`DevEnv.app/Contents/Resources/skills/devenv/SKILL.md` 为内置真相源。由于简洁 DMG 分发不含安装期脚本，App 在启动时自动静默同步（可在设置页关闭）：主目录安装至 `~/.agents/skills/devenv/` 并写入 `.devenv-managed.json`（含版本号与文件 SHA-256 哈希），仅对本机已存在的常见 Agent 根目录（如 `~/.claude`、`~/.codex`、`~/.gemini/antigravity`、`~/.cursor` 等）创建 `skills/devenv` 软链。DevEnv 升级时未手改的托管文件自动更新；检测到本地手动修改或非 DevEnv 托管的同名目录时跳过覆盖，在设置页提示并提供一键强制覆盖更新与卸载入口。

## 对现有模型与发布契约的影响

- `project-records.json` 保持 schema v9，无需数据迁移。
- DMG 根目录结构保持仅含 `DevEnv.app` 与 `Applications` 符号链接，兼容既有 `verify-release-artifacts.sh` 校验契约；内置 `devenv` 可执行文件须为 `arm64` 并纳入完整 App Bundle 的 ad-hoc 深度签名校验。
- 新增对外部本地同用户进程执行运行命令的授权面；通过 Unix Socket `0600`、`getpeereid` 同用户核验、无破坏性删除接口及设置页一键总开关控制风险边界。

## 2026-12-09 补充：长期常驻服务定位边界与防滥建护栏

- **明确服务定位边界**：DevEnv 及 `devenv` SKILL 仅用于托管长期常驻的本地开发服务（dev server、前端、后端 API、worker、watcher 等），绝不用于运行一次性测试、探测、诊断、健康检查或短生命周期命令；此类命令应直接在普通前台终端执行。
- **维持非破坏性护栏不变**：继续严格不开放 CLI 删除工作区、项目记录或运行配置接口，不升级 `project-records.json` schema v10；事后批量清理统一通过 DevEnv 界面运行页多选功能完成。
- **控制面 `config.create` 防滥建护栏**（仅在真正新建配置时生效，命中已有配置复用时直接放行）：
  - 硬拒绝末尾带明显随机哈希（6 位及以上含数字与十六进制字母）、UUID 或 10 位以上时间戳后缀的配置名称（错误码 `ephemeral_configuration_rejected`），并引导改为前台执行或使用 `devenv config update` 复用配置；
  - 单工作区通过 CLI 最多保存 30 个运行配置，超限硬拒绝（错误码 `config_limit_exceeded`；GUI 手动新建不受限）；
  - 命令行命中疑似一次性命令特征（如 `docker run --rm`、`probe`/`health`/`diagnostics`/单测命令）时不硬拦（避免误伤合法开发容器），通过向后兼容的可选 `warnings` 字段与 CLI 纯文本提醒反馈给调用方。
