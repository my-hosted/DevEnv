# 不启用 App Sandbox

> **演进注记**：本决定核心结论（不启用 App Sandbox）继续有效；文中涉及的 PATH 扫描、Homebrew 调用与 Project Trust 历史背景已分别由 [ADR-0014](0014-organize-independent-runs-in-workspaces.md)、[ADR-0018](0018-expose-local-control-api-and-sync-agent-skill.md) 与 [ADR-0020](0020-focus-on-local-service-hosting.md) 演进更新（现行非沙盒原因主要为 PTY 默认登录 Shell 执行、`/usr/sbin/lsof` 端口观察、用户私有 Unix Socket 控制面及 `~/.agents/skills/devenv/` 与 `~/.local/bin/devenv` 同步）。

DevEnv 需要读取 Shell 配置、扫描 PATH 并调用 Homebrew 等本机工具，这些核心能力与 App Sandbox 冲突，因此应用不启用沙盒并先仅供本机使用。所有修改环境的操作必须先展示具体命令并由用户确认，以约束非沙盒运行带来的风险。Project Run 按 [ADR-0010](0010-separate-trusted-project-runs-from-environment-scans.md) 建立 Project Root 级信任：首次执行展示完整命令和工作目录并确认，后续仍需用户显式点击运行，但可复用该本地信任记录。
