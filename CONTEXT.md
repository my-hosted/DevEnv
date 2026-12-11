# DevEnv

DevEnv 是面向 AI 协同开发时代的 macOS 本地常驻开发服务统一托管台，围绕工作区组织项目目录锚点、运行配置、持续交互终端、工作区关联账号与轻量端口监听，并通过本地控制面与内置 CLI / Agent SKILL 实现人机协同。

## Language

**Private Preview**:
DevEnv 仅面向受邀测试者的非稳定发布定位；它可以尚未具备正式分发信任链或兼容性承诺，但必须明确安装限制与已知边界。
_Avoid_: Stable Release, Internal Build, Private Prerelease

**Workspace**:
用户手动创建、具有稳定身份和名称的项目、运行配置与关联账号组织容器，本身不对应目录；每个 **Project Record**、**Run Configuration** 和 **Associated Account** 各自仅属于一个 **Workspace**，运行配置不以关联项目为存在前提。DevEnv 提供一个默认 **Workspace**。
项目和运行配置可保持身份移动到其他 **Workspace**，并可携带当前有效关联内容（不含原工作区的关联账号）；移动不修改磁盘目录、不打断运行，运行会话随配置归属移动。
_Avoid_: Project Root, Working Directory, Git Worktree

**Project Root**:
用户显式选择或通过 **Local Control Service** 添加并规范化（解析软链接）的项目目录路径锚点，用于 `--project` 路径匹配、轻量 **Project Repository State** 观察与 **Project Environment Injection**，不执行项目清单解析或目录递归扫描。
_Avoid_: Package Root, Working Directory, Project Search Root

**Project Record**:
DevEnv 中属于一个 **Workspace**、指向一个 **Project Root** 的独立项目身份记录；同一磁盘目录可以对应多个 **Project Record**，记录身份不等同于目录路径。原目录暂时不可用时记录仍可保留，删除记录不会删除或修改原目录，也不删除关联的 **Run Configuration**。
_Avoid_: Project Snapshot, Project Files, Directory Identity

**Project Repository State**:
对 **Project Root** 所属 Git 仓库当前分支、detached HEAD 或非 Git 状态的即时本地观察结果（直接读取 `.git/HEAD`）；它不是 **Run Session** 启动时的仓库快照。
_Avoid_: Git Tooling State, Launch Branch

**Project Environment Injection**:
一个 **Project Record** 可选保存的 Shell 片段，在该项目关联的每个 **Run Configuration** 执行配置命令前，于该次执行解析出的工作目录内先运行，用于注入环境变量（例如 `source .env.development`）。它不改变配置命令本身，随启动冻结进对应的 **Run Execution**，且不适用于未关联该项目的运行配置。
_Avoid_: Global Environment, Project ENV File, Startup Script

**Run Configuration**:
DevEnv 保存、属于一个 **Workspace** 且可选关联该工作区内一个 **Project Record** 的长期常驻开发服务运行意图（如 dev server、API、worker、watcher），包含稳定身份、清晰稳定的名称、命令、工作目录选择与可选 **Associated Web Address**；工作目录可以是绝对路径、项目相对路径或默认目录，运行时品牌图标仅根据启动命令关键词在内存中推断。它不用于运行一次性测试、探测、诊断或短生命周期脚本，不以项目记录为存在前提，也不表示项目可运行。
项目删除或项目与配置分开移动会使关联持续失效；后来进入同一 **Workspace** 也不自动恢复，需显式解除或重新关联。失效不终止当前执行，但阻止之后提交的新启动和重启；移动造成的失效也不取消移动前已提交的重启。
_Avoid_: Runnable Status, One-shot Command, Ephemeral Job, Project Run Suggestion

**Disabled Run Configuration**:
由用户暂时停用、不可通过任何入口启动且持久保留以便后续重新启用的 **Run Configuration**；禁用状态只属于该配置，不改变关联项目或其他运行配置。
_Avoid_: Disabled Project, Deleted Run Configuration

**Associated Web Address**:
**Run Configuration** 可选保存的、供用户查看或打开的网页地址；它不参与运行命令，也不要求保存时通过网页格式校验。
_Avoid_: Run Endpoint, Service URL, Health URL

**Automatic Web Opening**:
**Run Configuration** 在一次 **Run Execution** 成功提交后，按用户设置的延时尝试使用默认浏览器打开 **Associated Web Address** 的行为；每次执行最多触发一次，停止、重启、关闭终端或执行提前结束会取消尚未触发的打开。
_Avoid_: Auto Run, Browser Launch, Health Check

**Associated Account**:
**Workspace** 可选保存的有序登录身份集合中的单条记录，包含稳定身份、可选角色标签、必填账号名、可选密码、可选专属登录入口、可选备注与唯一默认标记；它供该 **Workspace** 下多个运行配置共用，不参与运行命令或环境变量注入，供用户查看复制及 AI 在未登录时显式定位工作区按需查询登录，随所属 **Workspace** 一同删除，不随单个项目或运行配置跨工作区移动。
_Avoid_: System Account, Service Credential, Auth Session, Logged-in State

**Default Login Shell**:
当前 App 运行用户的账户记录指定为登录后默认启动的 Shell 路径；**Run Session** 仅接入受支持的交互式 Shell（`zsh`、`bash`、`fish`、`sh`），不静默回退到其他 Shell。
_Avoid_: Current Shell, Active Shell, Shell Installation

**Run Session**:
围绕一个已保存的 **Run Configuration** 显式建立、仅存在于当前 App 进程中的终端上下文，承载 **Interactive Shell Session** 并保留终端输出；切换页面、工作区或关闭主窗口不结束该上下文，用户显式结束会话或执行 **Complete Application Exit** 时才结束，重新打开 App 不自动恢复执行。
_Avoid_: Shell Session, Terminal Application, Run Execution

**Interactive Shell Session**:
**Run Session** 中可连续手动输入命令的交互上下文；单条命令结束或被 Ctrl+C 中断后仍可接受后续命令，当前目录和会话环境保留至会话结束。
_Avoid_: Run Execution, Terminal Application

**Run Execution**:
**Run Session** 中一次显式启动或重启配置命令的独立运行代次，具有自身稳定身份与冻结的完整命令、可选项目上下文和实际工作目录；它从启动尝试开始，到命令退出、被用户中断或启动失败时结束，但 **Interactive Shell Session** 可以继续存在，手动输入的命令不构成 **Run Execution**。
_Avoid_: Run Session, Configuration Run State, Process ID

**Active Run Execution**:
处于“启动中”“运行中”“停止中”“停止失败”“重启中”或“重启失败”的 **Run Execution**；“已结束”“已退出”和“启动失败”的 Execution 不属于活动运行。
_Avoid_: Running Project, Active Project, Active Run Session

**Active Run Session**:
当前承载尚未结束的 **Interactive Shell Session** 的 **Run Session**，包含等待输入的就绪会话；会话活动不等同于配置命令或服务正在运行。
_Avoid_: Running Project, Active Project, Active Run Execution

**Run Failure**:
**Run Execution** 未能启动、无法安全停止或重启，或启动后并非由用户主动停止却以非零状态码退出；正常退出、用户主动停止和手动输入命令的失败不属于运行失败。
_Avoid_: Project Health, Project Error

**Run Batch Intent**:
用户明确触发批量启动、停止或关闭时，从触发入口的当前作用域解析并冻结、仅用于本次提交的一组单项启动请求或会话活动；停止目标可为配置命令、手动命令或就绪会话，全部目标均就绪时入口切换为关闭终端。待启动配置超过 5 个时须经二次确认并按小批次异步拉起；之后开始的新命令不被旧停止或关闭请求追溯处理。运行页作用域为当前 **Workspace** 内的项目、状态筛选与搜索结果，状态栏作用域为全部 **Workspace**；它不是持久化运行组或运行编排，各目标按单项语义独立处理。
_Avoid_: Saved Run Group, Live Filter Query, All Configurations, Atomic Run, Run Orchestration, Batch Run History

**Status Bar Residency**:
DevEnv 在主窗口关闭后仍保持可访问，并继续保留当前进程中的 **Run Session**，直到用户明确执行 **Complete Application Exit**。
_Avoid_: Hidden App, Background Project

**Complete Application Exit**:
用户明确退出 DevEnv 后结束 **Status Bar Residency**，并清理所有仍活动的 **Run Session**；关闭主窗口本身不构成 **Complete Application Exit**。
_Avoid_: Window Close, Session Stop

**Run Session Summary**:
状态栏对已创建 **Run Session** 的状态数量汇总，区分命令执行中与终端就绪；从未创建会话的 **Run Configuration** 不计入汇总，终端就绪也不表示配置命令或服务仍在运行。
_Avoid_: Project Health, Configuration Count

**Port Scan**:
仅通过固定 `/usr/sbin/lsof` 执行的轻量只读本机 TCP 监听观察，采集当前用户可见进程的 PID、进程名与 **Listener Binding**，不加载登录 Shell 初始化文件、不解析项目归属或进程参数。它不阻塞应用冷启动；CLI 按需实时执行，UI 仅在存在活动会话或位于「端口占用」页时按配置间隔轮询（空闲零轮询）。
_Avoid_: Environment Scan, Dynamic Status Refresh, Health Check

**Port Listener Process**:
当前 App 运行用户可见、经 **Port Scan** 按 PID 聚合且至少具有一个 **Listener Binding** 的本机 TCP 监听进程；外部进程的运行时品牌图标仅按进程名关键词在内存中推断。
_Avoid_: Daemon, Background Service, Local Service Attribution

**Listener Binding**:
**Port Listener Process** 监听 TCP 连接的地址、端口和地址族（IPv4/IPv6）组合；存在监听只代表进程打开了 TCP 端口，不表示服务健康或可鉴权。
_Avoid_: Port, Endpoint, Health Status

**Run Listener Binding**:
能够通过进程树所有权确证属于某个 **Active Run Session** 的 **Listener Binding**；无法可靠归属的绑定保持外部或未知，不按 **Project Root** 或命令文本猜测。
_Avoid_: Project Port, Inferred Session Port

**Dual-Source Port Check**:
同时合并实时 **Port Scan** 的本机 TCP 监听（含 IPv4/IPv6 loopback bind 探测与常见保留端口避让）与 DevEnv 全部已保存 **Run Configuration** 声明端口的查重与空闲端口推荐机制；首选端口被外部进程占用时自动避让推荐新端口，绝不强杀非 DevEnv 托管的外部进程。
_Avoid_: Single-Source Port Scan, Port Killer

**Local Control Service**:
DevEnv 仅向当前登录用户本地进程开放的受限控制接口（私有 Unix Domain Socket `0600` + `getpeereid` 校验），面向长期常驻开发服务，用于查询工作区、项目、运行状态、工作区关联账号摘要与显式定位工作区按需读取账号凭证、终端日志与双源端口占用，幂等创建或更新常驻运行配置，并触发服务的启动、停止与重启；它不用于运行一次性测试/探测/诊断命令，新建配置时拒绝明显随机后缀名称并实施单工作区数量上限护栏，不开放删除工作区、项目或运行配置等破坏性操作，不开放通过控制接口增删改关联账号，也不用于强杀非 DevEnv 托管的外部进程。
_Avoid_: Remote API, Admin Daemon, Full Automation Server, Ephemeral Task Runner

**Managed Agent Skill**:
随 DevEnv 打包并在启动时同步到本机通用 Agent Skill 目录（`~/.agents/skills/devenv/`）的 `devenv` 技能包，附带版本与内容校验标记，并为本机已存在的受支持 Agent 工具建立软链；仅在未发生本地手动修改或非托管冲突时自动升级，卸载只清理 DevEnv 托管内容。
_Avoid_: Global Prompt, Agent Plugin, Auto-Overwrite Script

**In-App Update Check**:
DevEnv 通过公开的 GitHub Releases 列表判断是否存在比当前 `CFBundleShortVersionString` 更新的可下载版本的一次只读网络查询；它不下载、不安装、不启动项目命令，也不改变项目记录、运行配置或运行会话。
_Avoid_: Auto Update, App Upgrade

**Update Download**:
在应用内把一次 **In-App Update Check** 发现的 Release 的 DMG 下载到本机「下载」目录并按发布摘要校验 SHA-256 的行为；校验通过只说明文件与发布摘要一致，不代表代码签名或公证信任，也不自动替换已安装的 App。
_Avoid_: Auto Install, Silent Update
