# DevEnv

> 面向 AI 协同开发时代的 macOS 本地开发服务统一托管台。

**DevEnv** 用于统一托管本机**长期常驻的本地开发服务**（前端 dev server、后端 API、worker、watcher 等），同时面向开发者与 AI 编程工具。

当 Claude Code、Codex、Antigravity、Cursor 等 AI 工具改完代码准备验证时，不必再随手拉起散落的后台进程或猜测端口，而是通过内置 **`devenv` CLI 与 Agent SKILL** 自动发现已在运行的服务并直接复用；未运行时再按需启动、分配无冲突端口、读取实时日志或查询测试账号。人也可以随时通过主窗口或菜单栏查看输出、接管交互终端。

> DevEnv 只托管长期常驻的开发服务；一次性测试、探测、诊断等短命令直接在前台终端运行即可。

## 核心能力

- **AI 开箱即用**：启动应用后自动安装 `devenv` CLI 并同步内置 `devenv` SKILL（支持 Claude Code、Codex、Antigravity、Cursor、OpenCode、Windsurf），遵循「先查已有服务、已运行直接复用、未运行按需启动」。
- **终端优先工作台**：按工作区管理项目与运行配置，内置持续交互终端（支持单屏、双屏、导播台、网格四态布局、日志搜索与浅/深色主题）；切换工作区或关闭主窗口都不会中断运行中的服务。
- **菜单栏一键控制**：常驻 macOS 菜单栏，随时查看服务状态、一键启停/重启、打开关联网页或复制监听端口。
- **端口、环境与测试账号协同**：支持本机 TCP 端口查重与空闲端口推荐、项目级开发环境变量注入，以及工作区级多角色测试账号管理（默认脱敏，AI 按需只读查询）。
- **本地优先且安全克制**：数据与本地控制服务仅限本机同用户访问；不提供破坏性删除接口，绝不强杀非 DevEnv 托管的外部进程，可随时在设置页关闭本地控制。

## CLI 速览

```bash
devenv status --project-path "/path/to/app" --json   # 查看项目关联服务的实时状态与端口
devenv start <config-id> --wait-port --json          # 启动服务并等待监听端口就绪
devenv logs <config-id> --since-current-run --json   # 读取当次运行的终端日志
devenv ports --json                                  # 查看本机 TCP 端口占用（区分托管与外部进程）
```

完整命令与 AI 协作规则见 `devenv --help` 或 [内置 SKILL 说明](DevEnv/Resources/skills/devenv/SKILL.md)。

## 下载与安装

- **系统要求**：macOS 15.0 及以上，Apple Silicon（`arm64`），不包含 Intel 构建。
- **版本定位**：当前为 [`v0.8.0` Private Preview（Build 23）](https://github.com/my-hosted/DevEnv/releases/tag/v0.8.0)，面向受邀测试者，尚非稳定正式版。

1. 从 [v0.8.0 Release](https://github.com/my-hosted/DevEnv/releases/tag/v0.8.0) 下载 `DevEnv-0.8.0-arm64.dmg` 与 `DevEnv-0.8.0-arm64.dmg.sha256`，校验完整性：
   ```bash
   shasum -a 256 -c DevEnv-0.8.0-arm64.dmg.sha256
   ```
2. 退出旧版 DevEnv，打开 DMG，将 `DevEnv.app` 拖入「应用程序」后启动。

> 预览版使用 ad-hoc 签名、未经 Apple 公证。首次打开若被 Gatekeeper 拦截，请到「系统设置 → 隐私与安全性」中确认打开。应用支持内置检查更新与 SHA-256 校验下载。

## 从源码构建

需要 macOS 15+ 与支持 Swift 6 的 Xcode：

```bash
git clone https://github.com/my-hosted/DevEnv.git
cd DevEnv
git switch develop
open DevEnv.xcodeproj
```

在 Xcode 中选择 `DevEnv` scheme 与 `My Mac` 运行，或执行测试：

```bash
xcodebuild test -project DevEnv.xcodeproj -scheme DevEnv -destination 'platform=macOS'
```

## 相关文档与许可

- 领域术语与设计边界：[CONTEXT.md](CONTEXT.md) · [ADR 架构决策](docs/adr/)
- 版本变更与发布流程：[v0.8.0 Release Notes](docs/releases/v0.8.0.md) · [发版流程](docs/releasing.md)
- 反馈与贡献：[GitHub Issues](https://github.com/my-hosted/DevEnv/issues) · [Pull Requests](https://github.com/my-hosted/DevEnv/pulls)
- 开源协议：[MIT License](LICENSE)（Copyright © 2026 西瓜树）
