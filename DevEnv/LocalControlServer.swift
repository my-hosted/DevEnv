import Combine
import Darwin
import Foundation

// MARK: - Port Extraction & Dual-Source Port Allocation

enum DevEnvPortInspector {
    static let defaultReservedPorts: Set<UInt16> = [
        3306,   // MySQL / MariaDB
        5000,   // macOS AirPlay Receiver
        5432,   // PostgreSQL
        6379,   // Redis
        7000,   // macOS AirPlay Receiver
        11211,  // Memcached
        27017,  // MongoDB
    ]

    static func extractConfiguredPorts(
        from configuration: ProjectRunConfiguration,
        workspaceName: String
    ) -> [LocalControlConfiguredPortItem] {
        var found: [(port: UInt16, source: String)] = []
        var seen = Set<String>()

        func append(_ port: Int, source: String) {
            guard (1...65535).contains(port) else { return }
            let port16 = UInt16(port)
            let key = "\(port16):\(source)"
            guard seen.insert(key).inserted else { return }
            found.append((port16, source))
        }

        if let webURL = configuration.webURL,
           let parsed = projectRunBrowserURL(webURL),
           let port = parsed.port {
            append(port, source: "webURL")
        }

        for port in extractCommandPorts(configuration.command) {
            append(port, source: "command")
        }

        return found
            .sorted { ($0.port, $0.source) < ($1.port, $1.source) }
            .map {
                LocalControlConfiguredPortItem(
                    port: $0.port,
                    source: $0.source,
                    workspaceID: configuration.workspaceID,
                    workspaceName: workspaceName,
                    configurationID: configuration.id,
                    configurationName: configuration.name
                )
            }
    }

    static func extractCommandPorts(_ command: String) -> [Int] {
        let patterns = [
            #"(?:^|[\s;&|])(?:[A-Z0-9_]*PORT)=(\d{2,5})(?=\b)"#,
            #"(?:^|\s)--port(?:=|\s+)(\d{2,5})(?=\b)"#,
            #"(?:^|\s)-p(?:=|\s+)(\d{2,5})(?=\b)"#,
            #"(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|\[::\]):(\d{2,5})(?=\b|/|$)"#,
            #"(?:--bind|--addr|-addr|-b)(?:=|\s+)(?:[A-Za-z0-9.\-\[\]]*):(\d{2,5})(?=\b)"#,
        ]
        var ports: [Int] = []
        var seen = Set<Int>()
        let nsCommand = command as NSString
        let range = NSRange(location: 0, length: nsCommand.length)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: command, range: range) where match.numberOfRanges >= 2 {
                let valueRange = match.range(at: 1)
                guard valueRange.location != NSNotFound else { continue }
                let raw = nsCommand.substring(with: valueRange)
                if let port = Int(raw), (1...65535).contains(port), seen.insert(port).inserted {
                    ports.append(port)
                }
            }
        }
        return ports.sorted()
    }

    static func inspectPorts(
        liveServices: [LocalServiceSnapshot],
        configurations: [ProjectRunConfiguration],
        workspaces: [Workspace],
        ownedProcessIDsByConfig: [String: Set<pid_t>]
    ) -> LocalControlPortsPayload {
        let workspaceNames = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0.name) })
        let configByID = Dictionary(uniqueKeysWithValues: configurations.map { ($0.id, $0) })

        var ownerByPID: [Int32: ProjectRunConfiguration] = [:]
        for (configID, pids) in ownedProcessIDsByConfig {
            guard let config = configByID[configID] else { continue }
            for pid in pids {
                ownerByPID[pid] = config
            }
        }

        var liveItems: [LocalControlLivePortItem] = []
        for service in liveServices {
            let owner = ownerByPID[service.pid]
            for binding in service.bindings {
                liveItems.append(LocalControlLivePortItem(
                    port: binding.port,
                    address: binding.address,
                    family: binding.family.rawValue,
                    isLoopback: binding.isLoopback,
                    pid: service.pid,
                    processName: service.processName,
                    attributionName: service.attribution?.name,
                    attributionPath: service.attribution?.path,
                    ownedByConfigurationID: owner?.id,
                    ownedByConfigurationName: owner?.name
                ))
            }
        }
        liveItems.sort { ($0.port, $0.pid, $0.address) < ($1.port, $1.pid, $1.address) }

        var configuredItems: [LocalControlConfiguredPortItem] = []
        for config in configurations {
            let wsName = workspaceNames[config.workspaceID] ?? config.workspaceID
            configuredItems.append(contentsOf: extractConfiguredPorts(from: config, workspaceName: wsName))
        }
        configuredItems.sort { ($0.port, $0.configurationName, $0.source) < ($1.port, $1.configurationName, $1.source) }

        let occupied = Set(liveItems.map(\.port)).union(configuredItems.map(\.port)).sorted()
        return LocalControlPortsPayload(
            liveListeners: liveItems,
            configuredPorts: configuredItems,
            occupiedPorts: occupied
        )
    }

    static func recommendPort(
        preferredPort: Int?,
        rangeStart: Int = 3000,
        rangeEnd: Int = 29999,
        excludePorts: Set<UInt16> = [],
        portsPayload: LocalControlPortsPayload,
        canBindPort: (UInt16) -> Bool = isLoopbackPortBindable
    ) -> LocalControlPortRecommendationPayload? {
        let clampedStart = UInt16(min(max(rangeStart, 1024), 65535))
        let clampedEnd = UInt16(min(max(rangeEnd, Int(clampedStart)), 65535))
        let occupiedSet = Set(portsPayload.occupiedPorts).union(excludePorts)

        func conflictInfo(for port: UInt16) -> LocalControlPortConflict? {
            let live = portsPayload.liveListeners.filter { $0.port == port }
            let configured = portsPayload.configuredPorts.filter { $0.port == port }
            let excluded = excludePorts.contains(port)
            let bindable = live.isEmpty ? canBindPort(port) : false
            guard !live.isEmpty || !configured.isEmpty || excluded || !bindable else {
                return nil
            }
            var sources: [String] = []
            if !live.isEmpty { sources.append("liveListener") }
            if !configured.isEmpty { sources.append("devenvConfiguration") }
            if !bindable && live.isEmpty { sources.append("systemListener") }
            if excluded { sources.append("excluded") }
            let isOwnedByDevEnv = !configured.isEmpty || live.contains { $0.ownedByConfigurationID != nil }
            let hasExternalProcess = live.contains { $0.ownedByConfigurationID == nil } || (!bindable && live.isEmpty)
            return LocalControlPortConflict(
                port: port,
                sources: sources,
                liveListeners: live,
                configuredPorts: configured,
                isOwnedByDevEnv: isOwnedByDevEnv,
                hasExternalProcess: hasExternalProcess
            )
        }

        if let preferred = preferredPort, (1024...65535).contains(preferred) {
            let port16 = UInt16(preferred)
            if let conflict = conflictInfo(for: port16) {
                let candidate = firstAvailablePort(
                    startingAt: port16 < clampedEnd ? port16 + 1 : clampedStart,
                    rangeStart: clampedStart,
                    rangeEnd: clampedEnd,
                    occupied: occupiedSet,
                    canBindPort: canBindPort
                )
                guard let candidate else { return nil }
                return LocalControlPortRecommendationPayload(
                    preferredPort: port16,
                    recommendedPort: candidate,
                    preferredPortAvailable: false,
                    preferredPortConflict: conflict,
                    occupiedPorts: portsPayload.occupiedPorts
                )
            }
            return LocalControlPortRecommendationPayload(
                preferredPort: port16,
                recommendedPort: port16,
                preferredPortAvailable: true,
                preferredPortConflict: nil,
                occupiedPorts: portsPayload.occupiedPorts
            )
        }

        guard let candidate = firstAvailablePort(
            startingAt: clampedStart,
            rangeStart: clampedStart,
            rangeEnd: clampedEnd,
            occupied: occupiedSet,
            canBindPort: canBindPort
        ) else {
            return nil
        }
        return LocalControlPortRecommendationPayload(
            preferredPort: nil,
            recommendedPort: candidate,
            preferredPortAvailable: true,
            preferredPortConflict: nil,
            occupiedPorts: portsPayload.occupiedPorts
        )
    }

    private static func firstAvailablePort(
        startingAt start: UInt16,
        rangeStart: UInt16,
        rangeEnd: UInt16,
        occupied: Set<UInt16>,
        canBindPort: (UInt16) -> Bool
    ) -> UInt16? {
        let clampedOrigin = min(max(start, rangeStart), rangeEnd)
        let firstHalf = Int(clampedOrigin)...Int(rangeEnd)
        let secondHalf: ClosedRange<Int>? = clampedOrigin > rangeStart ? Int(rangeStart)...Int(clampedOrigin - 1) : nil

        for raw in firstHalf {
            let port = UInt16(raw)
            if !occupied.contains(port), !defaultReservedPorts.contains(port), canBindPort(port) {
                return port
            }
        }
        if let secondHalf {
            for raw in secondHalf {
                let port = UInt16(raw)
                if !occupied.contains(port), !defaultReservedPorts.contains(port), canBindPort(port) {
                    return port
                }
            }
        }
        return nil
    }

    /// Non-destructive bind probe on IPv4 + IPv6 loopback to detect listeners owned by other users/system.
    static func isLoopbackPortBindable(_ port: UInt16) -> Bool {
        canBindIPv4Loopback(port) && canBindIPv6Loopback(port)
    }

    private static func canBindIPv4Loopback(_ port: UInt16) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    private static func canBindIPv6Loopback(_ port: UInt16) -> Bool {
        let fd = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { Darwin.close(fd) }
        var v6Only: Int32 = 1
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &v6Only, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = port.bigEndian
        addr.sin6_addr = in6addr_loopback
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        if result == 0 { return true }
        return errno == EAFNOSUPPORT || errno == EADDRNOTAVAIL
    }
}

// MARK: - Anti-Spam Guardrails for CLI Config Creation

enum DevEnvConfigCreationGuard {
    static let maxConfigurationsPerWorkspaceViaCLI = 30

    static let ephemeralCommandWarning = "提醒：该配置包含一次性容器、测试、探测或诊断命令特征。DevEnv 仅用于托管长期常驻开发服务（如 dev server / API / worker），一次性命令请直接在前台终端执行，避免残留无用运行配置。"

    /// 识别明显由脚本/Agent 生成的随机后缀名称（如 `-fe253f2038`、UUID、10+ 位时间戳），避免绕过复用产生大量残留配置。
    static func hasRandomEphemeralSuffix(_ rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }

        // 1. 完整 UUID（末尾或独立段）
        let uuidPattern = #"(?i)(?:^|[-_\s])[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#
        if name.range(of: uuidPattern, options: .regularExpression) != nil {
            return true
        }

        // 2. 10 位以上纯数字时间戳后缀（如 -1733708000 / _1733708000123 / "check 1733708000"）
        let timestampPattern = #"[-_\s][0-9]{10,}$"#
        if name.range(of: timestampPattern, options: .regularExpression) != nil {
            return true
        }

        // 3. 末尾 6 位以上十六进制随机后缀（如 -fe253f2038 / "probe fe253f2038"），要求同时含数字与 a-f 字母（或长度 >= 16），避免误伤 -facade/-3000/-20260401
        let hexSuffixPattern = #"(?i)[-_\s]([0-9a-f]{6,})$"#
        if let regex = try? NSRegularExpression(pattern: hexSuffixPattern) {
            let nsName = name as NSString
            if let match = regex.firstMatch(in: name, range: NSRange(location: 0, length: nsName.length)),
               match.numberOfRanges >= 2 {
                let token = nsName.substring(with: match.range(at: 1)).lowercased()
                let hasDigit = token.contains(where: { $0.isNumber })
                let hasHexLetter = token.contains(where: { ("a"..."f").contains($0) })
                if (hasDigit && hasHexLetter) || token.count >= 16 {
                    return true
                }
            }
        }

        return false
    }

    /// 识别疑似一次性测试、探测或短生命周期命令，返回非阻断提醒列表。
    static func ephemeralWarnings(name rawName: String, command rawCommand: String) -> [String] {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let hasDockerRunRM = command.range(
            of: #"\bdocker\s+run\b.*\s--rm(?:\s|$)"#,
            options: .regularExpression
        ) != nil
        let hasOneShotCommand = command.range(
            of: #"(?:^|[\s;&|])(?:/[^\s;&|]*/)?(?:curl|httpie|pytest|vitest\s+run|jest|go\s+test|cargo\s+test|(?:npm|pnpm|yarn|bun)\s+(?:run\s+)?test)\b"#,
            options: .regularExpression
        ) != nil
        let diagnosticPattern = #"(?:^|[-_\s/])(?:probe|diagnostics?|healthcheck|health[-_]?check|health)(?:$|[-_\s/.:=])"#
        let hasDiagnosticIndicator = name.range(of: diagnosticPattern, options: .regularExpression) != nil
            || command.range(of: diagnosticPattern, options: .regularExpression) != nil

        if hasDockerRunRM || hasOneShotCommand || hasDiagnosticIndicator {
            return [ephemeralCommandWarning]
        }
        return []
    }
}

// MARK: - Request Router (MainActor)

@MainActor
final class LocalControlRequestHandler {
    private let projectsModel: ProjectsViewModel
    private let runCoordinator: ProjectRunCoordinator
    private let scanLocalServices: @Sendable () -> [LocalServiceSnapshot]
    private let canBindPort: @Sendable (UInt16) -> Bool
    private let socketPathProvider: () -> String
    private let allowAccountCredentialsProvider: () -> Bool
    private let appVersion: String
    private let appBuild: String

    init(
        projectsModel: ProjectsViewModel,
        runCoordinator: ProjectRunCoordinator,
        scanLocalServices: @escaping @Sendable () -> [LocalServiceSnapshot] = { EnvironmentScanner().scanCurrentLocalServices() },
        canBindPort: @escaping @Sendable (UInt16) -> Bool = { DevEnvPortInspector.isLoopbackPortBindable($0) },
        socketPathProvider: @escaping () -> String = { LocalControlConfiguration.defaultSocketURL().path },
        allowAccountCredentialsProvider: @escaping () -> Bool = { LocalControlConfiguration.defaultAllowAccountCredentials },
        appVersion: String = DevEnvSkillInstaller.defaultAppVersion(),
        appBuild: String = DevEnvSkillInstaller.defaultAppBuild()
    ) {
        self.projectsModel = projectsModel
        self.runCoordinator = runCoordinator
        self.scanLocalServices = scanLocalServices
        self.canBindPort = canBindPort
        self.socketPathProvider = socketPathProvider
        self.allowAccountCredentialsProvider = allowAccountCredentialsProvider
        self.appVersion = appVersion
        self.appBuild = appBuild
    }

    func handle(_ request: LocalControlRequest) async -> LocalControlResponse {
        guard let action = LocalControlAction(rawValue: request.action) else {
            return .failure(
                id: request.id,
                code: "unsupported_action",
                message: "不支持的操作「\(request.action)」（本地控制接口不开放删除工作区/项目/配置等破坏性操作）"
            )
        }

        switch action {
        case .ping:
            return .success(
                id: request.id,
                data: LocalControlResponsePayload(ping: LocalControlPingPayload(
                    appVersion: appVersion,
                    appBuild: appBuild,
                    pid: getpid(),
                    socketPath: socketPathProvider(),
                    schemaVersion: ProjectRecordDocument.currentSchemaVersion
                ))
            )

        case .status, .list:
            return await handleStatusOrList(request)

        case .workspaceCreate:
            return handleWorkspaceCreate(request)

        case .projectAdd:
            return handleProjectAdd(request)

        case .projectSetEnvInjection:
            return handleProjectSetEnvInjection(request)

        case .configCreate:
            return handleConfigCreate(request)

        case .configUpdate:
            return handleConfigUpdate(request)

        case .workspaceAccounts:
            return handleWorkspaceAccounts(request)

        case .runStart:
            return await handleRunStartOrRestart(request, isRestart: false)

        case .runStop:
            return await handleRunStop(request)

        case .runRestart:
            return await handleRunStartOrRestart(request, isRestart: true)

        case .runLogs:
            return handleRunLogs(request)

        case .portsList:
            return await handlePortsList(request)

        case .portsRecommend:
            return await handlePortsRecommend(request)
        }
    }

    // MARK: - Action Implementations

    private func handleStatusOrList(_ request: LocalControlRequest) async -> LocalControlResponse {
        let liveServices = await fetchLiveServices()
        let workspaceFilterID = resolveWorkspaceID(id: request.workspaceID, name: request.workspaceName)
        if (request.workspaceID != nil || request.workspaceName != nil), workspaceFilterID == nil {
            return .failure(id: request.id, code: "workspace_not_found", message: "未找到匹配的工作区")
        }

        let canonicalProjectFilter: String? = request.projectPath.map {
            ProjectDiscovery().canonicalPath(URL(fileURLWithPath: $0, isDirectory: true))
        }

        let workspaces = projectsModel.document.workspaces
            .filter { workspaceFilterID == nil || $0.id == workspaceFilterID }
            .map { makeWorkspaceItem($0) }

        let projects = projectsModel.document.records
            .filter { record in
                (workspaceFilterID == nil || record.workspaceID == workspaceFilterID)
                    && (canonicalProjectFilter == nil || record.path == canonicalProjectFilter)
            }
            .map { makeProjectItem($0) }

        let matchedProjectIDs = Set(projects.map(\.id))

        let configurations = runCoordinator.runConfigurations(workspaceID: workspaceFilterID)
            .filter { config in
                if let configID = request.configurationID, config.id != configID {
                    return false
                }
                if let nameFilter = request.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !nameFilter.isEmpty,
                   config.name.localizedCaseInsensitiveCompare(nameFilter) != .orderedSame {
                    return false
                }
                if let canonicalProjectFilter {
                    let matchesProject = config.projectID.map(matchedProjectIDs.contains) == true
                    let resolvedCwd = resolvedWorkingDirectoryPath(for: config)
                    let matchesCwd = resolvedCwd == canonicalProjectFilter
                        || (resolvedCwd?.hasPrefix(canonicalProjectFilter + "/") == true)
                    if !matchesProject && !matchesCwd { return false }
                }
                if request.runningOnly == true {
                    let state = runCoordinator.session(for: config.id)?.state ?? .inactive
                    guard state == .running || state == .starting || state == .restarting else { return false }
                }
                return true
            }
            .map { makeConfigurationItem($0, liveServices: liveServices) }

        if let configID = request.configurationID, configurations.isEmpty {
            return .failure(id: request.id, code: "configuration_not_found", message: "未找到运行配置：\(configID)")
        }

        return .success(
            id: request.id,
            data: LocalControlResponsePayload(status: LocalControlStatusPayload(
                workspaces: workspaces,
                projects: projects,
                configurations: configurations
            ))
        )
    }

    private func handleWorkspaceCreate(_ request: LocalControlRequest) -> LocalControlResponse {
        let name = request.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else {
            return .failure(id: request.id, code: "invalid_argument", message: "工作区名称不能为空")
        }
        let reuse = request.reuseExisting ?? true
        if reuse,
           let existing = projectsModel.document.workspaces.first(where: {
               $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
           }) {
            return .success(
                id: request.id,
                data: LocalControlResponsePayload(workspaceMutation: LocalControlWorkspaceMutationPayload(
                    workspace: makeWorkspaceItem(existing),
                    created: false
                ))
            )
        }
        guard let created = projectsModel.createWorkspace(name: name, select: false) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "工作区创建失败")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(workspaceMutation: LocalControlWorkspaceMutationPayload(
                workspace: makeWorkspaceItem(created),
                created: true
            ))
        )
    }

    private func handleProjectAdd(_ request: LocalControlRequest) -> LocalControlResponse {
        let rawPath = request.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawPath.isEmpty else {
            return .failure(id: request.id, code: "invalid_argument", message: "项目路径不能为空")
        }
        let canonicalPath = ProjectDiscovery().canonicalPath(URL(fileURLWithPath: rawPath, isDirectory: true))
        let reuse = request.reuseExisting ?? true

        let requestedWorkspaceID = resolveWorkspaceID(id: request.workspaceID, name: request.workspaceName)
        if (request.workspaceID != nil || request.workspaceName != nil), requestedWorkspaceID == nil {
            return .failure(id: request.id, code: "workspace_not_found", message: "未找到目标工作区")
        }

        if reuse {
            if let existing = projectsModel.document.records.first(where: { record in
                record.path == canonicalPath && (requestedWorkspaceID == nil || record.workspaceID == requestedWorkspaceID)
            }),
               let workspace = projectsModel.document.workspaces.first(where: { $0.id == existing.workspaceID }) {
                return .success(
                    id: request.id,
                    data: LocalControlResponsePayload(projectMutation: LocalControlProjectMutationPayload(
                        project: makeProjectItem(existing),
                        workspace: makeWorkspaceItem(workspace),
                        created: false
                    ))
                )
            }
        }

        let targetWorkspaceID = requestedWorkspaceID ?? projectsModel.document.selectedWorkspaceID
        guard let workspace = projectsModel.document.workspaces.first(where: { $0.id == targetWorkspaceID }) else {
            return .failure(id: request.id, code: "workspace_not_found", message: "无可用目标工作区")
        }
        guard let created = projectsModel.addProject(
            path: canonicalPath,
            workspaceID: workspace.id,
            title: request.title,
            environmentInjectionCommand: request.environmentInjectionCommand
        ) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "项目添加失败")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(projectMutation: LocalControlProjectMutationPayload(
                project: makeProjectItem(created),
                workspace: makeWorkspaceItem(workspace),
                created: true
            ))
        )
    }

    private func handleProjectSetEnvInjection(_ request: LocalControlRequest) -> LocalControlResponse {
        guard let projectID = request.projectID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !projectID.isEmpty else {
            return .failure(id: request.id, code: "invalid_argument", message: "projectID 不能为空")
        }
        guard projectsModel.document.records.contains(where: { $0.id == projectID }) else {
            return .failure(id: request.id, code: "project_not_found", message: "未找到项目记录：\(projectID)")
        }
        let command: String? = request.clearEnvironmentInjection == true ? nil : request.environmentInjectionCommand
        guard projectsModel.updateProjectEnvironmentInjection(projectID, command: command),
              let updated = projectsModel.document.records.first(where: { $0.id == projectID }),
              let workspace = projectsModel.document.workspaces.first(where: { $0.id == updated.workspaceID }) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "更新项目环境变量注入失败")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(projectMutation: LocalControlProjectMutationPayload(
                project: makeProjectItem(updated),
                workspace: makeWorkspaceItem(workspace),
                created: false
            ))
        )
    }

    private func handleConfigCreate(_ request: LocalControlRequest) -> LocalControlResponse {
        let name = request.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let command = request.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else {
            return .failure(id: request.id, code: "invalid_argument", message: "运行配置名称不能为空")
        }
        guard !command.isEmpty else {
            return .failure(id: request.id, code: "invalid_argument", message: "启动命令不能为空")
        }

        var targetWorkspaceID = resolveWorkspaceID(id: request.workspaceID, name: request.workspaceName)
        if (request.workspaceID != nil || request.workspaceName != nil), targetWorkspaceID == nil {
            return .failure(id: request.id, code: "workspace_not_found", message: "未找到目标工作区")
        }

        if targetWorkspaceID == nil,
           let projectID = request.projectID,
           let project = projectsModel.document.records.first(where: { $0.id == projectID }) {
            targetWorkspaceID = project.workspaceID
        }
        let resolvedWorkspaceID = targetWorkspaceID ?? projectsModel.document.selectedWorkspaceID
        let workingDirectory = request.workingDirectory ?? ""

        let reuse = request.reuseExisting ?? true
        if reuse,
           let existing = projectsModel.document.runConfigurations.first(where: { config in
               config.workspaceID == resolvedWorkspaceID
                   && config.projectID == request.projectID
                   && (config.name.localizedCaseInsensitiveCompare(name) == .orderedSame
                       || (config.command.trimmingCharacters(in: .whitespacesAndNewlines) == command
                           && config.workingDirectory == workingDirectory))
           }) {
            return .success(
                id: request.id,
                data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                    configuration: makeConfigurationItem(existing, liveServices: []),
                    created: false
                ))
            )
        }

        if DevEnvConfigCreationGuard.hasRandomEphemeralSuffix(name) {
            return .failure(
                id: request.id,
                code: "ephemeral_configuration_rejected",
                message: "运行配置名称「\(name)」包含疑似随机哈希、UUID 或时间戳后缀，已拒绝创建。DevEnv 仅用于托管长期常驻开发服务（如 dev server / API / worker）；一次性测试、探测或诊断命令请直接在前台终端执行，不要创建 DevEnv 运行配置。如需修改已有服务命令，请使用 devenv config update 复用原配置。"
            )
        }

        let workspaceConfigCount = projectsModel.document.runConfigurations.filter {
            $0.workspaceID == resolvedWorkspaceID
        }.count
        if workspaceConfigCount >= DevEnvConfigCreationGuard.maxConfigurationsPerWorkspaceViaCLI {
            return .failure(
                id: request.id,
                code: "config_limit_exceeded",
                message: "目标工作区运行配置数量已达 CLI 创建上限（\(DevEnvConfigCreationGuard.maxConfigurationsPerWorkspaceViaCLI) 个），已拒绝继续新增。请先复用已有配置（devenv list / devenv config update），或在 DevEnv 界面使用多选批量清理无用配置；一次性测试/探测命令请直接在前台终端运行。"
            )
        }

        let warnings = DevEnvConfigCreationGuard.ephemeralWarnings(name: name, command: command)

        guard let created = projectsModel.createRunConfiguration(
            projectID: request.projectID,
            workspaceID: resolvedWorkspaceID,
            name: name,
            command: command,
            workingDirectory: workingDirectory,
            webURL: request.webURL,
            autoOpenWeb: request.autoOpenWeb ?? false
        ) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "运行配置创建失败")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                configuration: makeConfigurationItem(created, liveServices: []),
                created: true,
                warnings: warnings
            ))
        )
    }

    private func handleConfigUpdate(_ request: LocalControlRequest) -> LocalControlResponse {
        guard let configID = request.configurationID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !configID.isEmpty,
              let existing = projectsModel.document.runConfigurations.first(where: { $0.id == configID }) else {
            return .failure(id: request.id, code: "configuration_not_found", message: "未找到指定运行配置")
        }
        let updatedName = request.name ?? existing.name
        let updatedCommand = request.command ?? existing.command
        let updatedCwd = request.workingDirectory ?? existing.workingDirectory
        let updatedWebURL = request.webURL ?? existing.webURL
        let updatedAutoOpen = request.autoOpenWeb ?? existing.autoOpenWeb

        guard projectsModel.updateRunConfiguration(
            existing,
            name: updatedName,
            command: updatedCommand,
            workingDirectory: updatedCwd,
            webURL: updatedWebURL,
            autoOpenWeb: updatedAutoOpen,
            autoOpenWebDelaySeconds: existing.autoOpenWebDelaySeconds,
            rememberCommand: true
        ),
              let updated = projectsModel.document.runConfigurations.first(where: { $0.id == configID }) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "更新运行配置失败")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                configuration: makeConfigurationItem(updated, liveServices: []),
                created: false
            ))
        )
    }

    private func handleWorkspaceAccounts(_ request: LocalControlRequest) -> LocalControlResponse {
        var candidateSets: [Set<String>] = []

        if let rawWorkspaceID = request.workspaceID {
            let trimmed = rawWorkspaceID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(
                    id: request.id,
                    code: "invalid_argument",
                    message: "工作区标识（--workspace）不能为空或仅包含空白字符"
                )
            }
            let candidates: Set<String>
            if projectsModel.document.workspaces.contains(where: { $0.id == trimmed }) {
                candidates = [trimmed]
            } else {
                candidates = Set(
                    projectsModel.document.workspaces
                        .filter { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
                        .map(\.id)
                )
            }
            guard !candidates.isEmpty else {
                return .failure(id: request.id, code: "workspace_not_found", message: "未找到匹配的工作区：\(trimmed)")
            }
            candidateSets.append(candidates)
        }

        if let rawWorkspaceName = request.workspaceName {
            let trimmed = rawWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(
                    id: request.id,
                    code: "invalid_argument",
                    message: "工作区名称（--workspace-name）不能为空或仅包含空白字符"
                )
            }
            let candidates = Set(
                projectsModel.document.workspaces
                    .filter { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
                    .map(\.id)
            )
            guard !candidates.isEmpty else {
                return .failure(id: request.id, code: "workspace_not_found", message: "未找到匹配的工作区：\(trimmed)")
            }
            candidateSets.append(candidates)
        }

        if let rawConfigID = request.configurationID {
            let trimmed = rawConfigID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(
                    id: request.id,
                    code: "invalid_argument",
                    message: "运行配置 ID（--config）不能为空或仅包含空白字符"
                )
            }
            guard let config = projectsModel.document.runConfigurations.first(where: { $0.id == trimmed }) else {
                return .failure(id: request.id, code: "configuration_not_found", message: "未找到指定运行配置：\(trimmed)")
            }
            candidateSets.append([config.workspaceID])
        }

        if let rawProjectPath = request.projectPath {
            let trimmed = rawProjectPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(
                    id: request.id,
                    code: "invalid_argument",
                    message: "项目路径（--project）不能为空或仅包含空白字符"
                )
            }
            let discovery = ProjectDiscovery()
            let canonical = discovery.canonicalPath(URL(fileURLWithPath: trimmed, isDirectory: true))
            let exactRecordMatches = projectsModel.document.records.compactMap { record -> String? in
                let recordCanonical = discovery.canonicalPath(URL(fileURLWithPath: record.path, isDirectory: true))
                return recordCanonical == canonical ? record.workspaceID : nil
            }
            let recordMatches: [String]
            if !exactRecordMatches.isEmpty {
                recordMatches = exactRecordMatches
            } else {
                recordMatches = projectsModel.document.records.compactMap { record -> String? in
                    let recordCanonical = discovery.canonicalPath(URL(fileURLWithPath: record.path, isDirectory: true))
                    return canonical.hasPrefix(recordCanonical + "/") ? record.workspaceID : nil
                }
            }
            let configCwdMatches = projectsModel.document.runConfigurations.compactMap { config -> String? in
                guard config.projectID != nil || !config.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let resolvedCwd = resolvedWorkingDirectoryPath(for: config) else { return nil }
                let canonicalCwd = discovery.canonicalPath(URL(fileURLWithPath: resolvedCwd, isDirectory: true))
                if canonicalCwd == canonical || canonicalCwd.hasPrefix(canonical + "/") {
                    return config.workspaceID
                }
                return nil
            }
            let candidates = Set(recordMatches + configCwdMatches)
            guard !candidates.isEmpty else {
                return .failure(id: request.id, code: "workspace_not_found", message: "未找到与项目路径关联的工作区：\(trimmed)")
            }
            candidateSets.append(candidates)
        }

        guard let firstSet = candidateSets.first else {
            return .failure(
                id: request.id,
                code: "invalid_argument",
                message: "必须显式指定工作区定位条件（--workspace、--project 或 --config）"
            )
        }

        let intersection = candidateSets.dropFirst().reduce(firstSet) { $0.intersection($1) }
        guard !intersection.isEmpty else {
            return .failure(
                id: request.id,
                code: "invalid_argument",
                message: "指定的多个工作区定位条件指向不同的工作区，请检查参数"
            )
        }

        if intersection.count > 1 {
            let matchedWorkspaces = projectsModel.document.workspaces
                .filter { intersection.contains($0.id) }
                .map { "\($0.name) [\($0.id)]" }
                .joined(separator: "、")
            return .failure(
                id: request.id,
                code: "ambiguous_workspace",
                message: "当前定位条件匹配到多个工作区（\(matchedWorkspaces)），请通过精确工作区 ID（--workspace <id>）或 --config 显式消歧"
            )
        }

        guard let resolvedWorkspaceID = intersection.first,
              let workspace = projectsModel.document.workspaces.first(where: { $0.id == resolvedWorkspaceID }) else {
            return .failure(id: request.id, code: "workspace_not_found", message: "未找到指定工作区")
        }

        let reveal = request.revealCredentials ?? false
        if reveal, !allowAccountCredentialsProvider() {
            return .failure(
                id: request.id,
                code: "credentials_disabled",
                message: "已在 DevEnv「设置 → AI 技能与本地控制」中关闭「允许 AI 读取工作区账号凭证」，无法返回明文密码；不带 --reveal 仍可查看脱敏账号摘要。"
            )
        }

        let matchedAccounts: [WorkspaceAccount]
        if let rawQuery = request.accountQuery {
            let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                return .failure(
                    id: request.id,
                    code: "invalid_argument",
                    message: "账号过滤条件（--account）不能为空或仅包含空白字符"
                )
            }
            let exactID = workspace.accounts.filter { $0.id == query }
            if !exactID.isEmpty {
                matchedAccounts = exactID
            } else {
                let byLabel = workspace.accounts.filter {
                    $0.label?.localizedCaseInsensitiveCompare(query) == .orderedSame
                }
                if !byLabel.isEmpty {
                    matchedAccounts = byLabel
                } else {
                    matchedAccounts = workspace.accounts.filter {
                        $0.username.localizedCaseInsensitiveCompare(query) == .orderedSame
                    }
                }
            }
            guard !matchedAccounts.isEmpty else {
                return .failure(
                    id: request.id,
                    code: "account_not_found",
                    message: "未在工作区「\(workspace.name)」中找到匹配的关联账号：\(query)"
                )
            }
        } else {
            matchedAccounts = workspace.accounts
        }

        let items = matchedAccounts.map { account in
            LocalControlAccountCredentialItem(
                id: account.id,
                label: account.label,
                username: account.username,
                password: reveal ? account.password : nil,
                loginURL: account.loginURL,
                note: account.note,
                isDefault: account.isDefault,
                hasPassword: account.hasPassword
            )
        }

        return .success(
            id: request.id,
            data: LocalControlResponsePayload(accounts: LocalControlAccountsPayload(
                workspaceID: workspace.id,
                workspaceName: workspace.name,
                revealed: reveal,
                defaultAccountID: workspace.preferredAccount?.id,
                accounts: items
            ))
        )
    }

    private func handleRunStartOrRestart(_ request: LocalControlRequest, isRestart: Bool) async -> LocalControlResponse {
        guard let configID = request.configurationID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !configID.isEmpty,
              let config = runCoordinator.runConfigurations().first(where: { $0.id == configID }) else {
            return .failure(id: request.id, code: "configuration_not_found", message: "未找到指定运行配置")
        }
        let project = config.associatedProject(in: projectsModel.records)
        if isRestart, runCoordinator.session(for: config.id)?.state.canRestart == true {
            runCoordinator.restart(config, project: project)
        } else {
            let result = runCoordinator.run(config, project: project)
            if case let .rejected(reason) = result {
                return .failure(id: request.id, code: "run_rejected", message: reason)
            }
        }

        let waitSeconds = min(max(request.waitSeconds ?? 2.0, 0), 15.0)
        if waitSeconds > 0 {
            let deadline = Date().addingTimeInterval(waitSeconds)
            while Date() < deadline {
                let state = runCoordinator.session(for: config.id)?.state ?? .inactive
                switch state {
                case .running, .launchFailed, .restartFailed, .stopFailed, .exited, .stopped:
                    break
                default:
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                break
            }
        }

        let liveServices = await fetchLiveServices()
        let item = makeConfigurationItem(config, liveServices: liveServices)
        let recent = tailText(runCoordinator.session(for: config.id)?.recentOutputText ?? "", maxLines: 40)
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(runAction: LocalControlRunActionPayload(
                action: isRestart ? "restart" : "start",
                configuration: item,
                recentOutput: recent.text.isEmpty ? nil : recent.text
            ))
        )
    }

    private func handleRunStop(_ request: LocalControlRequest) async -> LocalControlResponse {
        guard let configID = request.configurationID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !configID.isEmpty,
              let config = runCoordinator.runConfigurations().first(where: { $0.id == configID }) else {
            return .failure(id: request.id, code: "configuration_not_found", message: "未找到指定运行配置")
        }
        runCoordinator.stop(configurationID: config.id)
        try? await Task.sleep(for: .milliseconds(150))
        let liveServices = await fetchLiveServices()
        let item = makeConfigurationItem(config, liveServices: liveServices)
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(runAction: LocalControlRunActionPayload(
                action: "stop",
                configuration: item,
                recentOutput: nil
            ))
        )
    }

    private func handleRunLogs(_ request: LocalControlRequest) -> LocalControlResponse {
        guard let configID = request.configurationID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !configID.isEmpty,
              let config = runCoordinator.runConfigurations().first(where: { $0.id == configID }) else {
            return .failure(id: request.id, code: "configuration_not_found", message: "未找到指定运行配置")
        }
        let session = runCoordinator.session(for: config.id)
        let state = session?.state ?? .inactive
        let tailLines = min(max(request.tailLines ?? 100, 1), 5000)
        let tailed = tailText(session?.recentOutputText ?? "", maxLines: tailLines)
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(logs: LocalControlLogsPayload(
                configurationID: config.id,
                name: config.name,
                sessionState: sessionStateCode(state),
                statusTitle: state.statusTitle,
                lastExitCode: session?.lastExitCode,
                failureMessage: session?.failureMessage,
                totalLines: tailed.totalLines,
                output: tailed.text
            ))
        )
    }

    private func handlePortsList(_ request: LocalControlRequest) async -> LocalControlResponse {
        let payload = await buildPortsPayload()
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(ports: payload)
        )
    }

    private func handlePortsRecommend(_ request: LocalControlRequest) async -> LocalControlResponse {
        let payload = await buildPortsPayload()
        let preferredPort = request.preferredPort
        let rangeStart = request.rangeStart ?? 3000
        let rangeEnd = request.rangeEnd ?? 29999
        let exclude = Set((request.excludePorts ?? []).compactMap { (1...65535).contains($0) ? UInt16($0) : nil })
        let bindProbe = canBindPort
        let recommendation = await Task.detached(priority: .utility) {
            DevEnvPortInspector.recommendPort(
                preferredPort: preferredPort,
                rangeStart: rangeStart,
                rangeEnd: rangeEnd,
                excludePorts: exclude,
                portsPayload: payload,
                canBindPort: bindProbe
            )
        }.value
        guard let recommendation else {
            return .failure(id: request.id, code: "no_port_available", message: "指定范围内未找到可用端口")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(portRecommendation: recommendation)
        )
    }

    // MARK: - Helpers

    private func buildPortsPayload() async -> LocalControlPortsPayload {
        let liveServices = await fetchLiveServices()
        let ownedByConfig = runCoordinator.sessions.reduce(into: [String: Set<pid_t>]()) { result, entry in
            if let pids = entry.value.ownedProcessIDs {
                result[entry.key] = pids
            }
        }
        return DevEnvPortInspector.inspectPorts(
            liveServices: liveServices,
            configurations: projectsModel.document.runConfigurations,
            workspaces: projectsModel.document.workspaces,
            ownedProcessIDsByConfig: ownedByConfig
        )
    }

    private func fetchLiveServices() async -> [LocalServiceSnapshot] {
        let scanner = scanLocalServices
        return await Task.detached(priority: .utility) {
            scanner()
        }.value
    }

    private func resolveWorkspaceID(id: String?, name: String?) -> String? {
        if let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            if projectsModel.document.workspaces.contains(where: { $0.id == id }) {
                return id
            }
            // Allow convenience fallback when caller passes workspace name in --workspace
            if let byName = projectsModel.document.workspaces.first(where: {
                $0.name.localizedCaseInsensitiveCompare(id) == .orderedSame
            }) {
                return byName.id
            }
            return nil
        }
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return projectsModel.document.workspaces.first(where: {
                $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
            })?.id
        }
        return nil
    }

    private func makeWorkspaceItem(_ workspace: Workspace) -> LocalControlWorkspaceItem {
        LocalControlWorkspaceItem(
            id: workspace.id,
            name: workspace.name,
            isSelected: workspace.id == projectsModel.document.selectedWorkspaceID,
            accounts: workspace.accounts.map { account in
                LocalControlAccountSummaryItem(
                    id: account.id,
                    label: account.label,
                    username: account.username,
                    loginURL: account.loginURL,
                    note: account.note,
                    isDefault: account.isDefault,
                    hasPassword: account.hasPassword
                )
            }
        )
    }

    private func makeProjectItem(_ project: ProjectRecord) -> LocalControlProjectItem {
        let availability: String = switch project.availability {
        case .available: "available"
        case .unknown: "unknown"
        case let .unavailable(reason): "unavailable: \(reason)"
        }
        return LocalControlProjectItem(
            id: project.id,
            workspaceID: project.workspaceID,
            title: project.title,
            path: project.path,
            availability: availability,
            environmentInjectionCommand: project.normalizedEnvironmentInjectionCommand
        )
    }

    private func resolvedWorkingDirectoryPath(for configuration: ProjectRunConfiguration) -> String? {
        let project = configuration.associatedProject(in: projectsModel.records)
        return try? ProjectRunWorkingDirectory.location(
            projectRoot: project?.path,
            workingDirectory: configuration.workingDirectory
        ).path
    }

    private func makeConfigurationItem(
        _ configuration: ProjectRunConfiguration,
        liveServices: [LocalServiceSnapshot]
    ) -> LocalControlConfigurationItem {
        let workspaceName = projectsModel.document.workspaces.first { $0.id == configuration.workspaceID }?.name
            ?? configuration.workspaceID
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let ownedPIDs = session?.ownedProcessIDs

        var listeners: [LocalControlListenerItem] = []
        if let ownedPIDs, !ownedPIDs.isEmpty {
            for service in liveServices where ownedPIDs.contains(service.pid) {
                for binding in service.bindings {
                    listeners.append(LocalControlListenerItem(
                        address: binding.address,
                        port: binding.port,
                        family: binding.family.rawValue,
                        isLoopback: binding.isLoopback
                    ))
                }
            }
            listeners.sort { ($0.port, $0.address, $0.family) < ($1.port, $1.address, $1.family) }
        }

        return LocalControlConfigurationItem(
            id: configuration.id,
            workspaceID: configuration.workspaceID,
            workspaceName: workspaceName,
            projectID: configuration.projectID,
            projectTitle: project?.title,
            projectPath: project?.path,
            name: configuration.name,
            command: configuration.command,
            workingDirectory: configuration.workingDirectory,
            resolvedWorkingDirectory: resolvedWorkingDirectoryPath(for: configuration),
            webURL: configuration.webURL,
            autoOpenWeb: configuration.autoOpenWeb,
            isEnabled: configuration.isEnabled,
            sessionState: sessionStateCode(state),
            statusTitle: state.statusTitle,
            isLive: state.isLive,
            isRunning: state == .running || state == .starting || state == .restarting,
            isReady: state == .ready,
            startedAt: session?.startedAt,
            lastExitCode: session?.lastExitCode,
            failureMessage: session?.failureMessage,
            ownedProcessIDs: ownedPIDs.map { $0.sorted() },
            listeners: listeners
        )
    }

    private func sessionStateCode(_ state: ProjectRunSessionState) -> String {
        switch state {
        case .inactive: "inactive"
        case .starting: "starting"
        case .running: "running"
        case .ready: "ready"
        case .stopping: "stopping"
        case .stopFailed: "stopFailed"
        case .restarting: "restarting"
        case .restartFailed: "restartFailed"
        case .stopped: "stopped"
        case .exited: "exited"
        case .launchFailed: "launchFailed"
        }
    }

    private func tailText(_ text: String, maxLines: Int) -> (totalLines: Int, text: String) {
        guard !text.isEmpty else { return (0, "") }
        let lines = text.components(separatedBy: "\n")
        if lines.count <= maxLines {
            return (lines.count, text)
        }
        return (lines.count, lines.suffix(maxLines).joined(separator: "\n"))
    }
}

// MARK: - Unix Domain Socket Server

final class LocalControlUnixSocketServer: @unchecked Sendable {
    let socketURL: URL
    private let maxMessageBytes: Int
    private let maxConcurrentConnections: Int
    private let readTimeoutSeconds: Double
    private let handler: @Sendable (LocalControlRequest) async -> LocalControlResponse
    private let acceptQueue = DispatchQueue(label: "io.github.zh826256645.DevEnv.localControl.accept")
    private let ioQueue = DispatchQueue(
        label: "io.github.zh826256645.DevEnv.localControl.io",
        attributes: .concurrent
    )
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var activeConnections = 0

    init(
        socketURL: URL = LocalControlConfiguration.defaultSocketURL(),
        maxMessageBytes: Int = LocalControlConfiguration.maxMessageBytes,
        maxConcurrentConnections: Int = LocalControlConfiguration.maxConcurrentConnections,
        readTimeoutSeconds: Double = LocalControlConfiguration.defaultServerReadTimeoutSeconds,
        handler: @escaping @Sendable (LocalControlRequest) async -> LocalControlResponse
    ) {
        self.socketURL = socketURL.standardizedFileURL
        self.maxMessageBytes = maxMessageBytes
        self.maxConcurrentConnections = max(maxConcurrentConnections, 1)
        self.readTimeoutSeconds = readTimeoutSeconds
        self.handler = handler
    }

    deinit {
        stop()
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listenFD >= 0
    }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard listenFD < 0 else { return }

        let path = socketURL.path
        var address = try LocalControlSocketIO.makeUnixAddress(path: path)
        try ensureSecureSocketDirectory(socketURL.deletingLastPathComponent())
        try validateAndCleanStaleSocket(atPath: path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw LocalControlTransportError.connectionFailed(errno, String(cString: strerror(errno)))
        }
        LocalControlSocketIO.setCloseOnExec(fd: fd)
        let statusFlags = fcntl(fd, F_GETFL)
        if statusFlags >= 0 {
            _ = fcntl(fd, F_SETFL, statusFlags | O_NONBLOCK)
        }
        _ = Darwin.signal(SIGPIPE, SIG_IGN)

        // Parent directory is already verified 0700 and owned by getuid(); never mutate process-wide umask.
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw LocalControlTransportError.connectionFailed(err, String(cString: strerror(err)))
        }

        guard Darwin.chmod(path, 0o600) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = Darwin.unlink(path)
            throw LocalControlTransportError.connectionFailed(err, "无法设置 Socket 权限为 0600：\(String(cString: strerror(err)))")
        }

        guard Darwin.listen(fd, 32) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = Darwin.unlink(path)
            throw LocalControlTransportError.connectionFailed(err, String(cString: strerror(err)))
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }

        listenFD = fd
        acceptSource = source
        source.resume()
    }

    func stop() {
        lock.lock()
        let source = acceptSource
        let hadSocket = listenFD >= 0
        acceptSource = nil
        listenFD = -1
        lock.unlock()

        source?.cancel()
        if hadSocket {
            var st = stat()
            if lstat(socketURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK {
                _ = Darwin.unlink(socketURL.path)
            }
        }
    }

    private func ensureSecureSocketDirectory(_ directory: URL) throws {
        let dirPath = directory.path
        var st = stat()
        if lstat(dirPath, &st) != 0 {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            guard lstat(dirPath, &st) == 0 else {
                throw LocalControlTransportError.unsafeSocketPath("无法校验 Socket 目录状态：\(dirPath)")
            }
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw LocalControlTransportError.unsafeSocketPath("Socket 目录不是真实目录（拒绝软链或普通文件）：\(dirPath)")
        }
        guard st.st_uid == getuid() else {
            throw LocalControlTransportError.unsafeSocketPath("Socket 目录属主不是当前用户：\(dirPath)")
        }
        if (st.st_mode & 0o777) != 0o700 {
            guard Darwin.chmod(dirPath, 0o700) == 0 else {
                throw LocalControlTransportError.unsafeSocketPath("无法将 Socket 目录权限收紧为 0700：\(dirPath)")
            }
        }
    }

    private func validateAndCleanStaleSocket(atPath path: String) throws {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            return
        }
        guard (st.st_mode & S_IFMT) == S_IFSOCK else {
            throw LocalControlTransportError.unsafeSocketPath("目标路径已存在且不是 Unix Socket，拒绝删除：\(path)")
        }
        guard st.st_uid == getuid() else {
            throw LocalControlTransportError.unsafeSocketPath("已存在的 Socket 不属于当前用户，拒绝覆盖：\(path)")
        }
        if isSocketActive(atPath: path) {
            throw LocalControlTransportError.connectionFailed(EADDRINUSE, "已有另一个 DevEnv 控制服务正在监听 \(path)")
        }
        guard Darwin.unlink(path) == 0 || errno == ENOENT else {
            throw LocalControlTransportError.connectionFailed(errno, "无法清理陈旧 Socket：\(String(cString: strerror(errno)))")
        }
    }

    private func isSocketActive(atPath path: String) -> Bool {
        guard var address = try? LocalControlSocketIO.makeUnixAddress(path: path) else { return false }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        LocalControlSocketIO.configureSocketTimeouts(fd: fd, timeoutSeconds: 0.5)
        let result = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result == 0
    }

    private func tryAcquireConnectionSlot() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeConnections < maxConcurrentConnections else { return false }
        activeConnections += 1
        return true
    }

    private func releaseConnectionSlot() {
        lock.lock()
        activeConnections = max(activeConnections - 1, 0)
        lock.unlock()
    }

    private func acceptPendingConnections() {
        lock.lock()
        let fd = listenFD
        lock.unlock()
        guard fd >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(fd, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                // EAGAIN / EWOULDBLOCK: accept queue drained
                break
            }
            LocalControlSocketIO.setCloseOnExec(fd: clientFD)
            LocalControlSocketIO.clearNonBlocking(fd: clientFD)

            guard tryAcquireConnectionSlot() else {
                ioQueue.async {
                    defer { Darwin.close(clientFD) }
                    LocalControlSocketIO.configureSocketTimeouts(fd: clientFD, timeoutSeconds: 1.0)
                    let busy = LocalControlResponse.failure(
                        id: "",
                        code: "too_busy",
                        message: "DevEnv 本地控制服务并发连接数已达上限，请稍后重试"
                    )
                    if let data = try? LocalControlSocketIO.makeEncoder().encode(busy) {
                        try? LocalControlSocketIO.writeLine(data, to: clientFD, timeoutSeconds: 1.0)
                    }
                }
                continue
            }

            let handler = self.handler
            let maxBytes = self.maxMessageBytes
            let readTimeout = self.readTimeoutSeconds
            let ioQueue = self.ioQueue
            let onComplete: @Sendable () -> Void = { [weak self] in
                self?.releaseConnectionSlot()
            }
            ioQueue.async {
                Self.readAndDispatchClient(
                    clientFD,
                    maxBytes: maxBytes,
                    readTimeout: readTimeout,
                    ioQueue: ioQueue,
                    handler: handler,
                    onComplete: onComplete
                )
            }
        }
    }

    private static func readAndDispatchClient(
        _ clientFD: Int32,
        maxBytes: Int,
        readTimeout: Double,
        ioQueue: DispatchQueue,
        handler: @escaping @Sendable (LocalControlRequest) async -> LocalControlResponse,
        onComplete: @escaping @Sendable () -> Void
    ) {
        LocalControlSocketIO.configureSocketTimeouts(
            fd: clientFD,
            readTimeoutSeconds: readTimeout,
            writeTimeoutSeconds: LocalControlConfiguration.defaultServerWriteTimeoutSeconds
        )

        func sendAndClose(_ response: LocalControlResponse) {
            if let encoded = try? LocalControlSocketIO.makeEncoder().encode(response) {
                try? LocalControlSocketIO.writeLine(
                    encoded,
                    to: clientFD,
                    timeoutSeconds: LocalControlConfiguration.defaultServerWriteTimeoutSeconds
                )
            }
            Darwin.close(clientFD)
            onComplete()
        }

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == getuid() else {
            sendAndClose(.failure(
                id: "",
                code: "unauthorized",
                message: "仅允许当前登录用户进程访问 DevEnv 本地控制服务"
            ))
            return
        }

        let request: LocalControlRequest
        do {
            let lineData = try LocalControlSocketIO.readLine(
                from: clientFD,
                maxBytes: maxBytes,
                timeoutSeconds: readTimeout
            )
            request = try LocalControlSocketIO.makeDecoder().decode(LocalControlRequest.self, from: lineData)
        } catch LocalControlTransportError.responseTooLarge {
            sendAndClose(.failure(
                id: "",
                code: "payload_too_large",
                message: "控制请求体超出大小限制"
            ))
            return
        } catch {
            sendAndClose(.failure(
                id: "",
                code: "invalid_request",
                message: "无效的控制请求：\(error.localizedDescription)"
            ))
            return
        }

        // Dispatch async handling without blocking any GCD thread with a semaphore.
        Task {
            let response = await handler(request)
            ioQueue.async {
                sendAndClose(response)
            }
        }
    }
}

// MARK: - App Controllers (Settings & Lifecycle)

@MainActor
final class LocalControlController: ObservableObject {
    @Published private(set) var isEnabled: Bool
    @Published private(set) var allowAccountCredentials: Bool
    @Published private(set) var isListening = false
    @Published private(set) var lastError: String?

    let socketURL: URL
    private let defaults: UserDefaults
    private let handler: LocalControlRequestHandler
    private var server: LocalControlUnixSocketServer?

    init(
        projectsModel: ProjectsViewModel,
        runCoordinator: ProjectRunCoordinator,
        socketURL: URL = LocalControlConfiguration.defaultSocketURL(),
        defaults: UserDefaults = .standard,
        scanLocalServices: @escaping @Sendable () -> [LocalServiceSnapshot] = { EnvironmentScanner().scanCurrentLocalServices() }
    ) {
        self.socketURL = socketURL
        self.defaults = defaults
        let stored = defaults.object(forKey: LocalControlConfiguration.enabledDefaultsKey) as? Bool
        self.isEnabled = stored ?? LocalControlConfiguration.defaultEnabled
        let storedAllowCredentials = defaults.object(forKey: LocalControlConfiguration.allowAccountCredentialsDefaultsKey) as? Bool
        self.allowAccountCredentials = storedAllowCredentials ?? LocalControlConfiguration.defaultAllowAccountCredentials
        self.handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: runCoordinator,
            scanLocalServices: scanLocalServices,
            socketPathProvider: { socketURL.path },
            allowAccountCredentialsProvider: {
                (defaults.object(forKey: LocalControlConfiguration.allowAccountCredentialsDefaultsKey) as? Bool)
                    ?? LocalControlConfiguration.defaultAllowAccountCredentials
            }
        )
    }

    func startIfEnabled() {
        guard isEnabled else {
            stop()
            return
        }
        startServer()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: LocalControlConfiguration.enabledDefaultsKey)
        if enabled {
            startServer()
        } else {
            stop()
        }
    }

    func setAllowAccountCredentials(_ allowed: Bool) {
        allowAccountCredentials = allowed
        defaults.set(allowed, forKey: LocalControlConfiguration.allowAccountCredentialsDefaultsKey)
    }

    func stop() {
        server?.stop()
        server = nil
        isListening = false
    }

    private func startServer() {
        guard server == nil else {
            isListening = server?.isRunning == true
            return
        }
        let handler = self.handler
        let server = LocalControlUnixSocketServer(socketURL: socketURL) { request in
            await handler.handle(request)
        }
        do {
            try server.start()
            self.server = server
            self.isListening = true
            self.lastError = nil
        } catch {
            self.server = nil
            self.isListening = false
            self.lastError = error.localizedDescription
        }
    }
}
