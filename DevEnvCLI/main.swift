import Darwin
import Foundation

private enum CLIExitError: Error {
    case usage(String)
    case runtime(String)
    case help(String)
}

private struct CLI {
    let args: [String]
    let environment: [String: String]

    /// Fallback JSON detection for top-level errors before command parsing completes.
    var fallbackWantsJSON: Bool {
        var index = 1
        while index < args.count {
            let token = args[index]
            if token == "--" { break }
            if token == "--json" { return true }
            index += 1
        }
        return false
    }

    func run() -> Int32 {
        let positionalAndFlags = Array(args.dropFirst())
        guard let first = positionalAndFlags.first else {
            printUsage()
            return 0
        }
        if first == "--help" || first == "-h" {
            printUsage()
            return 0
        }
        if first == "help" {
            let topic = positionalAndFlags.dropFirst().first
            printHelp(for: topic)
            return 0
        }
        if first == "--version" || first == "-v" || first == "version" {
            let rest = Array(positionalAndFlags.dropFirst())
            let json = rest.contains("--json")
            let version = DevEnvSkillInstaller.defaultAppVersion()
            let build = DevEnvSkillInstaller.defaultAppBuild()
            if json {
                printJSON(["version": version, "build": build])
            } else {
                print("devenv \(version) (Build \(build))")
            }
            return 0
        }

        do {
            try dispatch(positionalAndFlags)
            return 0
        } catch let CLIExitError.help(text) {
            print(text)
            return 0
        } catch let CLIExitError.usage(message) {
            emitError(code: "invalid_arguments", message: message, wantsJSON: fallbackWantsJSON)
            return 2
        } catch let CLIExitError.runtime(message) {
            emitError(code: "error", message: message, wantsJSON: fallbackWantsJSON)
            return 1
        } catch {
            emitError(code: "error", message: error.localizedDescription, wantsJSON: fallbackWantsJSON)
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
            let parsed = try parseOptions(rest, valueFlags: [], boolFlags: ["--json"], helpText: helpText(for: "ping"))
            try rejectUnexpectedPositionals(parsed.positionals, max: 0)
            let response = try sendControlRequest(LocalControlRequest(action: LocalControlAction.ping.rawValue), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let ping = response.data?.ping {
                print("DevEnv \(ping.appVersion) (Build \(ping.appBuild)), PID \(ping.pid), Socket: \(ping.socketPath)")
            }

        case "status":
            try handleStatusOrList(rest, action: .status)

        case "list":
            try handleStatusOrList(rest, action: .list)

        case "workspace":
            try handleWorkspace(rest)

        case "project":
            try handleProject(rest)

        case "config":
            try handleConfig(rest)

        case "accounts":
            try handleAccounts(rest)

        case "start":
            try handleStartOrStop(rest, isStart: true)

        case "stop":
            try handleStartOrStop(rest, isStart: false)

        case "restart":
            try handleRestartOrWait(rest, action: .runRestart)

        case "wait":
            try handleRestartOrWait(rest, action: .runWait)

        case "close":
            try handleClose(rest)

        case "clear":
            try handleClear(rest)

        case "focus":
            try handleFocus(rest)

        case "open":
            try handleOpen(rest)

        case "logs":
            try handleLogs(rest)

        case "ports":
            let parsed = try parseOptions(rest, valueFlags: [], boolFlags: ["--json"], helpText: helpText(for: "ports"))
            try rejectUnexpectedPositionals(parsed.positionals, max: 0)
            let response = try sendControlRequest(LocalControlRequest(action: LocalControlAction.portsList.rawValue), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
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

    // MARK: - Status / List

    private func handleStatusOrList(_ rest: [String], action: LocalControlAction) throws {
        let parsed = try parseOptions(
            rest,
            valueFlags: ["--workspace", "--workspace-name", "--project", "--project-path", "--project-id", "--name", "--state"],
            boolFlags: ["--json", "--running", "--compact"],
            helpText: helpText(for: action == .status ? "status" : "list")
        )
        if parsed.values["--project"] != nil, parsed.values["--project-path"] != nil {
            throw CLIExitError.usage("不能同时指定 --project 与 --project-path")
        }
        try rejectUnexpectedPositionals(parsed.positionals, max: action == .status ? 1 : 0)
        let configID = action == .status ? parsed.positionals.first : nil
        let stateFilter = try parseStateFilter(parsed.values["--state"])
        let request = LocalControlRequest(
            action: action.rawValue,
            workspaceID: parsed.values["--workspace"],
            workspaceName: parsed.values["--workspace-name"],
            projectID: parsed.values["--project-id"],
            projectPath: parsed.values["--project-path"] ?? parsed.values["--project"],
            configurationID: configID,
            name: parsed.values["--name"],
            runningOnly: parsed.bools.contains("--running") ? true : nil,
            stateFilter: stateFilter,
            compact: parsed.bools.contains("--compact") ? true : nil
        )
        let response = try sendControlRequest(request, wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let status = response.data?.status {
            printStatus(status, compact: parsed.bools.contains("--compact"))
        }
    }

    // MARK: - Workspace

    private func handleWorkspace(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage(helpText(for: "workspace"))
        }
        if sub == "--help" || sub == "-h" {
            throw CLIExitError.help(helpText(for: "workspace"))
        }
        let rest = Array(tokens.dropFirst())
        switch sub {
        case "list":
            let parsed = try parseOptions(rest, valueFlags: [], boolFlags: ["--json"], helpText: helpText(for: "workspace"))
            try rejectUnexpectedPositionals(parsed.positionals, max: 0)
            let response = try sendControlRequest(LocalControlRequest(action: LocalControlAction.list.rawValue), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let workspaces = response.data?.status?.workspaces {
                for ws in workspaces {
                    print("\(ws.isSelected ? "*" : " ") \(ws.id)\t\(ws.name)\(formattedAccountsSuffix(ws.accounts))")
                }
            }

        case "create":
            let parsed = try parseOptions(rest, valueFlags: ["--name"], boolFlags: ["--json", "--no-reuse"], helpText: helpText(for: "workspace"))
            try rejectUnexpectedPositionals(parsed.positionals, max: parsed.values["--name"] != nil ? 0 : 1)
            guard let name = parsed.values["--name"] ?? parsed.positionals.first, !name.isEmpty else {
                throw CLIExitError.usage("用法：devenv workspace create --name <名称> [--no-reuse] [--json]")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.workspaceCreate.rawValue,
                name: name,
                reuseExisting: !parsed.bools.contains("--no-reuse")
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.workspaceMutation {
                let verb = mutation.created ? "已创建" : "已复用"
                print("\(verb)工作区：\(mutation.workspace.name) (\(mutation.workspace.id))")
                printMessages(warnings: mutation.warnings, hints: mutation.hints)
            }

        case "rename":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--workspace", "--id", "--name"],
                boolFlags: ["--json"],
                helpText: helpText(for: "workspace")
            )
            let hasExplicitWS = parsed.values["--workspace"] != nil || parsed.values["--id"] != nil
            try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitWS ? 0 : 1)
            let target = parsed.values["--workspace"] ?? parsed.values["--id"] ?? parsed.positionals.first
            guard let target, !target.isEmpty,
                  let newName = parsed.values["--name"], !newName.isEmpty else {
                throw CLIExitError.usage("用法：devenv workspace rename (<workspace-id|name> | --workspace <id|name>) --name <新名称> [--json]")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.workspaceRename.rawValue,
                workspaceID: target,
                name: newName
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.workspaceMutation {
                print("已重命名工作区：\(mutation.workspace.name) (\(mutation.workspace.id))")
            }

        default:
            throw CLIExitError.usage("未知 workspace 子命令：\(sub)\n\n\(helpText(for: "workspace"))")
        }
    }

    // MARK: - Project

    private func handleProject(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage(helpText(for: "project"))
        }
        if sub == "--help" || sub == "-h" {
            throw CLIExitError.help(helpText(for: "project"))
        }
        let rest = Array(tokens.dropFirst())
        switch sub {
        case "list":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--workspace", "--workspace-name", "--project", "--project-path", "--project-id"],
                boolFlags: ["--json"],
                helpText: helpText(for: "project")
            )
            if parsed.values["--project"] != nil, parsed.values["--project-path"] != nil {
                throw CLIExitError.usage("不能同时指定 --project 与 --project-path")
            }
            try rejectUnexpectedPositionals(parsed.positionals, max: 0)
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.list.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectID: parsed.values["--project-id"],
                projectPath: parsed.values["--project-path"] ?? parsed.values["--project"]
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let status = response.data?.status {
                let wsNames = Dictionary(uniqueKeysWithValues: status.workspaces.map { ($0.id, $0.name) })
                for proj in status.projects {
                    let wsName = wsNames[proj.workspaceID] ?? proj.workspaceID
                    let branch = proj.gitBranch.map { " [\($0)]" } ?? ""
                    let env = proj.environmentInjectionCommand.map { " | env: \($0)" } ?? ""
                    print("- \(proj.title) (\(proj.id)) @ \(wsName)\(branch) | \(proj.path) [\(proj.availability)]\(env)")
                }
            }

        case "add":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--path", "--project-path", "--workspace", "--workspace-name", "--title", "--env-injection"],
                boolFlags: ["--json", "--no-reuse"],
                helpText: helpText(for: "project")
            )
            let hasExplicitPath = parsed.values["--path"] != nil || parsed.values["--project-path"] != nil
            try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitPath ? 0 : 1)
            guard let path = parsed.values["--path"] ?? parsed.values["--project-path"] ?? parsed.positionals.first, !path.isEmpty else {
                throw CLIExitError.usage("用法：devenv project add --path <目录> [--workspace <id|name>] [--title <标题>] [--env-injection <cmd>] [--no-reuse] [--json]")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.projectAdd.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectPath: path,
                title: parsed.values["--title"],
                environmentInjectionCommand: parsed.values["--env-injection"],
                reuseExisting: !parsed.bools.contains("--no-reuse")
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.projectMutation {
                let verb = mutation.created ? "已添加" : "已复用"
                print("\(verb)项目：\(mutation.project.title) (\(mutation.project.id)) @ 工作区 \(mutation.workspace.name)")
                printMessages(warnings: mutation.warnings, hints: mutation.hints)
            }

        case "rename":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--project-id", "--project", "--project-path", "--workspace", "--workspace-name", "--title", "--name"],
                boolFlags: ["--json"],
                helpText: helpText(for: "project")
            )
            let hasExplicitProj = parsed.values["--project-id"] != nil || parsed.values["--project"] != nil || parsed.values["--project-path"] != nil
            try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitProj ? 0 : 1)
            let projectID = parsed.values["--project-id"] ?? parsed.values["--project"] ?? parsed.positionals.first
            let projectPath = parsed.values["--project-path"]
            let title = parsed.values["--title"] ?? parsed.values["--name"]
            guard (projectID != nil || projectPath != nil), let title, !title.isEmpty else {
                throw CLIExitError.usage("用法：devenv project rename (<project-id> | --project-id <id> | --project-path <path>) [--workspace <id|name>] --title <新名称> [--json]")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.projectRename.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectID: projectID,
                projectPath: projectPath,
                title: title
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.projectMutation {
                print("已重命名项目：\(mutation.project.title) (\(mutation.project.id))")
            }

        case "move":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--project-id", "--project", "--project-path", "--workspace", "--workspace-name", "--to-workspace"],
                boolFlags: ["--include-related", "--no-include-related", "--json"],
                helpText: helpText(for: "project")
            )
            if parsed.bools.contains("--include-related"), parsed.bools.contains("--no-include-related") {
                throw CLIExitError.usage("不能同时指定 --include-related 与 --no-include-related")
            }
            let hasExplicitProj = parsed.values["--project-id"] != nil || parsed.values["--project"] != nil || parsed.values["--project-path"] != nil
            try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitProj ? 0 : 1)
            let projectID = parsed.values["--project-id"] ?? parsed.values["--project"] ?? parsed.positionals.first
            let projectPath = parsed.values["--project-path"]
            guard (projectID != nil || projectPath != nil),
                  let targetWorkspace = parsed.values["--to-workspace"], !targetWorkspace.isEmpty else {
                throw CLIExitError.usage("用法：devenv project move (<project-id> | --project-id <id> | --project-path <path>) --to-workspace <id|name> [--no-include-related] [--json]")
            }
            let includeRelated: Bool? = parsed.bools.contains("--no-include-related") ? false : (parsed.bools.contains("--include-related") ? true : nil)
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.projectMove.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                targetWorkspaceID: targetWorkspace,
                projectID: projectID,
                projectPath: projectPath,
                includeRelated: includeRelated
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.projectMutation {
                print("已移动项目：\(mutation.project.title) (\(mutation.project.id)) -> 工作区 \(mutation.workspace.name)")
                printMessages(warnings: mutation.warnings, hints: mutation.hints)
            }

        case "env":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--project-id", "--project", "--project-path", "--workspace", "--workspace-name", "--command"],
                boolFlags: ["--clear", "--json"],
                helpText: helpText(for: "project")
            )
            let hasExplicitProj = parsed.values["--project-id"] != nil || parsed.values["--project"] != nil || parsed.values["--project-path"] != nil
            try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitProj ? 0 : 1)
            let projectID = parsed.values["--project-id"] ?? parsed.values["--project"] ?? parsed.positionals.first
            let projectPath = parsed.values["--project-path"]
            guard projectID != nil || projectPath != nil else {
                throw CLIExitError.usage("用法：devenv project env (--project-id <id> | --project-path <path>) (--command <cmd> | --clear) [--json]")
            }
            let clear = parsed.bools.contains("--clear")
            let command = parsed.values["--command"]
            guard clear || (command != nil) else {
                throw CLIExitError.usage("请指定 --command <cmd> 或 --clear")
            }
            if clear, command != nil {
                throw CLIExitError.usage("不能同时指定 --command 与 --clear")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.projectSetEnvInjection.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectID: projectID,
                projectPath: projectPath,
                environmentInjectionCommand: command,
                clearEnvironmentInjection: clear
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.projectMutation {
                print("已更新项目「\(mutation.project.title)」环境变量注入：\(mutation.project.environmentInjectionCommand ?? "<无>")")
            }

        default:
            throw CLIExitError.usage("未知 project 子命令：\(sub)\n\n\(helpText(for: "project"))")
        }
    }

    // MARK: - Config

    private func handleConfig(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage(helpText(for: "config"))
        }
        if sub == "--help" || sub == "-h" {
            throw CLIExitError.help(helpText(for: "config"))
        }
        let rest = Array(tokens.dropFirst())
        switch sub {
        case "create":
            let parsed = try parseOptions(
                rest,
                valueFlags: [
                    "--workspace", "--workspace-name", "--project", "--project-id", "--project-path",
                    "--name", "--command", "--cwd", "--web-url", "--auto-open-delay",
                    "--wait", "--wait-log",
                ],
                boolFlags: ["--auto-open", "--no-auto-open", "--no-reuse", "--start", "--json"],
                optionalValueFlags: ["--wait-port"],
                helpText: helpText(for: "config")
            )
            if parsed.bools.contains("--auto-open"), parsed.bools.contains("--no-auto-open") {
                throw CLIExitError.usage("不能同时指定 --auto-open 与 --no-auto-open")
            }
            if parsed.values["--project"] != nil, parsed.values["--project-id"] != nil {
                throw CLIExitError.usage("不能同时指定 --project 与 --project-id")
            }
            try rejectUnexpectedPositionals(parsed.positionals, max: 0)
            guard let name = parsed.values["--name"], !name.isEmpty,
                  let command = parsed.values["--command"], !command.isEmpty else {
                throw CLIExitError.usage("用法：devenv config create --name <名称> --command <命令> [--workspace <id|name>] [--project-id <id> | --project-path <path>] [--cwd <目录>] [--web-url <URL>] [--start] [--json]")
            }
            let autoOpenDelay = try parseStrictInt(parsed.values["--auto-open-delay"], flag: "--auto-open-delay", min: 0, max: 60)
            let waitSeconds = try parseStrictDouble(parsed.values["--wait"], flag: "--wait", min: 0, max: 60)
            let (waitPort, waitAnyPort) = try parseWaitPort(parsed)
            let autoOpen: Bool? = if parsed.bools.contains("--auto-open") {
                true
            } else if parsed.bools.contains("--no-auto-open") {
                false
            } else {
                nil
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.configCreate.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectID: parsed.values["--project-id"] ?? parsed.values["--project"],
                projectPath: parsed.values["--project-path"],
                name: name,
                command: command,
                workingDirectory: parsed.values["--cwd"],
                webURL: parsed.values["--web-url"],
                autoOpenWeb: autoOpen,
                autoOpenWebDelaySeconds: autoOpenDelay,
                startAfterCreate: parsed.bools.contains("--start") ? true : nil,
                reuseExisting: !parsed.bools.contains("--no-reuse"),
                waitSeconds: waitSeconds,
                waitPort: waitPort,
                waitAnyPort: waitAnyPort,
                waitLogPattern: parsed.values["--wait-log"]
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.configurationMutation {
                let verb = mutation.created ? "已创建" : "已复用"
                print("\(verb)运行配置：\(mutation.configuration.name) (\(mutation.configuration.id))\(formattedWebURLSuffix(mutation.configuration.webURL))")
                if let runResult = response.data?.runAction {
                    printRunAction(runResult)
                }
                printMessages(warnings: mutation.warnings, hints: mutation.hints)
            }

        case "update":
            let parsed = try parseOptions(
                rest,
                valueFlags: [
                    "--id", "--workspace", "--workspace-name", "--project", "--project-id", "--project-path",
                    "--name", "--command", "--cwd", "--web-url", "--auto-open-delay",
                ],
                boolFlags: ["--auto-open", "--no-auto-open", "--clear-web-url", "--clear-project", "--json"],
                helpText: helpText(for: "config")
            )
            if parsed.bools.contains("--auto-open"), parsed.bools.contains("--no-auto-open") {
                throw CLIExitError.usage("不能同时指定 --auto-open 与 --no-auto-open")
            }
            if parsed.bools.contains("--clear-web-url"), parsed.values["--web-url"] != nil {
                throw CLIExitError.usage("不能同时指定 --web-url 与 --clear-web-url")
            }
            if parsed.values["--project"] != nil, parsed.values["--project-id"] != nil {
                throw CLIExitError.usage("不能同时指定 --project 与 --project-id")
            }
            let hasProjectBind = parsed.values["--project-id"] != nil || parsed.values["--project"] != nil || parsed.values["--project-path"] != nil
            if parsed.bools.contains("--clear-project"), hasProjectBind {
                throw CLIExitError.usage("不能同时指定 --clear-project 与 --project-id/--project-path")
            }
            try rejectUnexpectedPositionals(parsed.positionals, max: parsed.values["--id"] != nil ? 0 : 1)
            guard let configID = parsed.values["--id"] ?? parsed.positionals.first, !configID.isEmpty else {
                throw CLIExitError.usage("用法：devenv config update (<config-id|name> | --id <config-id>) [--name <名称>] [--command <命令>] [--cwd <目录>] [--web-url <URL> | --clear-web-url] [--auto-open | --no-auto-open] [--auto-open-delay <秒>] [--project-id <id> | --clear-project] [--json]")
            }
            let autoOpenDelay = try parseStrictInt(parsed.values["--auto-open-delay"], flag: "--auto-open-delay", min: 0, max: 60)
            let autoOpen: Bool? = if parsed.bools.contains("--auto-open") {
                true
            } else if parsed.bools.contains("--no-auto-open") {
                false
            } else {
                nil
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.configUpdate.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectID: parsed.values["--project-id"] ?? parsed.values["--project"],
                projectPath: parsed.values["--project-path"],
                configurationID: configID,
                name: parsed.values["--name"],
                command: parsed.values["--command"],
                workingDirectory: parsed.values["--cwd"],
                webURL: parsed.values["--web-url"],
                clearWebURL: parsed.bools.contains("--clear-web-url") ? true : nil,
                clearProject: parsed.bools.contains("--clear-project") ? true : nil,
                autoOpenWeb: autoOpen,
                autoOpenWebDelaySeconds: autoOpenDelay
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.configurationMutation {
                print("已更新运行配置：\(mutation.configuration.name) (\(mutation.configuration.id))\(formattedWebURLSuffix(mutation.configuration.webURL))")
                printMessages(warnings: mutation.warnings, hints: mutation.hints)
            }

        case "move":
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--name", "--to-workspace"],
                boolFlags: ["--include-related", "--no-include-related", "--json"],
                helpText: helpText(for: "config")
            )
            if parsed.bools.contains("--include-related"), parsed.bools.contains("--no-include-related") {
                throw CLIExitError.usage("不能同时指定 --include-related 与 --no-include-related")
            }
            let hasExplicitCfg = parsed.values["--id"] != nil || parsed.values["--name"] != nil
            try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitCfg ? 0 : 1)
            let configID = parsed.values["--id"] ?? parsed.positionals.first
            guard (configID != nil || parsed.values["--name"] != nil),
                  let targetWorkspace = parsed.values["--to-workspace"], !targetWorkspace.isEmpty else {
                throw CLIExitError.usage("用法：devenv config move (<config-id|name> | --id <id> | --name <name>) --to-workspace <id|name> [--no-include-related] [--json]")
            }
            let includeRelated: Bool? = parsed.bools.contains("--no-include-related") ? false : (parsed.bools.contains("--include-related") ? true : nil)
            let response = try sendControlRequest(LocalControlRequest(
                action: LocalControlAction.configMove.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                targetWorkspaceID: targetWorkspace,
                projectID: parsed.values["--project-id"],
                projectPath: parsed.values["--project-path"],
                configurationID: configID,
                name: parsed.values["--name"],
                includeRelated: includeRelated
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.configurationMutation {
                print("已移动运行配置：\(mutation.configuration.name) (\(mutation.configuration.id)) -> 工作区 \(mutation.configuration.workspaceName)")
                printMessages(warnings: mutation.warnings, hints: mutation.hints)
            }

        case "disable", "enable":
            let isEnable = (sub == "enable")
            let parsed = try parseOptions(
                rest,
                valueFlags: ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--name"],
                boolFlags: ["--json"],
                helpText: helpText(for: "config")
            )
            let hasExplicitCfg = parsed.values["--id"] != nil || parsed.values["--name"] != nil
            try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitCfg ? 0 : 1)
            let configID = parsed.values["--id"] ?? parsed.positionals.first
            guard configID != nil || parsed.values["--name"] != nil else {
                throw CLIExitError.usage("用法：devenv config \(sub) (<config-id|name> | --id <id> | --name <name> [--workspace <id|name>]) [--json]")
            }
            let response = try sendControlRequest(LocalControlRequest(
                action: (isEnable ? LocalControlAction.configEnable : LocalControlAction.configDisable).rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectID: parsed.values["--project-id"],
                projectPath: parsed.values["--project-path"],
                configurationID: configID,
                name: parsed.values["--name"]
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let mutation = response.data?.configurationMutation {
                print("已\(isEnable ? "启用" : "禁用")运行配置：\(mutation.configuration.name) (\(mutation.configuration.id))")
            }

        default:
            throw CLIExitError.usage("未知 config 子命令：\(sub)\n\n\(helpText(for: "config"))")
        }
    }

    // MARK: - Accounts

    private func handleAccounts(_ tokens: [String]) throws {
        let parsed = try parseOptions(
            tokens,
            valueFlags: ["--workspace", "--workspace-name", "--project", "--project-path", "--project-id", "--config", "--account"],
            boolFlags: ["--reveal", "--json"],
            helpText: helpText(for: "accounts")
        )
        let usage = "用法：devenv accounts (<workspace-id|name> | --workspace <id|name> | --project-path <path> | --project-id <id> | --config <config-id>) [--account <id|label>] [--reveal] [--json]"
        guard parsed.positionals.count <= 1 else {
            throw CLIExitError.usage(usage)
        }
        if parsed.values["--project"] != nil, parsed.values["--project-path"] != nil {
            throw CLIExitError.usage("不能同时指定 --project 与 --project-path")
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
        let projectPath = try validatedOptionalFlag("--project-path", label: "项目路径")
            ?? (try validatedOptionalFlag("--project", label: "项目路径"))
        let projectID = try validatedOptionalFlag("--project-id", label: "项目 ID")
        let configID = try validatedOptionalFlag("--config", label: "运行配置 ID")
        let accountQuery = try validatedOptionalFlag("--account", label: "账号过滤条件")

        guard workspaceID != nil || workspaceName != nil || projectPath != nil || projectID != nil || configID != nil else {
            throw CLIExitError.usage(usage)
        }

        let response = try sendControlRequest(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            workspaceID: workspaceID,
            workspaceName: workspaceName,
            projectID: projectID,
            projectPath: projectPath,
            configurationID: configID,
            accountQuery: accountQuery,
            revealCredentials: parsed.bools.contains("--reveal")
        ), wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let accounts = response.data?.accounts {
            printAccounts(accounts)
        }
    }

    // MARK: - Run Lifecycle (Single + Workspace Batch + Wait / Close / Clear / Focus / Open / Logs)

    private func handleStartOrStop(_ tokens: [String], isStart: Bool) throws {
        let cmdName = isStart ? "start" : "stop"
        let valueFlags: Set<String> = isStart
            ? ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--project", "--name", "--wait", "--wait-log"]
            : ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--project", "--name", "--wait"]
        let boolFlags: Set<String> = ["--all", "--yes", "-y", "--json"]
        let optionalValueFlags: Set<String> = isStart ? ["--wait-port"] : []

        let parsed = try parseOptions(
            tokens,
            valueFlags: valueFlags,
            boolFlags: boolFlags,
            optionalValueFlags: optionalValueFlags,
            helpText: helpText(for: cmdName)
        )
        if parsed.values["--project"] != nil, parsed.values["--project-path"] != nil {
            throw CLIExitError.usage("不能同时指定 --project 与 --project-path")
        }

        let configID = parsed.values["--id"] ?? parsed.positionals.first
        let configName = parsed.values["--name"]
        let hasWorkspace = parsed.values["--workspace"] != nil || parsed.values["--workspace-name"] != nil
        let wantsAll = parsed.bools.contains("--all")
        let hasExplicitTarget = parsed.values["--id"] != nil || configName != nil || wantsAll
        try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitTarget ? 0 : 1)
        let waitSeconds = try parseStrictDouble(parsed.values["--wait"], flag: "--wait", min: 0, max: 60)

        // Workspace batch mode when no single config target is given (or --all is specified).
        if (configID == nil && configName == nil) || wantsAll {
            guard configID == nil && configName == nil else {
                throw CLIExitError.usage("批量模式（--all）不能同时指定单个运行配置")
            }
            guard hasWorkspace else {
                throw CLIExitError.usage(helpText(for: cmdName))
            }
            if isStart && (parsed.bools.contains("--wait-port") || parsed.values["--wait-log"] != nil) {
                throw CLIExitError.usage("批量启动暂不支持 --wait-port / --wait-log，请针对单个服务使用或使用 --wait <秒>")
            }
            let action: LocalControlAction = isStart ? .runBatchStart : .runBatchStop
            let confirmed = parsed.bools.contains("--yes") || parsed.bools.contains("-y")
            let response = try sendControlRequest(LocalControlRequest(
                action: action.rawValue,
                workspaceID: parsed.values["--workspace"],
                workspaceName: parsed.values["--workspace-name"],
                projectID: parsed.values["--project-id"],
                projectPath: parsed.values["--project-path"] ?? parsed.values["--project"],
                waitSeconds: waitSeconds,
                confirmed: confirmed ? true : nil
            ), wantsJSON: parsed.wantsJSON)
            if parsed.wantsJSON {
                try printEncodable(response)
            } else if let batch = response.data?.batchRun {
                printBatchRun(batch)
            }
            return
        }

        let (waitPort, waitAnyPort) = isStart ? try parseWaitPort(parsed) : (nil, nil)
        let response = try sendControlRequest(LocalControlRequest(
            action: (isStart ? LocalControlAction.runStart : LocalControlAction.runStop).rawValue,
            workspaceID: parsed.values["--workspace"],
            workspaceName: parsed.values["--workspace-name"],
            projectID: parsed.values["--project-id"],
            projectPath: parsed.values["--project-path"] ?? parsed.values["--project"],
            configurationID: configID,
            name: configName,
            waitSeconds: waitSeconds,
            waitPort: waitPort,
            waitAnyPort: waitAnyPort,
            waitLogPattern: isStart ? parsed.values["--wait-log"] : nil
        ), wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let result = response.data?.runAction {
            printRunAction(result)
        }
    }

    private func handleRestartOrWait(_ tokens: [String], action: LocalControlAction) throws {
        let cmdName = action == .runRestart ? "restart" : "wait"
        let parsed = try parseOptions(
            tokens,
            valueFlags: ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--project", "--name", "--wait", "--wait-log"],
            boolFlags: ["--json"],
            optionalValueFlags: ["--wait-port"],
            helpText: helpText(for: cmdName)
        )
        if parsed.values["--project"] != nil, parsed.values["--project-path"] != nil {
            throw CLIExitError.usage("不能同时指定 --project 与 --project-path")
        }
        let hasExplicitTarget = parsed.values["--id"] != nil || parsed.values["--name"] != nil
        try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitTarget ? 0 : 1)
        let configID = parsed.values["--id"] ?? parsed.positionals.first
        guard configID != nil || parsed.values["--name"] != nil else {
            throw CLIExitError.usage(helpText(for: cmdName))
        }
        let waitSeconds = try parseStrictDouble(parsed.values["--wait"], flag: "--wait", min: 0, max: 60)
        let (waitPort, waitAnyPort) = try parseWaitPort(parsed)
        let response = try sendControlRequest(LocalControlRequest(
            action: action.rawValue,
            workspaceID: parsed.values["--workspace"],
            workspaceName: parsed.values["--workspace-name"],
            projectID: parsed.values["--project-id"],
            projectPath: parsed.values["--project-path"] ?? parsed.values["--project"],
            configurationID: configID,
            name: parsed.values["--name"],
            waitSeconds: waitSeconds,
            waitPort: waitPort,
            waitAnyPort: waitAnyPort,
            waitLogPattern: parsed.values["--wait-log"]
        ), wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let result = response.data?.runAction {
            printRunAction(result)
        }
    }

    private func handleClose(_ tokens: [String]) throws {
        let parsed = try parseOptions(
            tokens,
            valueFlags: ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--project", "--name", "--wait"],
            boolFlags: ["--force", "--json"],
            helpText: helpText(for: "close")
        )
        let hasExplicitTarget = parsed.values["--id"] != nil || parsed.values["--name"] != nil
        try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitTarget ? 0 : 1)
        let configID = parsed.values["--id"] ?? parsed.positionals.first
        guard configID != nil || parsed.values["--name"] != nil else {
            throw CLIExitError.usage(helpText(for: "close"))
        }
        let waitSeconds = try parseStrictDouble(parsed.values["--wait"], flag: "--wait", min: 0, max: 60)
        let response = try sendControlRequest(LocalControlRequest(
            action: LocalControlAction.runClose.rawValue,
            workspaceID: parsed.values["--workspace"],
            workspaceName: parsed.values["--workspace-name"],
            projectID: parsed.values["--project-id"],
            projectPath: parsed.values["--project-path"] ?? parsed.values["--project"],
            configurationID: configID,
            name: parsed.values["--name"],
            waitSeconds: waitSeconds,
            force: parsed.bools.contains("--force") ? true : nil
        ), wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let result = response.data?.runAction {
            printRunAction(result)
        }
    }

    private func handleClear(_ tokens: [String]) throws {
        let parsed = try parseOptions(
            tokens,
            valueFlags: ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--project", "--name"],
            boolFlags: ["--json"],
            helpText: helpText(for: "clear")
        )
        let hasExplicitTarget = parsed.values["--id"] != nil || parsed.values["--name"] != nil
        try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitTarget ? 0 : 1)
        let configID = parsed.values["--id"] ?? parsed.positionals.first
        guard configID != nil || parsed.values["--name"] != nil else {
            throw CLIExitError.usage(helpText(for: "clear"))
        }
        let response = try sendControlRequest(LocalControlRequest(
            action: LocalControlAction.runClear.rawValue,
            workspaceID: parsed.values["--workspace"],
            workspaceName: parsed.values["--workspace-name"],
            projectID: parsed.values["--project-id"],
            projectPath: parsed.values["--project-path"] ?? parsed.values["--project"],
            configurationID: configID,
            name: parsed.values["--name"]
        ), wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let result = response.data?.runAction {
            printRunAction(result)
        }
    }

    private func handleFocus(_ tokens: [String]) throws {
        let parsed = try parseOptions(
            tokens,
            valueFlags: ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--project", "--name"],
            boolFlags: ["--inspector", "--json"],
            helpText: helpText(for: "focus")
        )
        let hasExplicitTarget = parsed.values["--id"] != nil || parsed.values["--name"] != nil
        try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitTarget ? 0 : 1)
        let configID = parsed.values["--id"] ?? parsed.positionals.first
        guard configID != nil || parsed.values["--name"] != nil else {
            throw CLIExitError.usage(helpText(for: "focus"))
        }
        let response = try sendControlRequest(LocalControlRequest(
            action: LocalControlAction.runFocus.rawValue,
            workspaceID: parsed.values["--workspace"],
            workspaceName: parsed.values["--workspace-name"],
            projectID: parsed.values["--project-id"],
            projectPath: parsed.values["--project-path"] ?? parsed.values["--project"],
            configurationID: configID,
            name: parsed.values["--name"],
            openInspector: parsed.bools.contains("--inspector") ? true : nil
        ), wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let result = response.data?.runAction {
            printRunAction(result)
        }
    }

    private func handleOpen(_ tokens: [String]) throws {
        let parsed = try parseOptions(
            tokens,
            valueFlags: ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--project", "--name"],
            boolFlags: ["--json"],
            helpText: helpText(for: "open")
        )
        let hasExplicitTarget = parsed.values["--id"] != nil || parsed.values["--name"] != nil
        try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitTarget ? 0 : 1)
        let configID = parsed.values["--id"] ?? parsed.positionals.first
        guard configID != nil || parsed.values["--name"] != nil else {
            throw CLIExitError.usage(helpText(for: "open"))
        }
        let response = try sendControlRequest(LocalControlRequest(
            action: LocalControlAction.runOpen.rawValue,
            workspaceID: parsed.values["--workspace"],
            workspaceName: parsed.values["--workspace-name"],
            projectID: parsed.values["--project-id"],
            projectPath: parsed.values["--project-path"] ?? parsed.values["--project"],
            configurationID: configID,
            name: parsed.values["--name"]
        ), wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let result = response.data?.runAction {
            print("已打开关联网页：\(result.openedURL ?? result.configuration.webURL ?? "") [\(result.configuration.name)]")
            printMessages(warnings: result.warnings, hints: result.hints)
        }
    }

    private func handleLogs(_ tokens: [String]) throws {
        let parsed = try parseOptions(
            tokens,
            valueFlags: ["--id", "--workspace", "--workspace-name", "--project-id", "--project-path", "--project", "--name", "--tail", "--grep"],
            boolFlags: ["--since-current-run", "--json"],
            helpText: helpText(for: "logs")
        )
        let hasExplicitTarget = parsed.values["--id"] != nil || parsed.values["--name"] != nil
        try rejectUnexpectedPositionals(parsed.positionals, max: hasExplicitTarget ? 0 : 1)
        let configID = parsed.values["--id"] ?? parsed.positionals.first
        guard configID != nil || parsed.values["--name"] != nil else {
            throw CLIExitError.usage(helpText(for: "logs"))
        }
        let tailLines = try parseStrictInt(parsed.values["--tail"], flag: "--tail", min: 1, max: 5000)
        let response = try sendControlRequest(LocalControlRequest(
            action: LocalControlAction.runLogs.rawValue,
            workspaceID: parsed.values["--workspace"],
            workspaceName: parsed.values["--workspace-name"],
            projectID: parsed.values["--project-id"],
            projectPath: parsed.values["--project-path"] ?? parsed.values["--project"],
            configurationID: configID,
            name: parsed.values["--name"],
            tailLines: tailLines,
            grepPattern: parsed.values["--grep"],
            sinceCurrentRun: parsed.bools.contains("--since-current-run") ? true : nil
        ), wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let logs = response.data?.logs {
            let scope = logs.sinceCurrentRun == true ? "，仅本次执行" : ""
            let matchSuffix = logs.matchedLines.map { "，命中 \($0) 行" } ?? ""
            print("[\(logs.name)] 状态：\(logs.statusTitle)（总行数：\(logs.totalLines)\(matchSuffix)\(scope)）")
            if !logs.output.isEmpty {
                print(logs.output)
            }
        }
    }

    // MARK: - Port

    private func handlePort(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage(helpText(for: "port"))
        }
        if sub == "--help" || sub == "-h" {
            throw CLIExitError.help(helpText(for: "port"))
        }
        let rest = Array(tokens.dropFirst())
        guard sub == "find" else {
            throw CLIExitError.usage("未知 port 子命令：\(sub)\n\n\(helpText(for: "port"))")
        }
        let parsed = try parseOptions(
            rest,
            valueFlags: ["--prefer", "--start", "--end", "--exclude"],
            boolFlags: ["--json"],
            helpText: helpText(for: "port")
        )
        try rejectUnexpectedPositionals(parsed.positionals, max: 0)
        let prefer = try parseStrictInt(parsed.values["--prefer"], flag: "--prefer", min: 1, max: 65535)
        let start = try parseStrictInt(parsed.values["--start"], flag: "--start", min: 1, max: 65535)
        let end = try parseStrictInt(parsed.values["--end"], flag: "--end", min: 1, max: 65535)
        if let start, let end, start > end {
            throw CLIExitError.usage("--start (\(start)) 不能大于 --end (\(end))")
        }
        let exclude = try parseStrictPortList(parsed.values["--exclude"], flag: "--exclude")
        let response = try sendControlRequest(LocalControlRequest(
            action: LocalControlAction.portsRecommend.rawValue,
            preferredPort: prefer,
            rangeStart: start,
            rangeEnd: end,
            excludePorts: exclude
        ), wantsJSON: parsed.wantsJSON)
        if parsed.wantsJSON {
            try printEncodable(response)
        } else if let rec = response.data?.portRecommendation {
            print("推荐空闲端口：\(rec.recommendedPort)")
            if let conflict = rec.preferredPortConflict {
                let kind = conflict.hasExternalProcess ? "包含非 DevEnv 外部进程（请勿强杀）" : "由 DevEnv 配置占用"
                print("首选端口 \(conflict.port) 冲突（\(conflict.sources.joined(separator: ", "))，\(kind)）")
            }
        }
    }

    // MARK: - Skill

    private func handleSkill(_ tokens: [String]) throws {
        guard let sub = tokens.first else {
            throw CLIExitError.usage(helpText(for: "skill"))
        }
        if sub == "--help" || sub == "-h" {
            throw CLIExitError.help(helpText(for: "skill"))
        }
        let rest = Array(tokens.dropFirst())
        let parsed = try parseOptions(rest, valueFlags: [], boolFlags: ["--force", "--json"], helpText: helpText(for: "skill"))
        try rejectUnexpectedPositionals(parsed.positionals, max: 0)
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
            throw CLIExitError.usage("未知 skill 子命令：\(sub)\n\n\(helpText(for: "skill"))")
        }

        if parsed.wantsJSON {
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

    private func sendControlRequest(_ request: LocalControlRequest, wantsJSON: Bool) throws -> LocalControlResponse {
        let socketPath = LocalControlConfiguration.defaultSocketURL(environment: environment).path
        let effectiveWait: Double = if let explicit = request.waitSeconds {
            min(max(explicit, 0), 60.0)
        } else if request.waitPort != nil
            || request.waitAnyPort == true
            || request.waitLogPattern != nil
            || request.action == LocalControlAction.runWait.rawValue {
            15.0
        } else {
            0
        }
        let timeoutSeconds = max(
            LocalControlConfiguration.defaultClientTimeoutSeconds,
            effectiveWait + 15.0
        )
        do {
            let response = try LocalControlSocketIO.send(request, to: socketPath, timeoutSeconds: timeoutSeconds)
            return try unwrapResponse(response, wantsJSON: wantsJSON)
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
            return try unwrapResponse(response, wantsJSON: wantsJSON)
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

    private func unwrapResponse(_ response: LocalControlResponse, wantsJSON: Bool) throws -> LocalControlResponse {
        if response.ok { return response }
        if wantsJSON {
            try printEncodable(response)
            Darwin.exit(1)
        }
        let err = response.error
        var msg = err?.message ?? "DevEnv 控制请求失败"
        if let hints = err?.hints, !hints.isEmpty {
            msg += "\n提示：\n" + hints.map { "  - \($0)" }.joined(separator: "\n")
        }
        throw CLIExitError.runtime(msg)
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

    // MARK: - Option Parsing & Strict Validation

    private struct ParsedOptions {
        let values: [String: String]
        let bools: Set<String>
        let positionals: [String]
        var wantsJSON: Bool { bools.contains("--json") }
    }

    private func parseOptions(
        _ tokens: [String],
        valueFlags: Set<String>,
        boolFlags: Set<String>,
        optionalValueFlags: Set<String> = [],
        helpText: String
    ) throws -> ParsedOptions {
        var values: [String: String] = [:]
        var bools = Set<String>()
        var positionals: [String] = []
        var index = 0
        var endOfOptions = false

        while index < tokens.count {
            let token = tokens[index]
            if endOfOptions {
                positionals.append(token)
                index += 1
                continue
            }
            if token == "--" {
                endOfOptions = true
                index += 1
                continue
            }
            if token == "--help" || token == "-h" {
                throw CLIExitError.help(helpText)
            }

            // Support --flag=value syntax for valueFlags and optionalValueFlags (and reject on boolFlags).
            if token.hasPrefix("--"), let eqIndex = token.firstIndex(of: "=") {
                let flag = String(token[..<eqIndex])
                let val = String(token[token.index(after: eqIndex)...])
                if valueFlags.contains(flag) {
                    values[flag] = val
                    index += 1
                    continue
                } else if optionalValueFlags.contains(flag) {
                    bools.insert(flag)
                    values[flag] = val
                    index += 1
                    continue
                } else if boolFlags.contains(flag) {
                    throw CLIExitError.usage("开关参数 \(flag) 不接受值（收到：\(token)）")
                } else {
                    throw CLIExitError.usage("未知参数：\(flag)")
                }
            }

            if valueFlags.contains(token) {
                guard index + 1 < tokens.count else {
                    throw CLIExitError.usage("参数 \(token) 缺少值")
                }
                values[token] = tokens[index + 1]
                index += 2
            } else if optionalValueFlags.contains(token) {
                bools.insert(token)
                if index + 1 < tokens.count {
                    let next = tokens[index + 1]
                    if !next.hasPrefix("-"), next.allSatisfy(\.isNumber), !next.isEmpty {
                        values[token] = next
                        index += 2
                        continue
                    }
                }
                index += 1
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

    private func rejectUnexpectedPositionals(_ positionals: [String], max: Int) throws {
        guard positionals.count <= max else {
            let extra = positionals.dropFirst(max).joined(separator: " ")
            throw CLIExitError.usage("存在多余的位置参数：\(extra)")
        }
    }

    private func parseStrictInt(_ raw: String?, flag: String, min: Int? = nil, max: Int? = nil) throws -> Int? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Int(trimmed) else {
            throw CLIExitError.usage("参数 \(flag) 需要整数值，收到：\(raw)")
        }
        if let min, value < min {
            throw CLIExitError.usage("参数 \(flag) 不能小于 \(min)，收到：\(value)")
        }
        if let max, value > max {
            throw CLIExitError.usage("参数 \(flag) 不能大于 \(max)，收到：\(value)")
        }
        return value
    }

    private func parseStrictDouble(_ raw: String?, flag: String, min: Double? = nil, max: Double? = nil) throws -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Double(trimmed), value.isFinite else {
            throw CLIExitError.usage("参数 \(flag) 需要数值，收到：\(raw)")
        }
        if let min, value < min {
            throw CLIExitError.usage("参数 \(flag) 不能小于 \(min)，收到：\(value)")
        }
        if let max, value > max {
            throw CLIExitError.usage("参数 \(flag) 不能大于 \(max)，收到：\(value)")
        }
        return value
    }

    private func parseStrictPortList(_ raw: String?, flag: String) throws -> [Int]? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIExitError.usage("参数 \(flag) 不能为空，需提供逗号分隔的端口号（如 3000,3001）")
        }
        let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
        var ports: [Int] = []
        for part in parts {
            let item = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty, let port = Int(item), (1...65535).contains(port) else {
                throw CLIExitError.usage("参数 \(flag) 包含无效端口号：\(part)")
            }
            ports.append(port)
        }
        return ports
    }

    private func parseWaitPort(_ parsed: ParsedOptions) throws -> (port: Int?, anyPort: Bool?) {
        guard parsed.bools.contains("--wait-port") else { return (nil, nil) }
        if let raw = parsed.values["--wait-port"] {
            let port = try parseStrictInt(raw, flag: "--wait-port", min: 1, max: 65535)
            return (port, nil)
        }
        return (nil, true)
    }

    private func parseStateFilter(_ raw: String?) throws -> [String]? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIExitError.usage("参数 --state 不能为空")
        }
        let items = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !items.isEmpty else {
            throw CLIExitError.usage("参数 --state 不能为空")
        }
        return items
    }

    // MARK: - Formatting & Output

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

    private func printMessages(warnings: [String]?, hints: [String]?) {
        for warning in warnings ?? [] {
            print("⚠ \(warning)")
        }
        for hint in hints ?? [] {
            print("💡 \(hint)")
        }
    }

    private func printRunAction(_ result: LocalControlRunActionPayload) {
        let cfg = result.configuration
        let webSuffix = formattedWebURLSuffix(cfg.webURL)
        let ports = cfg.listeners.map { "\($0.address):\($0.port)" }.joined(separator: ", ")
        let portsSuffix = ports.isEmpty ? "" : " | 监听: \(ports)"
        var waitSuffix = ""
        if let satisfied = result.waitSatisfied {
            if satisfied {
                if let port = result.matchedPort {
                    waitSuffix = " | 已就绪(:\(port))"
                } else if let reason = result.waitReason {
                    waitSuffix = " | 已就绪(\(reason))"
                }
            } else {
                let reason = result.waitTimedOut == true ? "超时" : (result.waitReason ?? "未就绪")
                waitSuffix = " | ⚠ 等待未就绪(\(reason))"
            }
        }
        print("[\(cfg.name)] \(result.action) -> \(cfg.statusTitle)\(webSuffix)\(portsSuffix)\(waitSuffix)")
        printMessages(warnings: result.warnings, hints: result.hints)
    }

    private func printBatchRun(_ batch: LocalControlBatchRunPayload) {
        print("[工作区: \(batch.workspaceName)] \(batch.action) 完成：总计 \(batch.totalCount)，成功 \(batch.succeededCount)，跳过 \(batch.skippedCount)，失败 \(batch.failedCount)")
        for item in batch.results {
            let msg = item.message.map { " | \($0)" } ?? ""
            print("  - [\(item.outcome)] \(item.name) (\(item.configurationID)) -> \(item.statusTitle)\(msg)")
        }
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

    private func printStatus(_ status: LocalControlStatusPayload, compact: Bool = false) {
        if !compact || !status.workspaces.isEmpty {
            print("工作区（\(status.workspaces.count)）：")
            for ws in status.workspaces {
                print("  \(ws.isSelected ? "*" : "-") \(ws.name) [\(ws.id)]\(formattedAccountsSuffix(ws.accounts))")
            }
        }
        if !compact || !status.projects.isEmpty {
            print("项目（\(status.projects.count)）：")
            for proj in status.projects {
                let branch = proj.gitBranch.map { " [\($0)]" } ?? ""
                print("  - \(proj.title) [\(proj.id)] \(proj.path)\(branch)")
            }
        }
        print("运行配置（\(status.configurations.count)）：")
        for cfg in status.configurations {
            let webSuffix = formattedWebURLSuffix(cfg.webURL)
            let listeners = cfg.listeners.map { "\($0.address):\($0.port)" }.joined(separator: ",")
            let listenersSuffix = listeners.isEmpty ? "" : " | 监听: \(listeners)"
            let disabledSuffix = cfg.isEnabled ? "" : " [已禁用]"
            let invalidSuffix = cfg.hasInvalidProjectAssociation == true ? " [项目关联已失效]" : ""
            print("  - [\(cfg.statusTitle)] \(cfg.name) (\(cfg.id))\(disabledSuffix)\(invalidSuffix) | 工作区: \(cfg.workspaceName) | 命令: \(cfg.command)\(webSuffix)\(listenersSuffix)")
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

    private func emitError(code: String, message: String, wantsJSON: Bool) {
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

    private func printHelp(for topic: String?) {
        guard let topic, !topic.isEmpty else {
            printUsage()
            return
        }
        print(helpText(for: topic))
    }

    private func helpText(for topic: String) -> String {
        switch topic {
        case "ping":
            return "用法：devenv ping [--json]\n检查 DevEnv 本地控制服务连通性与版本信息。"
        case "status", "list":
            return """
            用法：devenv \(topic) \(topic == "status" ? "[config-id] " : "")[--workspace <id|name>] [--project-path <path>] [--project-id <id>] [--name <name>] [--running] [--state <states>] [--compact] [--json]
            说明：
              --state <states>   按状态筛选，逗号分隔（running/ready/failed/live/inactive/stopped/exited/launchFailed/stopFailed/restartFailed）
              --compact          精简无关的空闲工作区与项目输出
              --project <path>   向后兼容别名，等同 --project-path
            """
        case "workspace":
            return """
            用法：
              devenv workspace list [--json]
              devenv workspace create --name <name> [--no-reuse] [--json]
              devenv workspace rename (<workspace-id|name> | --workspace <id|name>) --name <new-name> [--json]
            """
        case "project":
            return """
            用法：
              devenv project list [--workspace <id|name>] [--project-path <path>] [--json]
              devenv project add --path <dir> [--workspace <id|name>] [--title <title>] [--env-injection <cmd>] [--no-reuse] [--json]
              devenv project rename (<project-id> | --project-id <id> | --project-path <path>) [--workspace <id|name>] --title <title> [--json]
              devenv project move (<project-id> | --project-id <id> | --project-path <path>) --to-workspace <id|name> [--no-include-related] [--json]
              devenv project env (--project-id <id> | --project-path <path>) (--command <cmd> | --clear) [--json]
            """
        case "config":
            return """
            用法：
              devenv config create --name <name> --command <cmd> [--workspace <id|name>] [--project-id <id> | --project-path <path>] [--cwd <dir>] [--web-url <url>] [--auto-open] [--auto-open-delay <0-60>] [--start] [--wait <sec>] [--wait-port [port]] [--wait-log <regex>] [--no-reuse] [--json]
              devenv config update (<config-id|name> | --id <id>) [--name <new-name>] [--command <cmd>] [--cwd <dir>] [--web-url <url> | --clear-web-url] [--auto-open | --no-auto-open] [--auto-open-delay <0-60>] [--project-id <id> | --project-path <path> | --clear-project] [--json]
              devenv config move (<target> | --id <id> | --name <name>) [--workspace <id|name>] --to-workspace <id|name> [--no-include-related] [--json]
              devenv config disable (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--json]
              devenv config enable (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--json]
            注意：CLI 不开放删除持久化记录，请使用 disable 停用或在 DevEnv 界面删除。
            """
        case "accounts":
            return """
            用法：devenv accounts (<workspace-id|name> | --workspace <id|name> | --project-path <path> | --project-id <id> | --config <config-id>) [--account <id|label>] [--reveal] [--json]
            说明：仅只读查询工作区关联账号；默认脱敏，仅显式传 --reveal 且设置允许时返回明文密码。
            """
        case "start":
            return """
            用法：
              单项启动：devenv start (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--project-path <path> | --project-id <id>] [--wait <0-60>] [--wait-port [port]] [--wait-log <regex>] [--json]
              工作区批量：devenv start --workspace <id|name> [--project-path <path> | --project-id <id>] [--all] [--yes] [--wait <0-60>] [--json]
            说明：批量启动超过 5 个配置须显式传 --yes；默认后台静默执行不抢焦点。
            """
        case "stop":
            return """
            用法：
              单项停止：devenv stop (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--project-path <path> | --project-id <id>] [--wait <0-60>] [--json]
              工作区批量：devenv stop --workspace <id|name> [--project-path <path> | --project-id <id>] [--all] [--yes] [--wait <0-60>] [--json]
            """
        case "restart":
            return """
            用法：devenv restart (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--project-path <path> | --project-id <id>] [--wait <0-60>] [--wait-port [port]] [--wait-log <regex>] [--json]
            """
        case "wait":
            return """
            用法：devenv wait (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--project-path <path> | --project-id <id>] [--wait <0-60>] [--wait-port [port]] [--wait-log <regex>] [--json]
            说明：等待服务就绪（上限 60 秒），遇退出或失败立即早退。
            """
        case "close":
            return """
            用法：devenv close (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--force] [--wait <0-60>] [--json]
            说明：默认仅允许关闭非运行态会话（ready/stopped/exited/failed）；运行中须先 stop 或传 --force 仅关闭 DevEnv 托管会话。
            """
        case "clear":
            return "用法：devenv clear (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--json]\n清空目标运行配置的终端输出缓冲区。"
        case "focus":
            return "用法：devenv focus (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--inspector] [--json]\n显式激活 DevEnv 主窗口并聚焦该服务终端（保留当前分屏/导播台布局）。"
        case "open":
            return "用法：devenv open (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--json]\n在默认浏览器中打开目标运行配置的关联网页（webURL）。"
        case "logs":
            return """
            用法：devenv logs (<target> | --id <id> | --name <name>) [--workspace <id|name>] [--project-path <path> | --project-id <id>] [--tail <1-5000>] [--grep <regex>] [--since-current-run] [--json]
            """
        case "ports":
            return "用法：devenv ports [--json]\n查看本机实时 TCP 监听（含 DevEnv 确证归属）与已保存配置声明端口。"
        case "port":
            return "用法：devenv port find [--prefer <port>] [--start <port>] [--end <port>] [--exclude <p1,p2>] [--json]\n基于双源查重推荐空闲端口（绝不强杀外部进程）。"
        case "skill":
            return "用法：devenv skill <status|install|uninstall> [--force] [--json]\n管理 DevEnv 内置 Agent SKILL 同步与 CLI 软链。"
        default:
            return fullUsageText()
        }
    }

    private func printUsage() {
        print(fullUsageText())
    }

    private func fullUsageText() -> String {
        """
        DevEnv CLI — 统一管理长期常驻的本地开发服务（dev server / API / worker）
        注意：DevEnv 不用于运行一次性配置；一次性测试、探测、诊断、构建或短命令请直接在前台终端运行，不要创建 DevEnv 运行配置。

        用法：
          devenv ping [--json]
          devenv version [--json]
          devenv status [config-id] [--workspace <id|name>] [--project-path <path>] [--project-id <id>] [--name <name>] [--running] [--state <states>] [--compact] [--json]
          devenv list [--workspace <id|name>] [--project-path <path>] [--project-id <id>] [--name <name>] [--running] [--state <states>] [--compact] [--json]
          devenv workspace <list|create|rename> ...
          devenv project <list|add|rename|move|env> ...
          devenv config <create|update|move|disable|enable> ...
          devenv accounts (<workspace-id|name> | --workspace <id|name> | --project-path <path> | --project-id <id> | --config <config-id>) [--account <id|label>] [--reveal] [--json]
          devenv start (<target> | --name <name> [--workspace <id|name>]) [--wait <0-60>] [--wait-port [port]] [--wait-log <regex>] [--json]
          devenv start --workspace <id|name> [--yes] [--wait <0-60>] [--json]
          devenv stop (<target> | --name <name> [--workspace <id|name>]) [--wait <0-60>] [--json]
          devenv stop --workspace <id|name> [--yes] [--wait <0-60>] [--json]
          devenv restart (<target> | --name <name> [--workspace <id|name>]) [--wait <0-60>] [--wait-port [port]] [--wait-log <regex>] [--json]
          devenv wait (<target> | --name <name> [--workspace <id|name>]) [--wait <0-60>] [--wait-port [port]] [--wait-log <regex>] [--json]
          devenv close (<target> | --name <name> [--workspace <id|name>]) [--force] [--wait <0-60>] [--json]
          devenv clear (<target> | --name <name> [--workspace <id|name>]) [--json]
          devenv focus (<target> | --name <name> [--workspace <id|name>]) [--inspector] [--json]
          devenv open (<target> | --name <name> [--workspace <id|name>]) [--json]
          devenv logs (<target> | --name <name> [--workspace <id|name>]) [--tail <lines>] [--grep <regex>] [--since-current-run] [--json]
          devenv ports [--json]
          devenv port find [--prefer <port>] [--start <port>] [--end <port>] [--exclude <p1,p2>] [--json]
          devenv skill <status|install|uninstall> [--force] [--json]

        提示：对任意子命令追加 --help 查看详细参数说明；支持 --flag=value 写法。
        """
    }
}

_ = Darwin.signal(SIGPIPE, SIG_IGN)
private let cli = CLI(args: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
Darwin.exit(cli.run())
