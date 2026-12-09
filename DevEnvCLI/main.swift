import Darwin
import Foundation

private enum CLIExitError: Error {
    case usage(String)
    case runtime(String)
}

private struct CLI {
    let args: [String]
    let environment: [String: String]

    var wantsJSON: Bool {
        args.contains("--json")
    }

    func run() -> Int32 {
        let positionalAndFlags = Array(args.dropFirst())
        if positionalAndFlags.isEmpty || positionalAndFlags.contains("--help") || positionalAndFlags.contains("-h") {
            printUsage()
            return 0
        }
        if positionalAndFlags.first == "--version" || positionalAndFlags.first == "-v" || positionalAndFlags.first == "version" {
            let version = DevEnvSkillInstaller.defaultAppVersion()
            let build = DevEnvSkillInstaller.defaultAppBuild()
            if wantsJSON {
                printJSON(["version": version, "build": build])
            } else {
                print("devenv \(version) (Build \(build))")
            }
            return 0
        }

        do {
            try dispatch(positionalAndFlags)
            return 0
        } catch let CLIExitError.usage(message) {
            emitError(code: "invalid_arguments", message: message)
            return 2
        } catch let CLIExitError.runtime(message) {
            emitError(code: "error", message: message)
            return 1
        } catch {
            emitError(code: "error", message: error.localizedDescription)
            return 1
        }
    }

    private func dispatch(_ tokens: [String]) throws {
        guard let command = tokens.first else {
            throw CLIExitError.usage("缺少子命令，使用 --help 查看帮助")
        }
        let rest = Array(tokens.dropFirst())
        switch command {
        case "ping":
            let response = try sendControlRequest(LocalControlRequest(action: LocalControlAction.ping.rawValue))
            if wantsJSON {
                try printEncodable(response)
            } else if let ping = response.data?.ping {
                print("DevEnv \(ping.appVersion) (Build \(ping.appBuild)), PID \(ping.pid), Socket: \(ping.socketPath)")
            }

        case "status":
            let parsed = try parseOptions(rest, valueFlags: ["--workspace", "--workspace-name", "--project", "--name"], boolFlags: ["--json", "--running"])
            let configID = parsed.positionals.first
            let request = LocalControlRequest(
                action: LocalControlAction.status.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectPath: parsed.values["--project"],
                configurationID: configID,
                name: parsed.values["--name"],
                runningOnly: parsed.bools.contains("--running") ? true : nil
            )
            let response = try sendControlRequest(request)
            if wantsJSON {
                try printEncodable(response)
            } else if let status = response.data?.status {
                printStatus(status)
            }

        case "list":
            let parsed = try parseOptions(rest, valueFlags: ["--workspace", "--workspace-name", "--project", "--name"], boolFlags: ["--json", "--running"])
            let request = LocalControlRequest(
                action: LocalControlAction.list.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectPath: parsed.values["--project"],
                name: parsed.values["--name"],
                runningOnly: parsed.bools.contains("--running") ? true : nil
            )
            let response = try sendControlRequest(request)
            if wantsJSON {
                try printEncodable(response)
            } else if let status = response.data?.status {
                printStatus(status)
            }

        case "workspace":
            try handleWorkspace(rest)

        case "project":
            try handleProject(rest)

        case "config":
            try handleConfig(rest)

        case "accounts":
            try handleAccounts(rest)

        case "start":
            try handleRunLifecycle(rest, action: .runStart)

        case "stop":
            try handleRunLifecycle(rest, action: .runStop)

        case "restart":
            try handleRunLifecycle(rest, action: .runRestart)

        case "logs":
            let parsed = try parseOptions(rest, valueFlags: ["--tail"], boolFlags: ["--json"])
            guard let configID = parsed.positionals.first, !configID.isEmpty else {
                throw CLIExitError.usage("用法：devenv logs <config-id> [--tail <lines>] [--json]")
            }
            let tailLines = parsed.values["--tail"].flatMap(Int.init)
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.runLogs.rawValue,
                configurationID: configID,
                tailLines: tailLines
            ))
            if wantsJSON {
                try printEncodable(response)
            } else if let logs = response.data?.logs {
                print("[\(logs.name)] 状态：\(logs.statusTitle)（总行数：\(logs.totalLines)）")
                if !logs.output.isEmpty {
                    print(logs.output)
                }
            }

        case "ports":
            let _ = try parseOptions(rest, valueFlags: [], boolFlags: ["--json"])
            let response = try sendControlRequest(LocalControlRequest(action: LocalControlAction.portsList.rawValue))
            if wantsJSON {
                try printEncodable(response)
            } else if let ports = response.data?.ports {
                printPorts(ports)
            }

        case "port":
            try handlePort(rest)

        case "skill":
            try handleSkill(rest)

        default:
            throw CLIExitError.usage("未知子命令：\(command)（使用 devenv --help 查看可用命令）")
        }
    }

    private func handleWorkspace(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage("用法：devenv workspace <list|create> ...")
        }
        let rest = Array(tokens.dropFirst())
        switch sub {
        case "list":
            let _ = try parseOptions(rest, valueFlags: [], boolFlags: ["--json"])
            let response = try sendControlRequest(LocalControlRequest(action: LocalControlAction.list.rawValue))
            if wantsJSON {
                try printEncodable(response)
            } else if let workspaces = response.data?.status?.workspaces {
                for ws in workspaces {
                    print("\(ws.isSelected ? "*" : " ") \(ws.id)\t\(ws.name)\(formattedAccountsSuffix(ws.accounts))")
                }
            }
        case "create":
            let parsed = try parseOptions(rest, valueFlags: ["--name"], boolFlags: ["--json", "--no-reuse"])
            guard let name = parsed.values["--name"] ?? parsed.positionals.first, !name.isEmpty else {
                throw CLIExitError.usage("用法：devenv workspace create --name <名称> [--no-reuse] [--json]")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.workspaceCreate.rawValue,
                name: name,
                reuseExisting: !parsed.bools.contains("--no-reuse")
            ))
            if wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.workspaceMutation {
                let verb = mutation.created ? "已创建" : "已复用"
                print("\(verb)工作区：\(mutation.workspace.name) (\(mutation.workspace.id))")
            }
        default:
            throw CLIExitError.usage("未知 workspace 子命令：\(sub)")
        }
    }

    private func handleProject(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage("用法：devenv project <add|env> ...")
        }
        let rest = Array(tokens.dropFirst())
        switch sub {
        case "add":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--path", "--workspace", "--workspace-name", "--title", "--env-injection"],
                boolFlags: ["--json", "--no-reuse"]
            )
            guard let path = parsed.values["--path"] ?? parsed.positionals.first, !path.isEmpty else {
                throw CLIExitError.usage("用法：devenv project add --path <目录> [--workspace <id|name>] [--title <标题>] [--env-injection <cmd>] [--json]")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.projectAdd.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectPath: path,
                title: parsed.values["--title"],
                environmentInjectionCommand: parsed.values["--env-injection"],
                reuseExisting: !parsed.bools.contains("--no-reuse")
            ))
            if wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.projectMutation {
                let verb = mutation.created ? "已添加" : "已复用"
                print("\(verb)项目：\(mutation.project.title) (\(mutation.project.id)) @ 工作区 \(mutation.workspace.name)")
            }
        case "env":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--project", "--command"],
                boolFlags: ["--clear", "--json"]
            )
            guard let projectID = parsed.values["--project"] ?? parsed.positionals.first, !projectID.isEmpty else {
                throw CLIExitError.usage("用法：devenv project env --project <project-id> (--command <cmd> | --clear) [--json]")
            }
            let clear = parsed.bools.contains("--clear")
            let command = parsed.values["--command"]
            guard clear || (command != nil) else {
                throw CLIExitError.usage("请指定 --command <cmd> 或 --clear")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.projectSetEnvInjection.rawValue,
                projectID: projectID,
                environmentInjectionCommand: command,
                clearEnvironmentInjection: clear
            ))
            if wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.projectMutation {
                print("已更新项目「\(mutation.project.title)」环境变量注入：\(mutation.project.environmentInjectionCommand ?? "<无>")")
            }
        default:
            throw CLIExitError.usage("未知 project 子命令：\(sub)")
        }
    }

    private func handleConfig(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage("用法：devenv config <create|update> ...")
        }
        let rest = Array(tokens.dropFirst())
        switch sub {
        case "create":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--workspace", "--workspace-name", "--project", "--name", "--command", "--cwd", "--web-url"],
                boolFlags: ["--auto-open", "--no-reuse", "--json"]
            )
            guard let name = parsed.values["--name"], !name.isEmpty,
                  let command = parsed.values["--command"], !command.isEmpty else {
                throw CLIExitError.usage("用法：devenv config create --name <名称> --command <命令> [--workspace <id|name>] [--project <id>] [--cwd <目录>] [--web-url <URL>] [--json]")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.configCreate.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectID: parsed.values["--project"],
                name: name,
                command: command,
                workingDirectory: parsed.values["--cwd"],
                webURL: parsed.values["--web-url"],
                autoOpenWeb: parsed.bools.contains("--auto-open"),
                reuseExisting: !parsed.bools.contains("--no-reuse")
            ))
            if wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.configurationMutation {
                let verb = mutation.created ? "已创建" : "已复用"
                print("\(verb)运行配置：\(mutation.configuration.name) (\(mutation.configuration.id))\(formattedWebURLSuffix(mutation.configuration.webURL))")
                for warning in mutation.warnings ?? [] {
                    print("⚠ \(warning)")
                }
            }

        case "update":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--id", "--name", "--command", "--cwd", "--web-url"],
                boolFlags: ["--auto-open", "--json"]
            )
            guard let configID = parsed.values["--id"] ?? parsed.positionals.first, !configID.isEmpty else {
                throw CLIExitError.usage("用法：devenv config update --id <config-id> [--name <名称>] [--command <命令>] [--cwd <目录>] [--web-url <URL>] [--json]")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.configUpdate.rawValue,
                configurationID: configID,
                name: parsed.values["--name"],
                command: parsed.values["--command"],
                workingDirectory: parsed.values["--cwd"],
                webURL: parsed.values["--web-url"],
                autoOpenWeb: parsed.bools.contains("--auto-open") ? true : nil
            ))
            if wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.configurationMutation {
                print("已更新运行配置：\(mutation.configuration.name) (\(mutation.configuration.id))\(formattedWebURLSuffix(mutation.configuration.webURL))")
            }

        default:
            throw CLIExitError.usage("未知 config 子命令：\(sub)")
        }
    }

    private func handleAccounts(_ tokens: [String]) throws {
        let parsed = try parseOptions(
            tokens,
            valueFlags: ["--workspace", "--workspace-name", "--project", "--config", "--account"],
            boolFlags: ["--reveal", "--json"]
        )
        let usage = "用法：devenv accounts (<workspace-id|name> | --workspace <id|name> | --project <path> | --config <config-id>) [--account <id|label>] [--reveal] [--json]"
        guard parsed.positionals.count <= 1 else {
            throw CLIExitError.usage(usage)
        }
        let positionalWorkspace: String?
        if let rawPositional = parsed.positionals.first {
            let trimmed = rawPositional.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIExitError.usage("工作区定位参数不能为空或仅包含空白字符")
            }
            if parsed.values["--workspace"] != nil {
                throw CLIExitError.usage("不能同时指定位置参数与 --workspace")
            }
            positionalWorkspace = trimmed
        } else {
            positionalWorkspace = nil
        }

        func validatedOptionalFlag(_ flag: String, label: String) throws -> String? {
            guard let raw = parsed.values[flag] else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIExitError.usage("\(label)（\(flag)）不能为空或仅包含空白字符")
            }
            return trimmed
        }

        let workspaceID = try validatedOptionalFlag("--workspace", label: "工作区标识") ?? positionalWorkspace
        let workspaceName = try validatedOptionalFlag("--workspace-name", label: "工作区名称")
        let projectPath = try validatedOptionalFlag("--project", label: "项目路径")
        let configID = try validatedOptionalFlag("--config", label: "运行配置 ID")
        let accountQuery = try validatedOptionalFlag("--account", label: "账号过滤条件")

        guard workspaceID != nil || workspaceName != nil || projectPath != nil || configID != nil else {
            throw CLIExitError.usage(usage)
        }

        let response = try sendControlRequest(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            workspaceID: workspaceID,
            workspaceName: workspaceName,
            projectPath: projectPath,
            configurationID: configID,
            accountQuery: accountQuery,
            revealCredentials: parsed.bools.contains("--reveal")
        ))
        if wantsJSON {
            try printEncodable(response)
        } else if let accounts = response.data?.accounts {
            printAccounts(accounts)
        }
    }

    private func handleRunLifecycle(_ tokens: [String], action: LocalControlAction) throws {
        let parsed = try parseOptions(tokens, valueFlags: ["--wait"], boolFlags: ["--json"])
        guard let configID = parsed.positionals.first, !configID.isEmpty else {
            throw CLIExitError.usage("用法：devenv \(action == .runStart ? "start" : action == .runStop ? "stop" : "restart") <config-id> [--wait <seconds>] [--json]")
        }
        let waitSeconds = parsed.values["--wait"].flatMap(Double.init)
        let response = try sendControlRequest(LocalControlRequest(
            action: action.rawValue,
            configurationID: configID,
            waitSeconds: waitSeconds
        ))
        if wantsJSON {
            try printEncodable(response)
        } else if let result = response.data?.runAction {
            let cfg = result.configuration
            let webSuffix = formattedWebURLSuffix(cfg.webURL)
            let ports = cfg.listeners.map { "\($0.address):\($0.port)" }.joined(separator: ", ")
            let portsSuffix = ports.isEmpty ? "" : " | 监听: \(ports)"
            print("[\(cfg.name)] \(result.action) -> \(cfg.statusTitle)\(webSuffix)\(portsSuffix)")
        }
    }

    private func handlePort(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage("用法：devenv port find [--prefer <port>] [--start <port>] [--end <port>] [--exclude <p1,p2>] [--json]")
        }
        let rest = Array(tokens.dropFirst())
        guard sub == "find" else {
            throw CLIExitError.usage("未知 port 子命令：\(sub)")
        }
        let parsed = try parseOptions(
            rest,
            valueFlags: ["--prefer", "--start", "--end", "--exclude"],
            boolFlags: ["--json"]
        )
        let prefer = parsed.values["--prefer"].flatMap(Int.init)
        let start = parsed.values["--start"].flatMap(Int.init)
        let end = parsed.values["--end"].flatMap(Int.init)
        let exclude = parsed.values["--exclude"]?
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let response = try sendControlRequest(LocalControlRequest(
            action: LocalControlAction.portsRecommend.rawValue,
            preferredPort: prefer,
            rangeStart: start,
            rangeEnd: end,
            excludePorts: exclude
        ))
        if wantsJSON {
            try printEncodable(response)
        } else if let rec = response.data?.portRecommendation {
            print("推荐空闲端口：\(rec.recommendedPort)")
            if let conflict = rec.preferredPortConflict {
                let kind = conflict.hasExternalProcess ? "包含非 DevEnv 外部进程（请勿强杀）" : "由 DevEnv 配置占用"
                print("首选端口 \(conflict.port) 冲突（\(conflict.sources.joined(separator: ", "))，\(kind)）")
            }
        }
    }

    private func handleSkill(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage("用法：devenv skill <status|install|uninstall> [--force] [--json]")
        }
        let rest = Array(tokens.dropFirst())
        let parsed = try parseOptions(rest, valueFlags: [], boolFlags: ["--force", "--json"])
        let force = parsed.bools.contains("--force")

        let homeDirectory: URL
        if let overrideHome = environment["DEVENV_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !overrideHome.isEmpty {
            homeDirectory = URL(fileURLWithPath: overrideHome, isDirectory: true)
        } else {
            homeDirectory = FileManager.default.homeDirectoryForCurrentUser
        }

        let installer = DevEnvSkillInstaller(homeDirectory: homeDirectory)
        let report: SkillInstallationReport
        switch sub {
        case "status":
            report = installer.inspect()
        case "install":
            report = try installer.sync(force: force)
        case "uninstall":
            report = try installer.uninstall(force: force)
        default:
            throw CLIExitError.usage("未知 skill 子命令：\(sub)")
        }

        if wantsJSON {
            try printEncodable(report)
        } else {
            print("SKILL：\(report.skillName) (\(report.primaryState.displayTitle))")
            print("主目录：\(report.primaryPath)")
            print("应用版本：\(report.bundledVersion) (Build \(report.bundledBuild))")
            if let installed = report.installedVersion {
                print("已装版本：\(installed) (Build \(report.installedBuild ?? "?"))")
            }
            if let message = report.actionMessage {
                print("结果：\(message)")
            }
            print("CLI 链接：\(report.cliLink.linkPath) [\(report.cliLink.state.displayTitle)]")
            for agent in report.agentLinks where agent.state != .notDetected {
                print("Agent 链接 [\(agent.displayName)]：\(agent.linkPath) [\(agent.state.displayTitle)]")
            }
        }
    }

    // MARK: - Socket Transport + Background Auto-Launch (DEC-006)

    private func sendControlRequest(_ request: LocalControlRequest) throws -> LocalControlResponse {
        let socketPath = LocalControlConfiguration.defaultSocketURL(environment: environment).path
        let timeoutSeconds = max(
            LocalControlConfiguration.defaultClientTimeoutSeconds,
            (request.waitSeconds ?? 0) + 15.0
        )
        do {
            let response = try LocalControlSocketIO.send(request, to: socketPath, timeoutSeconds: timeoutSeconds)
            return try unwrapResponse(response)
        } catch LocalControlTransportError.socketUnavailable {
            guard environment["DEVENV_NO_LAUNCH"] != "1" else {
                throw CLIExitError.runtime("无法连接 DevEnv 本地控制服务（\(socketPath)），且已通过 DEVENV_NO_LAUNCH=1 禁用自动拉起。")
            }
            try launchDevEnvInBackground()
            guard waitForControlServerReady(at: socketPath, timeoutSeconds: LocalControlConfiguration.defaultAutoLaunchTimeoutSeconds) else {
                throw CLIExitError.runtime(
                    "已尝试在后台拉起 DevEnv，但本地控制服务在 \(Int(LocalControlConfiguration.defaultAutoLaunchTimeoutSeconds)) 秒内未就绪（\(socketPath)）。请检查 DevEnv 是否已安装，以及「设置 → AI 技能与本地控制」中的本地控制服务是否已开启。"
                )
            }
            // Only send the actual (potentially mutating) business request once after read-only ping confirms readiness.
            let response = try LocalControlSocketIO.send(request, to: socketPath, timeoutSeconds: timeoutSeconds)
            return try unwrapResponse(response)
        }
    }

    private func waitForControlServerReady(at socketPath: String, timeoutSeconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            usleep(150_000)
            let ping = LocalControlRequest(action: LocalControlAction.ping.rawValue)
            if let response = try? LocalControlSocketIO.send(ping, to: socketPath, timeoutSeconds: 1.0),
               response.ok {
                return true
            }
        }
        return false
    }

    private func unwrapResponse(_ response: LocalControlResponse) throws -> LocalControlResponse {
        if response.ok { return response }
        if wantsJSON {
            try printEncodable(response)
            Darwin.exit(1)
        }
        let err = response.error
        throw CLIExitError.runtime(err?.message ?? "DevEnv 控制请求失败")
    }

    private func launchDevEnvInBackground() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        let appTarget: String
        if let overrideApp = environment["DEVENV_APP_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !overrideApp.isEmpty {
            appTarget = overrideApp
        } else if let enclosingBundle = DevEnvSkillInstaller.enclosingAppBundleURL() {
            appTarget = enclosingBundle.path
        } else {
            appTarget = "DevEnv"
        }
        process.arguments = ["-g", "-j", "-a", appTarget, "--args", "--background"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CLIExitError.runtime("后台拉起 DevEnv 失败（目标：\(appTarget)），请确认已安装 DevEnv.app")
        }
    }

    // MARK: - Option Parsing & Output

    private struct ParsedOptions {
        let values: [String: String]
        let bools: Set<String>
        let positionals: [String]
    }

    private func parseOptions(
        _ tokens: [String],
        valueFlags: Set<String>,
        boolFlags: Set<String>
    ) throws -> ParsedOptions {
        var values: [String: String] = [:]
        var bools = Set<String>()
        var positionals: [String] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if valueFlags.contains(token) {
                guard index + 1 < tokens.count else {
                    throw CLIExitError.usage("参数 \(token) 缺少值")
                }
                values[token] = tokens[index + 1]
                index += 2
            } else if boolFlags.contains(token) {
                bools.insert(token)
                index += 1
            } else if token.hasPrefix("-") {
                throw CLIExitError.usage("未知参数：\(token)")
            } else {
                positionals.append(token)
                index += 1
            }
        }
        return ParsedOptions(values: values, bools: bools, positionals: positionals)
    }

    private func formattedWebURLSuffix(_ webURL: String?) -> String {
        guard let url = webURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
            return ""
        }
        return " | 网页: \(url)"
    }

    private func formattedAccountsSuffix(_ accounts: [LocalControlAccountSummaryItem]) -> String {
        guard !accounts.isEmpty else { return "" }
        let preferred = accounts.first(where: \.isDefault) ?? accounts[0]
        let display = preferred.label?.isEmpty == false ? preferred.label! : preferred.username
        let defaultMark = preferred.isDefault ? "*" : ""
        if accounts.count == 1 {
            return " | 账号: 1 个（\(display)\(defaultMark)）"
        }
        return " | 账号: \(accounts.count) 个（优先: \(display)\(defaultMark)）"
    }

    private func printAccounts(_ payload: LocalControlAccountsPayload) {
        print("[工作区: \(payload.workspaceName)] 关联账号（\(payload.accounts.count)）")
        if payload.accounts.isEmpty {
            print("  （未配置关联账号）")
            return
        }
        for account in payload.accounts {
            let defaultPrefix = account.isDefault ? "[默认] " : ""
            let title: String
            if let label = account.label, !label.isEmpty {
                title = "\(label) (\(account.username))"
            } else {
                title = account.username
            }
            let passwordText: String
            if payload.revealed {
                passwordText = account.password ?? "<未设置>"
            } else {
                passwordText = account.hasPassword ? "已配置（使用 --reveal 查看）" : "<未设置>"
            }
            var segments = [
                "  - \(defaultPrefix)\(title) [\(account.id)]",
                "密码: \(passwordText)",
            ]
            if let loginURL = account.loginURL, !loginURL.isEmpty {
                segments.append("登录页: \(loginURL)")
            }
            if let note = account.note, !note.isEmpty {
                segments.append("备注: \(note)")
            }
            print(segments.joined(separator: " | "))
        }
    }

    private func printStatus(_ status: LocalControlStatusPayload) {
        print("工作区（\(status.workspaces.count)）：")
        for ws in status.workspaces {
            print("  \(ws.isSelected ? "*" : "-") \(ws.name) [\(ws.id)]\(formattedAccountsSuffix(ws.accounts))")
        }
        print("项目（\(status.projects.count)）：")
        for proj in status.projects {
            print("  - \(proj.title) [\(proj.id)] \(proj.path)")
        }
        print("运行配置（\(status.configurations.count)）：")
        for cfg in status.configurations {
            let webSuffix = formattedWebURLSuffix(cfg.webURL)
            let listeners = cfg.listeners.map { "\($0.address):\($0.port)" }.joined(separator: ",")
            let listenersSuffix = listeners.isEmpty ? "" : " | 监听: \(listeners)"
            print("  - [\(cfg.statusTitle)] \(cfg.name) (\(cfg.id)) | 工作区: \(cfg.workspaceName) | 命令: \(cfg.command)\(webSuffix)\(listenersSuffix)")
        }
    }

    private func printPorts(_ ports: LocalControlPortsPayload) {
        print("已占用端口总数：\(ports.occupiedPorts.count) (\(ports.occupiedPorts.map(String.init).joined(separator: ", ")))")
        if !ports.liveListeners.isEmpty {
            print("实时 TCP 监听：")
            for item in ports.liveListeners {
                let owner = item.ownedByConfigurationName.map { "DevEnv:\($0)" } ?? "外部进程"
                print("  - :\(item.port) (\(item.address)) PID=\(item.pid) \(item.processName) [\(owner)]")
            }
        }
        if !ports.configuredPorts.isEmpty {
            print("DevEnv 已保存配置端口：")
            for item in ports.configuredPorts {
                print("  - :\(item.port) [\(item.source)] \(item.workspaceName) / \(item.configurationName)")
            }
        }
    }

    private func printEncodable<T: Encodable>(_ value: T) throws {
        let data = try LocalControlSocketIO.makePrettyEncoder().encode(value)
        if let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }

    private func printJSON(_ dictionary: [String: String]) {
        if let data = try? LocalControlSocketIO.makePrettyEncoder().encode(dictionary),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }

    private func emitError(code: String, message: String) {
        if wantsJSON {
            let payload = LocalControlResponse.failure(id: "", code: code, message: message)
            if let data = try? LocalControlSocketIO.makePrettyEncoder().encode(payload),
               let text = String(data: data, encoding: .utf8) {
                print(text)
                return
            }
        }
        fputs("devenv error: \(message)\n", stderr)
    }

    private func printUsage() {
        print("""
        DevEnv CLI — 统一管理长期常驻的本地开发服务（dev server / API / worker）
        注意：DevEnv 不用于运行一次性配置；一次性测试、探测、诊断、构建或短命令请直接在前台终端运行，不要创建 DevEnv 运行配置。

        用法：
          devenv ping [--json]
          devenv status [config-id] [--workspace <id|name>] [--project <path>] [--running] [--json]
          devenv list [--workspace <id|name>] [--project <path>] [--running] [--json]
          devenv workspace list [--json]
          devenv workspace create --name <name> [--no-reuse] [--json]
          devenv project add --path <dir> [--workspace <id|name>] [--title <title>] [--env-injection <cmd>] [--no-reuse] [--json]
          devenv project env --project <id> (--command <cmd> | --clear) [--json]
          devenv config create --name <name> --command <cmd> [--workspace <id|name>] [--project <id>] [--cwd <dir>] [--web-url <url>] [--auto-open] [--no-reuse] [--json]
          devenv config update --id <config-id> [--name <name>] [--command <cmd>] [--cwd <dir>] [--web-url <url>] [--json]
          devenv accounts (<workspace-id|name> | --workspace <id|name> | --project <path> | --config <config-id>) [--account <id|label>] [--reveal] [--json]
          devenv start <config-id> [--wait <seconds>] [--json]
          devenv stop <config-id> [--json]
          devenv restart <config-id> [--wait <seconds>] [--json]
          devenv logs <config-id> [--tail <lines>] [--json]
          devenv ports [--json]
          devenv port find [--prefer <port>] [--start <port>] [--end <port>] [--exclude <p1,p2>] [--json]
          devenv skill <status|install|uninstall> [--force] [--json]
        """)
    }
}

_ = Darwin.signal(SIGPIPE, SIG_IGN)
private let cli = CLI(args: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
Darwin.exit(cli.run())
