import AppKit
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
        liveListeners: [PortListenerProcess],
        configurations: [ProjectRunConfiguration],
        workspaces: [Workspace],
        ownedProcessIDsByConfig: [String: Set<pid_t>]
    ) -> LocalControlPortsPayload {
        let configByID = Dictionary(uniqueKeysWithValues: configurations.map { ($0.id, $0) })
        var ownerByPID: [Int32: ProjectRunConfiguration] = [:]
        for configID in ownedProcessIDsByConfig.keys.sorted() {
            guard let config = configByID[configID],
                  let pids = ownedProcessIDsByConfig[configID] else { continue }
            for pid in pids where ownerByPID[pid] == nil {
                ownerByPID[pid] = config
            }
        }
        return inspectPorts(
            liveListeners: liveListeners,
            configurations: configurations,
            workspaces: workspaces,
            ownedConfigurationByPID: ownerByPID
        )
    }

    static func inspectPorts(
        liveListeners: [PortListenerProcess],
        configurations: [ProjectRunConfiguration],
        workspaces: [Workspace],
        ownedConfigurationByPID ownerByPID: [Int32: ProjectRunConfiguration]
    ) -> LocalControlPortsPayload {
        let workspaceNames = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0.name) })

        var liveItems: [LocalControlLivePortItem] = []
        for listener in liveListeners {
            let owner = ownerByPID[listener.pid]
            for binding in listener.bindings {
                liveItems.append(LocalControlLivePortItem(
                    port: binding.port,
                    address: binding.address,
                    family: binding.family.rawValue,
                    isLoopback: binding.isLoopback,
                    pid: listener.pid,
                    processName: listener.processName,
                    attributionName: nil,
                    attributionPath: nil,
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
    static let maxWaitSeconds: Double = 60.0
    static let batchConfirmationThreshold = 5

    private let projectsModel: ProjectsViewModel
    private let runCoordinator: ProjectRunCoordinator
    private let scanListeningPorts: @Sendable () -> [PortListenerProcess]
    private let canBindPort: @Sendable (UInt16) -> Bool
    private let socketPathProvider: () -> String
    private let allowAccountCredentialsProvider: () -> Bool
    private let appVersion: String
    private let appBuild: String
    var onFocusTerminal: (@MainActor (String, Bool) -> Bool)?
    var openURL: @MainActor (URL) -> Bool

    init(
        projectsModel: ProjectsViewModel,
        runCoordinator: ProjectRunCoordinator,
        scanListeningPorts: @escaping @Sendable () -> [PortListenerProcess] = { PortScanner().scanProcesses() },
        canBindPort: @escaping @Sendable (UInt16) -> Bool = { DevEnvPortInspector.isLoopbackPortBindable($0) },
        socketPathProvider: @escaping () -> String = { LocalControlConfiguration.defaultSocketURL().path },
        allowAccountCredentialsProvider: @escaping () -> Bool = { LocalControlConfiguration.defaultAllowAccountCredentials },
        onFocusTerminal: (@MainActor (String, Bool) -> Bool)? = nil,
        openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        appVersion: String = DevEnvSkillInstaller.defaultAppVersion(),
        appBuild: String = DevEnvSkillInstaller.defaultAppBuild()
    ) {
        self.projectsModel = projectsModel
        self.runCoordinator = runCoordinator
        self.scanListeningPorts = scanListeningPorts
        self.canBindPort = canBindPort
        self.socketPathProvider = socketPathProvider
        self.allowAccountCredentialsProvider = allowAccountCredentialsProvider
        self.onFocusTerminal = onFocusTerminal
        self.openURL = openURL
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

        case .workspaceRename:
            return handleWorkspaceRename(request)

        case .projectAdd:
            return handleProjectAdd(request)

        case .projectRename:
            return handleProjectRename(request)

        case .projectMove:
            return handleProjectMove(request)

        case .projectSetEnvInjection:
            return handleProjectSetEnvInjection(request)

        case .configCreate:
            return await handleConfigCreate(request)

        case .configUpdate:
            return handleConfigUpdate(request)

        case .configMove:
            return handleConfigMove(request)

        case .configDisable:
            return handleConfigSetEnabled(request, isEnabled: false)

        case .configEnable:
            return handleConfigSetEnabled(request, isEnabled: true)

        case .workspaceAccounts:
            return handleWorkspaceAccounts(request)

        case .runStart:
            return await handleRunStartOrRestart(request, isRestart: false)

        case .runStop:
            return await handleRunStop(request)

        case .runRestart:
            return await handleRunStartOrRestart(request, isRestart: true)

        case .runWait:
            return await handleRunWait(request)

        case .runClose:
            return await handleRunClose(request)

        case .runClear:
            return await handleRunClear(request)

        case .runFocus:
            return await handleRunFocus(request)

        case .runOpen:
            return await handleRunOpen(request)

        case .runBatchStart:
            return await handleRunBatch(request, isStart: true)

        case .runBatchStop:
            return await handleRunBatch(request, isStart: false)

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
        let workspaceFilter: Workspace?
        switch resolveWorkspace(id: request.workspaceID, name: request.workspaceName) {
        case let .success(ws):
            workspaceFilter = ws
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }
        let workspaceFilterID = workspaceFilter?.id

        var explicitProjectFilter: ProjectRecord?
        if let rawProjectID = request.projectID {
            let trimmed = rawProjectID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(id: request.id, code: "invalid_argument", message: "projectID 不能为空")
            }
            guard let found = projectsModel.document.records.first(where: { $0.id == trimmed }) else {
                return .failure(id: request.id, code: "project_not_found", message: "未找到项目记录：\(trimmed)")
            }
            if let workspaceFilterID, found.workspaceID != workspaceFilterID {
                return .failure(id: request.id, code: "invalid_argument", message: "指定的项目记录不属于目标工作区")
            }
            explicitProjectFilter = found
        }

        let canonicalProjectFilter: String?
        if let rawPath = request.projectPath {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(id: request.id, code: "invalid_argument", message: "项目路径不能为空")
            }
            canonicalProjectFilter = ProjectDiscovery().canonicalPath(URL(fileURLWithPath: trimmed, isDirectory: true))
        } else {
            canonicalProjectFilter = nil
        }

        let normalizedStateFilters: Set<String>
        if let rawStates = request.stateFilter, !rawStates.isEmpty {
            let validStates: Set<String> = [
                "inactive", "starting", "running", "ready", "stopping",
                "stopfailed", "restarting", "restartfailed", "stopped", "exited", "launchfailed",
                "failed", "live", "active", "idle",
            ]
            var parsed = Set<String>()
            for raw in rawStates {
                let token = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !token.isEmpty, validStates.contains(token) else {
                    return .failure(
                        id: request.id,
                        code: "invalid_argument",
                        message: "无效的状态筛选值「\(raw)」（支持：running / ready / failed / live / inactive / stopped / exited / starting / stopping / restarting / launchFailed / stopFailed / restartFailed）"
                    )
                }
                parsed.insert(token)
            }
            normalizedStateFilters = parsed
        } else {
            normalizedStateFilters = []
        }

        let liveListeners = await fetchLiveListeners()
        let ownedByPID = runCoordinator.ownedConfigurationByPID()

        var workspaces = projectsModel.document.workspaces
            .filter { workspaceFilterID == nil || $0.id == workspaceFilterID }
            .map { makeWorkspaceItem($0) }

        var projects = projectsModel.document.records
            .filter { record in
                if let workspaceFilterID, record.workspaceID != workspaceFilterID { return false }
                if let explicitProjectFilter, record.id != explicitProjectFilter.id { return false }
                if let canonicalProjectFilter, record.path != canonicalProjectFilter { return false }
                return true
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
                if let explicitProjectFilter, config.projectID != explicitProjectFilter.id {
                    return false
                }
                if let canonicalProjectFilter {
                    let matchesProject = config.projectID.map(matchedProjectIDs.contains) == true
                    let resolvedCwd = resolvedWorkingDirectoryPath(for: config)
                    let matchesCwd = resolvedCwd == canonicalProjectFilter
                        || (resolvedCwd?.hasPrefix(canonicalProjectFilter + "/") == true)
                    if !matchesProject && !matchesCwd { return false }
                }
                let session = runCoordinator.session(for: config.id)
                let state = session?.state ?? .inactive
                if request.runningOnly == true {
                    guard state == .running || state == .starting || state == .restarting else { return false }
                }
                if !normalizedStateFilters.isEmpty {
                    guard matchesStateFilter(state: state, session: session, filters: normalizedStateFilters) else {
                        return false
                    }
                }
                return true
            }
            .map { makeConfigurationItem($0, liveListeners: liveListeners, ownedByPID: ownedByPID) }

        if let configID = request.configurationID, configurations.isEmpty {
            return .failure(id: request.id, code: "configuration_not_found", message: "未找到运行配置：\(configID)")
        }

        if request.compact == true {
            let hasConfigFilter = request.configurationID != nil
                || (request.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                || request.runningOnly == true
                || !normalizedStateFilters.isEmpty
            if hasConfigFilter {
                let keptWorkspaceIDs = Set(configurations.map(\.workspaceID))
                let keptProjectIDs = Set(configurations.compactMap(\.projectID))
                workspaces = workspaces.filter { keptWorkspaceIDs.contains($0.id) }
                projects = projects.filter { keptProjectIDs.contains($0.id) }
            } else if explicitProjectFilter != nil || canonicalProjectFilter != nil {
                let keptWorkspaceIDs = Set(projects.map(\.workspaceID)).union(configurations.map(\.workspaceID))
                workspaces = workspaces.filter { keptWorkspaceIDs.contains($0.id) }
            } else {
                let activeWorkspaceIDs = Set(projects.map(\.workspaceID)).union(configurations.map(\.workspaceID))
                workspaces = workspaces.filter { activeWorkspaceIDs.contains($0.id) }
            }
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
        if reuse {
            let matches = projectsModel.document.workspaces.filter {
                $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
            }
            if matches.count > 1 {
                let list = matches.map { "\($0.name) [\($0.id)]" }.joined(separator: "、")
                return .failure(
                    id: request.id,
                    code: "ambiguous_workspace",
                    message: "存在多个同名工作区（\(list)），请显式指定工作区 ID 或传入 --no-reuse 新建"
                )
            }
            if let existing = matches.first {
                return .success(
                    id: request.id,
                    data: LocalControlResponsePayload(workspaceMutation: LocalControlWorkspaceMutationPayload(
                        workspace: makeWorkspaceItem(existing),
                        created: false
                    ))
                )
            }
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

    private func handleWorkspaceRename(_ request: LocalControlRequest) -> LocalControlResponse {
        guard request.workspaceID != nil || request.workspaceName != nil else {
            return .failure(id: request.id, code: "invalid_argument", message: "必须指定要重命名的工作区（--workspace 或位置参数）")
        }
        let targetWorkspace: Workspace
        switch resolveWorkspace(id: request.workspaceID, name: request.workspaceName) {
        case let .success(ws):
            guard let ws else {
                return .failure(id: request.id, code: "workspace_not_found", message: "未找到匹配的工作区")
            }
            targetWorkspace = ws
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let newName = request.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !newName.isEmpty else {
            return .failure(id: request.id, code: "invalid_argument", message: "新的工作区名称（--name）不能为空")
        }
        guard projectsModel.renameWorkspace(targetWorkspace.id, name: newName),
              let updated = projectsModel.document.workspaces.first(where: { $0.id == targetWorkspace.id }) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "重命名工作区失败")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(workspaceMutation: LocalControlWorkspaceMutationPayload(
                workspace: makeWorkspaceItem(updated),
                created: false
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

        let requestedWorkspace: Workspace?
        switch resolveWorkspace(id: request.workspaceID, name: request.workspaceName) {
        case let .success(ws):
            requestedWorkspace = ws
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }
        let requestedWorkspaceID = requestedWorkspace?.id

        if reuse {
            let matchingRecords = projectsModel.document.records.filter { record in
                record.path == canonicalPath && (requestedWorkspaceID == nil || record.workspaceID == requestedWorkspaceID)
            }
            if matchingRecords.count > 1 {
                let matchedDescriptions = matchingRecords.map { record -> String in
                    let wsName = projectsModel.document.workspaces.first(where: { $0.id == record.workspaceID })?.name ?? record.workspaceID
                    return "\(record.title) [\(record.id)] @ \(wsName) [\(record.workspaceID)]"
                }.joined(separator: "、")
                return .failure(
                    id: request.id,
                    code: "ambiguous_workspace",
                    message: "路径「\(canonicalPath)」存在于多个工作区（\(matchedDescriptions)），请显式指定 --workspace 消歧"
                )
            }
            if let existing = matchingRecords.first,
               let workspace = projectsModel.document.workspaces.first(where: { $0.id == existing.workspaceID }) {
                var warnings: [String] = []
                var hints: [String] = []
                if let requestedTitle = request.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !requestedTitle.isEmpty,
                   requestedTitle != existing.title {
                    warnings.append("复用已有项目「\(existing.title)」，传入的 --title「\(requestedTitle)」未覆盖现值。")
                    hints.append("如需修改项目名称，请执行：devenv project rename --project-id \(existing.id) --title \"\(requestedTitle)\"")
                }
                if let requestedEnv = request.environmentInjectionCommand?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !requestedEnv.isEmpty,
                   requestedEnv != (existing.normalizedEnvironmentInjectionCommand ?? "") {
                    warnings.append("复用已有项目「\(existing.title)」，传入的 --env-injection 未覆盖现值。")
                    hints.append("如需更新环境变量注入，请执行：devenv project env --project-id \(existing.id) --command \"\(requestedEnv)\"")
                }
                return .success(
                    id: request.id,
                    data: LocalControlResponsePayload(projectMutation: LocalControlProjectMutationPayload(
                        project: makeProjectItem(existing),
                        workspace: makeWorkspaceItem(workspace),
                        created: false,
                        warnings: warnings,
                        hints: hints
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

    private func handleProjectRename(_ request: LocalControlRequest) -> LocalControlResponse {
        let workspaceFilter: Workspace?
        switch resolveWorkspace(id: request.workspaceID, name: request.workspaceName) {
        case let .success(ws):
            workspaceFilter = ws
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let project: ProjectRecord
        switch resolveProject(projectID: request.projectID, projectPath: request.projectPath, workspace: workspaceFilter) {
        case let .success(found):
            guard let found else {
                return .failure(id: request.id, code: "invalid_argument", message: "必须指定项目定位条件（--project-id 或 --project-path）")
            }
            project = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let newTitle = (request.title ?? request.name)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !newTitle.isEmpty else {
            return .failure(id: request.id, code: "invalid_argument", message: "新的项目标题（--title）不能为空")
        }
        guard projectsModel.renameProject(project.id, title: newTitle),
              let updated = projectsModel.document.records.first(where: { $0.id == project.id }),
              let workspace = projectsModel.document.workspaces.first(where: { $0.id == updated.workspaceID }) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "重命名项目失败")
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

    private func handleProjectMove(_ request: LocalControlRequest) -> LocalControlResponse {
        let sourceWorkspaceFilter: Workspace?
        switch resolveWorkspace(id: request.workspaceID, name: request.workspaceName) {
        case let .success(ws):
            sourceWorkspaceFilter = ws
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let project: ProjectRecord
        switch resolveProject(projectID: request.projectID, projectPath: request.projectPath, workspace: sourceWorkspaceFilter) {
        case let .success(found):
            guard let found else {
                return .failure(id: request.id, code: "invalid_argument", message: "必须指定要移动的项目（--project-id 或 --project-path）")
            }
            project = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        guard request.targetWorkspaceID != nil || request.targetWorkspaceName != nil else {
            return .failure(id: request.id, code: "invalid_argument", message: "必须指定目标工作区（--to-workspace）")
        }
        let targetWorkspace: Workspace
        switch resolveWorkspace(id: request.targetWorkspaceID, name: request.targetWorkspaceName) {
        case let .success(ws):
            guard let ws else {
                return .failure(id: request.id, code: "workspace_not_found", message: "未找到目标工作区")
            }
            targetWorkspace = ws
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        if project.workspaceID == targetWorkspace.id {
            return .success(
                id: request.id,
                data: LocalControlResponsePayload(projectMutation: LocalControlProjectMutationPayload(
                    project: makeProjectItem(project),
                    workspace: makeWorkspaceItem(targetWorkspace),
                    created: false,
                    hints: ["项目「\(project.title)」已在目标工作区「\(targetWorkspace.name)」中，未发生移动。"]
                ))
            )
        }

        let includeRelated = request.includeRelated ?? true
        let detachedConfigCount = includeRelated ? 0 : projectsModel.document.runConfigurations.filter {
            $0.associatedProject(in: [project]) != nil
        }.count

        guard runCoordinator.move(.project(project.id), to: targetWorkspace.id, includingRelated: includeRelated),
              let updated = projectsModel.document.records.first(where: { $0.id == project.id }),
              let workspace = projectsModel.document.workspaces.first(where: { $0.id == updated.workspaceID }) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "移动项目失败（可能正在执行删除操作）")
        }

        var warnings: [String] = []
        if detachedConfigCount > 0 {
            warnings.append("因指定 --no-include-related，原工作区中 \(detachedConfigCount) 个关联运行配置的项目关联已失效，重新启动前需在配置中重新关联或解除项目。")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(projectMutation: LocalControlProjectMutationPayload(
                project: makeProjectItem(updated),
                workspace: makeWorkspaceItem(workspace),
                created: false,
                warnings: warnings
            ))
        )
    }

    private func handleProjectSetEnvInjection(_ request: LocalControlRequest) -> LocalControlResponse {
        let workspaceFilter: Workspace?
        switch resolveWorkspace(id: request.workspaceID, name: request.workspaceName) {
        case let .success(ws):
            workspaceFilter = ws
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let project: ProjectRecord
        switch resolveProject(projectID: request.projectID, projectPath: request.projectPath, workspace: workspaceFilter) {
        case let .success(found):
            guard let found else {
                return .failure(id: request.id, code: "invalid_argument", message: "projectID 或 projectPath 不能为空")
            }
            project = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let command: String? = request.clearEnvironmentInjection == true ? nil : request.environmentInjectionCommand
        guard projectsModel.updateProjectEnvironmentInjection(project.id, command: command),
              let updated = projectsModel.document.records.first(where: { $0.id == project.id }),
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

    private func handleConfigCreate(_ request: LocalControlRequest) async -> LocalControlResponse {
        let name = request.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let command = request.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else {
            return .failure(id: request.id, code: "invalid_argument", message: "运行配置名称不能为空")
        }
        guard !command.isEmpty else {
            return .failure(id: request.id, code: "invalid_argument", message: "启动命令不能为空")
        }
        if let delay = request.autoOpenWebDelaySeconds, !(0...60).contains(delay) {
            return .failure(id: request.id, code: "invalid_argument", message: "autoOpenWebDelaySeconds 必须在 0 到 60 之间")
        }
        if request.startAfterCreate == true {
            if let error = validateWaitParameters(request) {
                return failureResponse(id: request.id, error: error)
            }
        }

        let requestedWorkspace: Workspace?
        switch resolveWorkspace(id: request.workspaceID, name: request.workspaceName) {
        case let .success(ws):
            requestedWorkspace = ws
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let resolvedProject: ProjectRecord?
        if request.projectID != nil || request.projectPath != nil {
            switch resolveProject(projectID: request.projectID, projectPath: request.projectPath, workspace: requestedWorkspace) {
            case let .success(project):
                resolvedProject = project
            case let .failure(error):
                return failureResponse(id: request.id, error: error)
            }
        } else {
            resolvedProject = nil
        }

        let resolvedWorkspaceID = requestedWorkspace?.id
            ?? resolvedProject?.workspaceID
            ?? projectsModel.document.selectedWorkspaceID
        let resolvedProjectID = resolvedProject?.id
        let workingDirectory = request.workingDirectory ?? ""

        let reuse = request.reuseExisting ?? true
        let targetConfig: ProjectRunConfiguration
        let createdFlag: Bool
        var warnings: [String] = []
        var hints: [String] = []

        if reuse,
           let existing = projectsModel.document.runConfigurations.first(where: { config in
               config.workspaceID == resolvedWorkspaceID
                   && config.projectID == resolvedProjectID
                   && (config.name.localizedCaseInsensitiveCompare(name) == .orderedSame
                       || (config.command.trimmingCharacters(in: .whitespacesAndNewlines) == command
                           && config.workingDirectory == workingDirectory))
           }) {
            targetConfig = existing
            createdFlag = false
            var diffs: [String] = []
            if existing.name.localizedCaseInsensitiveCompare(name) != .orderedSame {
                diffs.append("名称（现值「\(existing.name)」≠ 传入「\(name)」）")
            }
            if existing.command.trimmingCharacters(in: .whitespacesAndNewlines) != command {
                diffs.append("命令（现值「\(existing.command)」≠ 传入「\(command)」）")
            }
            if let reqCwd = request.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
               reqCwd != existing.workingDirectory {
                diffs.append("工作目录（现值「\(existing.workingDirectory)」≠ 传入「\(reqCwd)」）")
            }
            if let reqURL = request.webURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !reqURL.isEmpty,
               reqURL != (existing.webURL ?? "") {
                diffs.append("关联网页（现值「\(existing.webURL ?? "<无>")」≠ 传入「\(reqURL)」）")
            }
            if let reqAutoOpen = request.autoOpenWeb, reqAutoOpen != existing.autoOpenWeb {
                diffs.append("自动打开网页（现值 \(existing.autoOpenWeb) ≠ 传入 \(reqAutoOpen)）")
            }
            if let reqDelay = request.autoOpenWebDelaySeconds, reqDelay != existing.autoOpenWebDelaySeconds {
                diffs.append("自动打开延时（现值 \(existing.autoOpenWebDelaySeconds)s ≠ 传入 \(reqDelay)s）")
            }
            if !diffs.isEmpty {
                warnings.append("复用已有运行配置「\(existing.name)」（\(existing.id)），以下传入参数与现值存在差异且未覆盖：\(diffs.joined(separator: "；"))。")
                hints.append("如需修改该配置，请执行：devenv config update --id \(existing.id) ...")
            }
        } else {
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

            warnings = DevEnvConfigCreationGuard.ephemeralWarnings(name: name, command: command)

            guard let created = projectsModel.createRunConfiguration(
                projectID: resolvedProjectID,
                workspaceID: resolvedWorkspaceID,
                name: name,
                command: command,
                workingDirectory: workingDirectory,
                webURL: request.webURL,
                autoOpenWeb: request.autoOpenWeb ?? false,
                autoOpenWebDelaySeconds: request.autoOpenWebDelaySeconds ?? 2
            ) else {
                return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "运行配置创建失败")
            }
            targetConfig = created
            createdFlag = true
        }

        if request.startAfterCreate == true {
            let currentState = runCoordinator.session(for: targetConfig.id)?.state ?? .inactive
            let alreadyRunning = currentState == .running || currentState == .starting || currentState == .restarting
            let project = targetConfig.associatedProject(in: projectsModel.records)
            if !alreadyRunning {
                if let rejection = diagnoseRunRejection(config: targetConfig, project: project, isRestart: false) {
                    let item = makeConfigurationItem(targetConfig, liveListeners: [], ownedByPID: runCoordinator.ownedConfigurationByPID())
                    return .failure(
                        id: request.id,
                        code: rejection.code,
                        message: rejection.message,
                        reason: rejection.reason,
                        hints: rejection.hints,
                        data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                            configuration: item,
                            created: createdFlag,
                            warnings: warnings,
                            hints: hints
                        ))
                    )
                }
                let result = runCoordinator.run(targetConfig, project: project)
                if case let .rejected(reason) = result {
                    let item = makeConfigurationItem(targetConfig, liveListeners: [], ownedByPID: runCoordinator.ownedConfigurationByPID())
                    return .failure(
                        id: request.id,
                        code: "run_rejected",
                        message: reason,
                        data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                            configuration: item,
                            created: createdFlag,
                            warnings: warnings,
                            hints: hints
                        ))
                    )
                }
            } else {
                hints.append("运行配置「\(targetConfig.name)」已在运行中，已直接复用。")
            }

            let waitOutcome = await waitForReadiness(
                configurationID: targetConfig.id,
                request: request,
                defaultWaitSeconds: hasExplicitReadinessCondition(request) ? 15.0 : 2.0,
                isWaitCommand: false
            )
            let ownedByPID = runCoordinator.ownedConfigurationByPID()
            let item = makeConfigurationItem(targetConfig, liveListeners: waitOutcome.liveListeners, ownedByPID: ownedByPID)
            let recent = tailText(runCoordinator.session(for: targetConfig.id)?.recentOutputText ?? "", maxLines: 40)
            let runPayload = LocalControlRunActionPayload(
                action: "start",
                configuration: item,
                recentOutput: recent.text.isEmpty ? nil : recent.text,
                waitSatisfied: waitOutcome.waitEvaluated ? waitOutcome.satisfied : nil,
                waitTimedOut: waitOutcome.waitEvaluated ? waitOutcome.timedOut : nil,
                waitReason: waitOutcome.waitEvaluated ? waitOutcome.reason : nil,
                matchedPort: waitOutcome.matchedPort,
                hints: alreadyRunning ? ["配置已在运行，已直接复用"] : nil
            )
            return .success(
                id: request.id,
                data: LocalControlResponsePayload(
                    configurationMutation: LocalControlConfigurationMutationPayload(
                        configuration: item,
                        created: createdFlag,
                        warnings: warnings,
                        hints: hints
                    ),
                    runAction: runPayload
                )
            )
        }

        let item = makeConfigurationItem(targetConfig, liveListeners: [], ownedByPID: runCoordinator.ownedConfigurationByPID())
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                configuration: item,
                created: createdFlag,
                warnings: warnings,
                hints: hints
            ))
        )
    }

    private func handleConfigUpdate(_ request: LocalControlRequest) -> LocalControlResponse {
        let lookupRequest = LocalControlRequest(
            id: request.id,
            action: request.action,
            workspaceID: request.workspaceID,
            workspaceName: request.workspaceName,
            configurationID: request.configurationID
        )
        let existing: ProjectRunConfiguration
        switch resolveConfigurationTarget(lookupRequest, allowPositionalNameFallback: true, useRequestNameAsFilter: false) {
        case let .success(cfg):
            existing = cfg
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        if request.clearWebURL == true, request.webURL != nil {
            return .failure(id: request.id, code: "invalid_argument", message: "不能同时指定 --web-url 与 --clear-web-url")
        }
        if request.clearProject == true, (request.projectID != nil || request.projectPath != nil) {
            return .failure(id: request.id, code: "invalid_argument", message: "不能同时指定 --clear-project 与 --project-id/--project-path")
        }
        if let delay = request.autoOpenWebDelaySeconds, !(0...60).contains(delay) {
            return .failure(id: request.id, code: "invalid_argument", message: "autoOpenWebDelaySeconds 必须在 0 到 60 之间")
        }

        let updatedName: String
        if let rawName = request.name {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(id: request.id, code: "invalid_argument", message: "运行配置名称不能为空")
            }
            if DevEnvConfigCreationGuard.hasRandomEphemeralSuffix(trimmed) {
                return .failure(
                    id: request.id,
                    code: "ephemeral_configuration_rejected",
                    message: "运行配置名称「\(trimmed)」包含疑似随机哈希、UUID 或时间戳后缀，已拒绝更新。请使用清晰稳定的服务名称。"
                )
            }
            updatedName = trimmed
        } else {
            updatedName = existing.name
        }

        var targetConfig = existing
        var reassociateProject = false
        if request.clearProject == true {
            targetConfig.projectID = nil
            reassociateProject = true
        } else if request.projectID != nil || request.projectPath != nil {
            let ws = projectsModel.document.workspaces.first(where: { $0.id == existing.workspaceID })
            switch resolveProject(projectID: request.projectID, projectPath: request.projectPath, workspace: ws) {
            case let .success(project):
                guard let project else {
                    return .failure(id: request.id, code: "project_not_found", message: "未找到要关联的项目记录")
                }
                guard project.workspaceID == existing.workspaceID else {
                    return .failure(
                        id: request.id,
                        code: "invalid_argument",
                        message: "项目「\(project.title)」不属于当前运行配置所在工作区，无法跨工作区直接关联；请先移动配置或项目至同一工作区"
                    )
                }
                targetConfig.projectID = project.id
                reassociateProject = true
            case let .failure(error):
                return failureResponse(id: request.id, error: error)
            }
        }

        let updatedCommand = request.command ?? existing.command
        let updatedCwd = request.workingDirectory ?? existing.workingDirectory
        let updatedWebURL: String? = request.clearWebURL == true ? nil : (request.webURL ?? existing.webURL)
        let updatedAutoOpen = request.autoOpenWeb ?? existing.autoOpenWeb
        let updatedDelay = request.autoOpenWebDelaySeconds ?? existing.autoOpenWebDelaySeconds

        guard projectsModel.updateRunConfiguration(
            targetConfig,
            name: updatedName,
            command: updatedCommand,
            workingDirectory: updatedCwd,
            webURL: updatedWebURL,
            autoOpenWeb: updatedAutoOpen,
            autoOpenWebDelaySeconds: updatedDelay,
            rememberCommand: true,
            reassociateProject: reassociateProject
        ),
              let updated = projectsModel.document.runConfigurations.first(where: { $0.id == existing.id }) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "更新运行配置失败")
        }

        let warnings = (request.name != nil || request.command != nil)
            ? DevEnvConfigCreationGuard.ephemeralWarnings(name: updated.name, command: updated.command)
            : []

        return .success(
            id: request.id,
            data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                configuration: makeConfigurationItem(updated, liveListeners: [], ownedByPID: runCoordinator.ownedConfigurationByPID()),
                created: false,
                warnings: warnings
            ))
        )
    }

    private func handleConfigMove(_ request: LocalControlRequest) -> LocalControlResponse {
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        guard request.targetWorkspaceID != nil || request.targetWorkspaceName != nil else {
            return .failure(id: request.id, code: "invalid_argument", message: "必须指定目标工作区（--to-workspace）")
        }
        let targetWorkspace: Workspace
        switch resolveWorkspace(id: request.targetWorkspaceID, name: request.targetWorkspaceName) {
        case let .success(ws):
            guard let ws else {
                return .failure(id: request.id, code: "workspace_not_found", message: "未找到目标工作区")
            }
            targetWorkspace = ws
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        if config.workspaceID == targetWorkspace.id {
            return .success(
                id: request.id,
                data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                    configuration: makeConfigurationItem(config, liveListeners: [], ownedByPID: runCoordinator.ownedConfigurationByPID()),
                    created: false,
                    hints: ["运行配置「\(config.name)」已在目标工作区「\(targetWorkspace.name)」中，未发生移动。"]
                ))
            )
        }

        let includeRelated = request.includeRelated ?? true
        let hadValidProject = config.associatedProject(in: projectsModel.records) != nil

        guard runCoordinator.move(.configuration(config.id), to: targetWorkspace.id, includingRelated: includeRelated),
              let updated = projectsModel.document.runConfigurations.first(where: { $0.id == config.id }) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "移动运行配置失败（可能正在执行删除操作）")
        }

        var warnings: [String] = []
        if !includeRelated && hadValidProject {
            warnings.append("因指定 --no-include-related，配置与原项目的关联已失效；重新启动前请通过 devenv config update 重新关联项目或 --clear-project。")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                configuration: makeConfigurationItem(updated, liveListeners: [], ownedByPID: runCoordinator.ownedConfigurationByPID()),
                created: false,
                warnings: warnings
            ))
        )
    }

    private func handleConfigSetEnabled(_ request: LocalControlRequest, isEnabled: Bool) -> LocalControlResponse {
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        if !isEnabled, let session = runCoordinator.session(for: config.id), session.state.isLive {
            return .failure(
                id: request.id,
                code: "configuration_session_live",
                message: "运行配置「\(config.name)」当前存在活动会话（\(session.state.statusTitle)），禁用前必须先停止并关闭会话。",
                reason: "session_live",
                hints: [
                    "先执行 devenv stop \(config.id) --wait 5（若仍在运行），再执行 devenv close \(config.id)，随后重新禁用。"
                ]
            )
        }

        guard runCoordinator.setRunConfigurationEnabled(config, isEnabled: isEnabled),
              let updated = projectsModel.document.runConfigurations.first(where: { $0.id == config.id }) else {
            return .failure(id: request.id, code: "mutation_failed", message: projectsModel.operationError ?? "更新运行配置启用状态失败")
        }

        return .success(
            id: request.id,
            data: LocalControlResponsePayload(configurationMutation: LocalControlConfigurationMutationPayload(
                configuration: makeConfigurationItem(updated, liveListeners: [], ownedByPID: runCoordinator.ownedConfigurationByPID()),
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

        if let rawProjectID = request.projectID {
            let trimmed = rawProjectID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(
                    id: request.id,
                    code: "invalid_argument",
                    message: "项目 ID（--project-id）不能为空或仅包含空白字符"
                )
            }
            guard let project = projectsModel.document.records.first(where: { $0.id == trimmed }) else {
                return .failure(id: request.id, code: "project_not_found", message: "未找到项目记录：\(trimmed)")
            }
            candidateSets.append([project.workspaceID])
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
        if let error = validateWaitParameters(request) {
            return failureResponse(id: request.id, error: error)
        }
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let project = config.associatedProject(in: projectsModel.records)
        if let rejection = diagnoseRunRejection(config: config, project: project, isRestart: isRestart) {
            return failureResponse(id: request.id, error: rejection)
        }

        let willRestartLiveSession = isRestart && runCoordinator.session(for: config.id)?.state.canRestart == true
        let previousExecutionID = willRestartLiveSession ? runCoordinator.session(for: config.id)?.currentExecution?.id : nil

        if willRestartLiveSession {
            runCoordinator.restart(config, project: project)
        } else {
            let result = runCoordinator.run(config, project: project)
            if case let .rejected(reason) = result {
                return .failure(id: request.id, code: "run_rejected", message: reason)
            }
        }

        let defaultWait = hasExplicitReadinessCondition(request) ? 15.0 : 2.0
        let waitOutcome = await waitForReadiness(
            configurationID: config.id,
            request: request,
            defaultWaitSeconds: defaultWait,
            isWaitCommand: false,
            previousExecutionIDToSkip: previousExecutionID
        )
        let ownedByPID = runCoordinator.ownedConfigurationByPID()
        let item = makeConfigurationItem(config, liveListeners: waitOutcome.liveListeners, ownedByPID: ownedByPID)
        let recent = tailText(runCoordinator.session(for: config.id)?.recentOutputText ?? "", maxLines: 40)
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(runAction: LocalControlRunActionPayload(
                action: isRestart ? "restart" : "start",
                configuration: item,
                recentOutput: recent.text.isEmpty ? nil : recent.text,
                waitSatisfied: waitOutcome.waitEvaluated ? waitOutcome.satisfied : nil,
                waitTimedOut: waitOutcome.waitEvaluated ? waitOutcome.timedOut : nil,
                waitReason: waitOutcome.waitEvaluated ? waitOutcome.reason : nil,
                matchedPort: waitOutcome.matchedPort
            ))
        )
    }

    private func handleRunWait(_ request: LocalControlRequest) async -> LocalControlResponse {
        if let error = validateWaitParameters(request) {
            return failureResponse(id: request.id, error: error)
        }
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let waitOutcome = await waitForReadiness(
            configurationID: config.id,
            request: request,
            defaultWaitSeconds: 15.0,
            isWaitCommand: true
        )
        let ownedByPID = runCoordinator.ownedConfigurationByPID()
        let item = makeConfigurationItem(config, liveListeners: waitOutcome.liveListeners, ownedByPID: ownedByPID)
        let recent = tailText(runCoordinator.session(for: config.id)?.currentRunOutputText ?? "", maxLines: 40)
        let payload = LocalControlRunActionPayload(
            action: "wait",
            configuration: item,
            recentOutput: recent.text.isEmpty ? nil : recent.text,
            waitSatisfied: waitOutcome.satisfied,
            waitTimedOut: waitOutcome.timedOut,
            waitReason: waitOutcome.reason,
            matchedPort: waitOutcome.matchedPort
        )
        if waitOutcome.satisfied {
            return .success(id: request.id, data: LocalControlResponsePayload(runAction: payload))
        }
        let code = waitOutcome.timedOut ? "wait_timeout" : "wait_failed"
        let message: String = switch waitOutcome.reason {
        case "timeout":
            "等待运行配置「\(config.name)」就绪超时（当前状态：\(item.statusTitle)）"
        case "failed":
            "运行配置「\(config.name)」等待期间启动或运行失败（\(item.failureMessage ?? item.statusTitle)）"
        default:
            "运行配置「\(config.name)」已结束或未在运行（当前状态：\(item.statusTitle)），提前退出等待"
        }
        return .failure(
            id: request.id,
            code: code,
            message: message,
            reason: waitOutcome.reason,
            hints: ["请通过 devenv logs \(config.id) --since-current-run 查看本次运行日志排查原因。"],
            data: LocalControlResponsePayload(runAction: payload)
        )
    }

    private func handleRunStop(_ request: LocalControlRequest) async -> LocalControlResponse {
        if let wait = request.waitSeconds, wait < 0 {
            return .failure(id: request.id, code: "invalid_argument", message: "waitSeconds 不能为负数")
        }
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let explicitWait = request.waitSeconds != nil
        let effectiveWait = min(max(request.waitSeconds ?? 0.15, 0), Self.maxWaitSeconds)

        runCoordinator.stop(configurationID: config.id)

        var settled = isStopSettled(for: config.id)
        if !settled, effectiveWait > 0 {
            let deadline = Date().addingTimeInterval(effectiveWait)
            while Date() < deadline {
                if isStopSettled(for: config.id) {
                    settled = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !settled {
                settled = isStopSettled(for: config.id)
            }
        }

        let liveListeners = await fetchLiveListeners()
        let ownedByPID = runCoordinator.ownedConfigurationByPID()
        let item = makeConfigurationItem(config, liveListeners: liveListeners, ownedByPID: ownedByPID)
        let stopState = runCoordinator.session(for: config.id)?.state ?? .inactive
        let stopFailed: Bool = if case .stopFailed = stopState { true } else { false }
        let waitReason: String? = if explicitWait {
            stopFailed ? "stop_failed" : (settled ? "stopped" : "timeout")
        } else {
            nil
        }

        return .success(
            id: request.id,
            data: LocalControlResponsePayload(runAction: LocalControlRunActionPayload(
                action: "stop",
                configuration: item,
                recentOutput: nil,
                waitSatisfied: explicitWait ? (settled && !stopFailed) : nil,
                waitTimedOut: explicitWait ? (!settled) : nil,
                waitReason: waitReason
            ))
        )
    }

    private func handleRunClose(_ request: LocalControlRequest) async -> LocalControlResponse {
        if let wait = request.waitSeconds, wait < 0 {
            return .failure(id: request.id, code: "invalid_argument", message: "waitSeconds 不能为负数")
        }
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let session = runCoordinator.session(for: config.id)
        let state = session?.state ?? .inactive
        let isRunningState: Bool = switch state {
        case .starting, .running, .stopping, .restarting: true
        case .inactive, .ready, .stopped, .exited, .launchFailed, .stopFailed, .restartFailed: false
        }

        if isRunningState, request.force != true {
            return .failure(
                id: request.id,
                code: "session_running",
                message: "运行配置「\(config.name)」当前处于「\(state.statusTitle)」，默认不允许直接关闭运行中会话。请先执行 devenv stop，或显式使用 devenv close --force 仅结束 DevEnv 托管会话（绝不强杀外部进程）。",
                reason: "session_running",
                hints: [
                    "先停止服务：devenv stop \(config.id) --wait 5",
                    "或强制关闭托管会话：devenv close \(config.id) --force",
                ]
            )
        }

        var hints: [String] = []
        if session == nil {
            hints.append("当前没有打开的终端会话，已保持关闭状态。")
        } else {
            runCoordinator.closeTerminal(configurationID: config.id)
            let waitSeconds = min(max(request.waitSeconds ?? 1.0, 0), Self.maxWaitSeconds)
            if waitSeconds > 0 {
                let deadline = Date().addingTimeInterval(waitSeconds)
                while Date() < deadline {
                    if let current = runCoordinator.session(for: config.id) {
                        if !current.state.isLive { break }
                        try? await Task.sleep(for: .milliseconds(50))
                    } else {
                        break
                    }
                }
            }
        }

        let liveListeners = await fetchLiveListeners()
        let ownedByPID = runCoordinator.ownedConfigurationByPID()
        let item = makeConfigurationItem(config, liveListeners: liveListeners, ownedByPID: ownedByPID)
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(runAction: LocalControlRunActionPayload(
                action: "close",
                configuration: item,
                recentOutput: nil,
                hints: hints
            ))
        )
    }

    private func handleRunClear(_ request: LocalControlRequest) async -> LocalControlResponse {
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let hadSession = runCoordinator.session(for: config.id) != nil
        runCoordinator.clearTerminal(configurationID: config.id)
        let liveListeners = await fetchLiveListeners()
        let ownedByPID = runCoordinator.ownedConfigurationByPID()
        let item = makeConfigurationItem(config, liveListeners: liveListeners, ownedByPID: ownedByPID)
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(runAction: LocalControlRunActionPayload(
                action: "clear",
                configuration: item,
                recentOutput: nil,
                hints: hadSession ? nil : ["当前无活动终端会话，无需清屏。"]
            ))
        )
    }

    private func handleRunFocus(_ request: LocalControlRequest) async -> LocalControlResponse {
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        guard let onFocusTerminal else {
            return .failure(
                id: request.id,
                code: "focus_unavailable",
                message: "当前 DevEnv 运行实例未挂载主窗口聚焦回调，无法聚焦终端。"
            )
        }

        let focused = onFocusTerminal(config.id, request.openInspector ?? false)
        guard focused else {
            return .failure(
                id: request.id,
                code: "focus_failed",
                message: "聚焦主窗口终端失败。"
            )
        }

        let liveListeners = await fetchLiveListeners()
        let ownedByPID = runCoordinator.ownedConfigurationByPID()
        let item = makeConfigurationItem(config, liveListeners: liveListeners, ownedByPID: ownedByPID)
        var hints: [String] = []
        if !item.isLive {
            hints.append("配置「\(config.name)」当前尚未运行（状态：\(item.statusTitle)），已定位至主窗口，可按需通过 devenv start 启动。")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(runAction: LocalControlRunActionPayload(
                action: "focus",
                configuration: item,
                recentOutput: nil,
                hints: hints
            ))
        )
    }

    private func handleRunOpen(_ request: LocalControlRequest) async -> LocalControlResponse {
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        guard let rawWebURL = config.webURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawWebURL.isEmpty else {
            return .failure(
                id: request.id,
                code: "web_url_not_configured",
                message: "运行配置「\(config.name)」尚未设置关联网页（webURL）。",
                hints: ["请先使用 devenv config update --id \(config.id) --web-url \"http://localhost:<PORT>\" 设置关联网页。"]
            )
        }
        guard let url = projectRunBrowserURL(rawWebURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return .failure(
                id: request.id,
                code: "invalid_web_url",
                message: "运行配置「\(config.name)」的关联网页仅支持 http/https 网址且必须包含有效主机名：\(rawWebURL)"
            )
        }
        guard openURL(url) else {
            return .failure(
                id: request.id,
                code: "open_url_failed",
                message: "打开关联网页失败：\(url.absoluteString)"
            )
        }

        let liveListeners = await fetchLiveListeners()
        let ownedByPID = runCoordinator.ownedConfigurationByPID()
        let item = makeConfigurationItem(config, liveListeners: liveListeners, ownedByPID: ownedByPID)
        var warnings: [String] = []
        if !item.isRunning {
            warnings.append("运行配置「\(config.name)」当前状态为「\(item.statusTitle)」，打开的网页可能暂时无法访问。")
        }
        return .success(
            id: request.id,
            data: LocalControlResponsePayload(runAction: LocalControlRunActionPayload(
                action: "open",
                configuration: item,
                recentOutput: nil,
                openedURL: url.absoluteString,
                warnings: warnings
            ))
        )
    }

    private func handleRunBatch(_ request: LocalControlRequest, isStart: Bool) async -> LocalControlResponse {
        if let wait = request.waitSeconds, wait < 0 {
            return .failure(id: request.id, code: "invalid_argument", message: "waitSeconds 不能为负数")
        }
        guard request.workspaceID != nil || request.workspaceName != nil else {
            return .failure(
                id: request.id,
                code: "invalid_argument",
                message: "工作区批量\(isStart ? "启动" : "停止")必须显式指定 --workspace"
            )
        }
        let workspace: Workspace
        switch resolveWorkspace(id: request.workspaceID, name: request.workspaceName) {
        case let .success(found):
            guard let found else {
                return .failure(id: request.id, code: "workspace_not_found", message: "未找到匹配的工作区")
            }
            workspace = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        var scopeConfigs = runCoordinator.runConfigurations(workspaceID: workspace.id)
        if request.projectID != nil || request.projectPath != nil {
            switch resolveProject(projectID: request.projectID, projectPath: request.projectPath, workspace: workspace) {
            case let .success(project):
                if let project {
                    scopeConfigs = scopeConfigs.filter { $0.projectID == project.id }
                }
            case let .failure(error):
                return failureResponse(id: request.id, error: error)
            }
        }

        if isStart {
            let actionable = runCoordinator.batchStartCandidates(in: scopeConfigs).filter { config in
                let project = config.associatedProject(in: projectsModel.records)
                return diagnoseRunRejection(config: config, project: project, isRestart: false) == nil
            }
            if actionable.count > Self.batchConfirmationThreshold, request.confirmed != true {
                let preview = actionable.prefix(6).map(\.name).joined(separator: "、")
                let more = actionable.count > 6 ? " 等 \(actionable.count) 个" : ""
                return .failure(
                    id: request.id,
                    code: "confirmation_required",
                    message: "工作区「\(workspace.name)」待启动运行配置共 \(actionable.count) 个（超过 \(Self.batchConfirmationThreshold) 个安全阈值：\(preview)\(more)），请确认后追加 --yes 执行批量启动。",
                    reason: "batch_threshold_exceeded",
                    hints: ["确认启动全部待启动服务：devenv start --workspace \(workspace.id) --yes"]
                )
            }

            var outcomes: [(config: ProjectRunConfiguration, outcome: String, reason: String?, message: String?)] = []
            var startedIDs: [String] = []
            for config in scopeConfigs {
                let currentState = runCoordinator.session(for: config.id)?.state ?? .inactive
                if !config.isEnabled {
                    outcomes.append((config, "skipped_disabled", "configuration_disabled", "运行配置已禁用"))
                    continue
                }
                if currentState == .running || currentState == .starting || currentState == .restarting {
                    outcomes.append((config, "already_running", nil, "已在运行中"))
                    continue
                }
                let project = config.associatedProject(in: projectsModel.records)
                if let rejection = diagnoseRunRejection(config: config, project: project, isRestart: false) {
                    outcomes.append((config, "rejected", rejection.reason, rejection.message))
                    continue
                }
                let result = runCoordinator.run(config, project: project)
                if case let .rejected(reason) = result {
                    outcomes.append((config, "rejected", "run_rejected", reason))
                } else {
                    outcomes.append((config, "started", nil, nil))
                    startedIDs.append(config.id)
                }
            }

            let waitSeconds = min(max(request.waitSeconds ?? 0.5, 0), Self.maxWaitSeconds)
            if !startedIDs.isEmpty, waitSeconds > 0 {
                let deadline = Date().addingTimeInterval(waitSeconds)
                while Date() < deadline {
                    let allSettled = startedIDs.allSatisfy { id in
                        let st = runCoordinator.session(for: id)?.state ?? .inactive
                        return st != .starting && st != .restarting
                    }
                    if allSettled { break }
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }

            var succeeded = 0
            var skipped = 0
            var failed = 0
            let results: [LocalControlBatchRunItem] = outcomes.map { entry in
                let st = runCoordinator.session(for: entry.config.id)?.state ?? .inactive
                var finalOutcome = entry.outcome
                var finalReason = entry.reason
                var finalMessage = entry.message
                if entry.outcome == "started" {
                    switch st {
                    case .launchFailed, .restartFailed, .stopFailed:
                        finalOutcome = "failed"
                        finalReason = sessionStateCode(st)
                        finalMessage = runCoordinator.session(for: entry.config.id)?.failureMessage ?? st.statusTitle
                        failed += 1
                    default:
                        succeeded += 1
                    }
                } else if entry.outcome == "already_running" || entry.outcome == "skipped_disabled" {
                    skipped += 1
                } else {
                    failed += 1
                }
                return LocalControlBatchRunItem(
                    configurationID: entry.config.id,
                    name: entry.config.name,
                    outcome: finalOutcome,
                    sessionState: sessionStateCode(st),
                    statusTitle: st.statusTitle,
                    reason: finalReason,
                    message: finalMessage
                )
            }

            return .success(
                id: request.id,
                data: LocalControlResponsePayload(batchRun: LocalControlBatchRunPayload(
                    action: "batchStart",
                    workspaceID: workspace.id,
                    workspaceName: workspace.name,
                    totalCount: results.count,
                    succeededCount: succeeded,
                    skippedCount: skipped,
                    failedCount: failed,
                    results: results
                ))
            )
        } else {
            let actionable = scopeConfigs.filter { config in
                let state = runCoordinator.session(for: config.id)?.state ?? .inactive
                return state == .running || state == .starting || state == .restarting
            }
            if actionable.count > Self.batchConfirmationThreshold, request.confirmed != true {
                let preview = actionable.prefix(6).map(\.name).joined(separator: "、")
                let more = actionable.count > 6 ? " 等 \(actionable.count) 个" : ""
                return .failure(
                    id: request.id,
                    code: "confirmation_required",
                    message: "工作区「\(workspace.name)」待停止运行中配置共 \(actionable.count) 个（超过 \(Self.batchConfirmationThreshold) 个安全阈值：\(preview)\(more)），请确认后追加 --yes 执行批量停止。",
                    reason: "batch_threshold_exceeded",
                    hints: ["确认停止全部运行中服务：devenv stop --workspace \(workspace.id) --yes"]
                )
            }

            var stoppedIDs: [String] = []
            var initialOutcomes: [(config: ProjectRunConfiguration, attempted: Bool)] = []
            for config in scopeConfigs {
                let state = runCoordinator.session(for: config.id)?.state ?? .inactive
                if state == .running || state == .starting || state == .restarting {
                    runCoordinator.stop(configurationID: config.id)
                    stoppedIDs.append(config.id)
                    initialOutcomes.append((config, true))
                } else {
                    initialOutcomes.append((config, false))
                }
            }

            let waitSeconds = min(max(request.waitSeconds ?? 0.3, 0), Self.maxWaitSeconds)
            if !stoppedIDs.isEmpty, waitSeconds > 0 {
                let deadline = Date().addingTimeInterval(waitSeconds)
                while Date() < deadline {
                    if stoppedIDs.allSatisfy({ isStopSettled(for: $0) }) { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }

            var succeeded = 0
            var skipped = 0
            var failed = 0
            let results: [LocalControlBatchRunItem] = initialOutcomes.map { entry in
                let st = runCoordinator.session(for: entry.config.id)?.state ?? .inactive
                if !entry.attempted {
                    skipped += 1
                    return LocalControlBatchRunItem(
                        configurationID: entry.config.id,
                        name: entry.config.name,
                        outcome: "already_stopped",
                        sessionState: sessionStateCode(st),
                        statusTitle: st.statusTitle
                    )
                }
                if case .stopFailed = st {
                    failed += 1
                    return LocalControlBatchRunItem(
                        configurationID: entry.config.id,
                        name: entry.config.name,
                        outcome: "failed",
                        sessionState: sessionStateCode(st),
                        statusTitle: st.statusTitle,
                        reason: "stop_failed",
                        message: runCoordinator.session(for: entry.config.id)?.failureMessage ?? st.statusTitle
                    )
                }
                succeeded += 1
                return LocalControlBatchRunItem(
                    configurationID: entry.config.id,
                    name: entry.config.name,
                    outcome: "stopped",
                    sessionState: sessionStateCode(st),
                    statusTitle: st.statusTitle
                )
            }

            return .success(
                id: request.id,
                data: LocalControlResponsePayload(batchRun: LocalControlBatchRunPayload(
                    action: "batchStop",
                    workspaceID: workspace.id,
                    workspaceName: workspace.name,
                    totalCount: results.count,
                    succeededCount: succeeded,
                    skippedCount: skipped,
                    failedCount: failed,
                    results: results
                ))
            )
        }
    }

    private func handleRunLogs(_ request: LocalControlRequest) -> LocalControlResponse {
        let config: ProjectRunConfiguration
        switch resolveConfigurationTarget(request, allowPositionalNameFallback: true, useRequestNameAsFilter: true) {
        case let .success(found):
            config = found
        case let .failure(error):
            return failureResponse(id: request.id, error: error)
        }

        let grepRegex: NSRegularExpression?
        if let rawPattern = request.grepPattern {
            guard !rawPattern.isEmpty else {
                return .failure(id: request.id, code: "invalid_argument", message: "--grep 匹配模式不能为空")
            }
            do {
                grepRegex = try NSRegularExpression(pattern: rawPattern)
            } catch {
                return .failure(id: request.id, code: "invalid_argument", message: "--grep 正则表达式无效：\(error.localizedDescription)")
            }
        } else {
            grepRegex = nil
        }

        let session = runCoordinator.session(for: config.id)
        let state = session?.state ?? .inactive
        let tailLines = min(max(request.tailLines ?? 100, 1), 5000)
        let sinceCurrentRun = request.sinceCurrentRun == true
        let sourceText = sinceCurrentRun ? (session?.currentRunOutputText ?? "") : (session?.recentOutputText ?? "")

        let totalLines: Int
        let matchedLines: Int?
        let outputText: String
        if let grepRegex {
            let allLines = sourceText.isEmpty ? [] : sourceText.components(separatedBy: "\n")
            totalLines = allLines.count
            let filtered = allLines.filter { line in
                let nsLine = line as NSString
                return grepRegex.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)) != nil
            }
            matchedLines = filtered.count
            outputText = filtered.count <= tailLines
                ? filtered.joined(separator: "\n")
                : filtered.suffix(tailLines).joined(separator: "\n")
        } else {
            let tailed = tailText(sourceText, maxLines: tailLines)
            totalLines = tailed.totalLines
            matchedLines = nil
            outputText = tailed.text
        }

        return .success(
            id: request.id,
            data: LocalControlResponsePayload(logs: LocalControlLogsPayload(
                configurationID: config.id,
                name: config.name,
                sessionState: sessionStateCode(state),
                statusTitle: state.statusTitle,
                lastExitCode: session?.lastExitCode,
                failureMessage: session?.failureMessage,
                totalLines: totalLines,
                output: outputText,
                matchedLines: matchedLines,
                sinceCurrentRun: sinceCurrentRun ? true : nil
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

    private enum ControlResult<T> {
        case success(T)
        case failure(LocalControlErrorPayload)
    }

    private func failureResponse(id: String, error: LocalControlErrorPayload) -> LocalControlResponse {
        .failure(id: id, code: error.code, message: error.message, reason: error.reason, hints: error.hints)
    }

    private func hasExplicitReadinessCondition(_ request: LocalControlRequest) -> Bool {
        request.waitPort != nil || request.waitAnyPort == true || request.waitLogPattern != nil
    }

    private func validateWaitParameters(_ request: LocalControlRequest) -> LocalControlErrorPayload? {
        if let wait = request.waitSeconds, wait < 0 {
            return LocalControlErrorPayload(code: "invalid_argument", message: "waitSeconds 不能为负数")
        }
        if let port = request.waitPort, !(1...65535).contains(port) {
            return LocalControlErrorPayload(code: "invalid_argument", message: "waitPort 必须在 1 到 65535 之间")
        }
        if let pattern = request.waitLogPattern {
            guard !pattern.isEmpty else {
                return LocalControlErrorPayload(code: "invalid_argument", message: "--wait-log 匹配模式不能为空")
            }
            if (try? NSRegularExpression(pattern: pattern)) == nil {
                return LocalControlErrorPayload(code: "invalid_argument", message: "--wait-log 正则表达式无效：\(pattern)")
            }
        }
        return nil
    }

    private func diagnoseRunRejection(
        config: ProjectRunConfiguration,
        project: ProjectRecord?,
        isRestart: Bool
    ) -> LocalControlErrorPayload? {
        if runCoordinator.activeDeletion?.configurationIDs.contains(config.id) == true {
            return LocalControlErrorPayload(
                code: "run_rejected",
                message: "运行配置「\(config.name)」正在执行删除，无法\(isRestart ? "重启" : "启动")。",
                reason: "deletion_in_progress"
            )
        }
        if !config.isEnabled {
            return LocalControlErrorPayload(
                code: "run_rejected",
                message: "运行配置「\(config.name)」已禁用，无法\(isRestart ? "重启" : "启动")。",
                reason: "configuration_disabled",
                hints: ["先启用配置：devenv config enable \(config.id)"]
            )
        }
        let hasInvalidAssoc = config.deletedProjectPath != nil || (config.projectID != nil && project == nil)
        if hasInvalidAssoc {
            return LocalControlErrorPayload(
                code: "run_rejected",
                message: "运行配置「\(config.name)」关联的项目已失效或已移出当前工作区，无法\(isRestart ? "重启" : "启动")。",
                reason: "project_association_invalid",
                hints: [
                    "重新关联同工作区项目：devenv config update --id \(config.id) --project-id <project-id>",
                    "或解除项目关联：devenv config update --id \(config.id) --clear-project",
                ]
            )
        }
        if let project {
            switch project.availability {
            case .available:
                break
            case .unknown:
                return LocalControlErrorPayload(
                    code: "run_rejected",
                    message: "项目「\(project.title)」正在确认目录可用性，请稍后重试。",
                    reason: "project_unavailable"
                )
            case let .unavailable(detail):
                return LocalControlErrorPayload(
                    code: "run_rejected",
                    message: "关联项目「\(project.title)」目录不可用（\(detail)），无法\(isRestart ? "重启" : "启动")。",
                    reason: "project_unavailable"
                )
            }
        }
        if config.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || config.command.contains("\0") {
            return LocalControlErrorPayload(
                code: "run_rejected",
                message: "运行配置「\(config.name)」启动命令为空或包含无效字符。",
                reason: "command_required"
            )
        }
        if !isRestart, let session = runCoordinator.session(for: config.id), !session.state.canStart {
            return LocalControlErrorPayload(
                code: "run_rejected",
                message: "运行配置「\(config.name)」终端正忙（当前状态：\(session.state.statusTitle)），请先停止或直接重启。",
                reason: "session_busy",
                hints: [
                    "重启服务：devenv restart \(config.id)",
                    "或先停止服务：devenv stop \(config.id) --wait 5",
                ]
            )
        }
        do {
            _ = try ProjectRunWorkingDirectory.resolve(projectRoot: project?.path, workingDirectory: config.workingDirectory)
        } catch {
            return LocalControlErrorPayload(
                code: "run_rejected",
                message: "运行配置「\(config.name)」工作目录不可访问：\(error.localizedDescription)",
                reason: "working_directory_inaccessible"
            )
        }
        return nil
    }

    private struct WaitReadinessOutcome {
        let waitEvaluated: Bool
        let satisfied: Bool
        let timedOut: Bool
        let reason: String
        let matchedPort: UInt16?
        let liveListeners: [PortListenerProcess]
    }

    private func waitForReadiness(
        configurationID: String,
        request: LocalControlRequest,
        defaultWaitSeconds: Double,
        isWaitCommand: Bool,
        previousExecutionIDToSkip: UUID? = nil
    ) async -> WaitReadinessOutcome {
        let wantsPort = request.waitPort != nil || request.waitAnyPort == true
        let targetPort = request.waitPort.map(UInt16.init)
        let logRegex = request.waitLogPattern.flatMap { try? NSRegularExpression(pattern: $0) }
        let hasExplicitCondition = wantsPort || logRegex != nil
        let waitEvaluated = isWaitCommand || hasExplicitCondition || request.waitSeconds != nil
        let waitSeconds = min(max(request.waitSeconds ?? defaultWaitSeconds, 0), Self.maxWaitSeconds)
        let deadline = Date().addingTimeInterval(waitSeconds)

        var lastListeners: [PortListenerProcess] = []
        var fetchedListenersOnLastEval = false

        func evaluateOnce(fetchPorts: Bool) async -> (done: Bool, satisfied: Bool, reason: String, matchedPort: UInt16?) {
            fetchedListenersOnLastEval = false
            let session = runCoordinator.session(for: configurationID)
            let state = session?.state ?? .inactive

            // First check session state machine: never satisfy readiness from stale ports/logs
            // while transitioning (starting/restarting/stopping/pending) or after exit/failure.
            switch state {
            case .launchFailed, .restartFailed, .stopFailed:
                return (true, false, "failed", nil)
            case .exited, .stopped, .inactive:
                return (true, false, "exited_early", nil)
            case .ready:
                if session?.hasPendingRunTransition == true {
                    return (false, false, "waiting", nil)
                }
                let hasNonZeroExit = (session?.lastExitCode ?? 0) != 0 || session?.failureMessage != nil
                if !hasExplicitCondition && !isWaitCommand {
                    return (true, !hasNonZeroExit, hasNonZeroExit ? "failed" : "exited_early", nil)
                }
                return (true, false, hasNonZeroExit ? "failed" : "exited_early", nil)
            case .starting, .restarting, .stopping:
                return (false, false, "waiting", nil)
            case .running:
                if session?.hasPendingRunTransition == true {
                    return (false, false, "waiting", nil)
                }
                if let previousExecutionIDToSkip,
                   session?.currentExecution?.id == previousExecutionIDToSkip {
                    return (false, false, "waiting", nil)
                }
                if !hasExplicitCondition {
                    return (true, true, "running", nil)
                }

                var matchedPort: UInt16?
                var portOK = !wantsPort
                if wantsPort && fetchPorts {
                    lastListeners = await fetchLiveListeners()
                    fetchedListenersOnLastEval = true
                    let ownedByPID = runCoordinator.ownedConfigurationByPID()
                    let ownedPorts = lastListeners
                        .filter { ownedByPID[$0.pid]?.id == configurationID }
                        .flatMap(\.bindings)
                        .map(\.port)
                    if let targetPort {
                        if ownedPorts.contains(targetPort) {
                            portOK = true
                            matchedPort = targetPort
                        }
                    } else if let firstPort = ownedPorts.sorted().first {
                        portOK = true
                        matchedPort = firstPort
                    }
                }

                let logOK: Bool
                if let logRegex {
                    let text = session?.currentRunOutputText ?? ""
                    let nsText = text as NSString
                    logOK = logRegex.firstMatch(in: text, range: NSRange(location: 0, length: nsText.length)) != nil
                } else {
                    logOK = true
                }

                if portOK && logOK {
                    let reason = (wantsPort && logRegex != nil)
                        ? "port_and_log_ready"
                        : (wantsPort ? "port_ready" : "log_matched")
                    return (true, true, reason, matchedPort)
                }
                return (false, false, "waiting", nil)
            }
        }

        while true {
            let check = await evaluateOnce(fetchPorts: wantsPort)
            if check.done {
                if !fetchedListenersOnLastEval {
                    lastListeners = await fetchLiveListeners()
                }
                return WaitReadinessOutcome(
                    waitEvaluated: waitEvaluated,
                    satisfied: check.satisfied,
                    timedOut: false,
                    reason: check.reason,
                    matchedPort: check.matchedPort,
                    liveListeners: lastListeners
                )
            }
            if Date() >= deadline {
                if !fetchedListenersOnLastEval {
                    lastListeners = await fetchLiveListeners()
                }
                return WaitReadinessOutcome(
                    waitEvaluated: waitEvaluated,
                    satisfied: false,
                    timedOut: true,
                    reason: "timeout",
                    matchedPort: nil,
                    liveListeners: lastListeners
                )
            }
            try? await Task.sleep(for: .milliseconds(wantsPort ? 120 : 80))
        }
    }

    private func isStopSettled(for configurationID: String) -> Bool {
        guard let session = runCoordinator.session(for: configurationID) else { return true }
        switch session.state {
        case .inactive, .stopped, .exited, .launchFailed, .stopFailed, .restartFailed:
            return true
        case .ready:
            return !session.hasPendingRunTransition
        case .starting, .running, .stopping, .restarting:
            return false
        }
    }

    private func matchesStateFilter(
        state: ProjectRunSessionState,
        session: ProjectRunSession?,
        filters: Set<String>
    ) -> Bool {
        let code = sessionStateCode(state).lowercased()
        if filters.contains(code) { return true }
        if filters.contains("running"), state == .running || state == .starting || state == .restarting {
            return true
        }
        if filters.contains("live") || filters.contains("active"), state.isLive {
            return true
        }
        if filters.contains("idle"), !state.isLive || state == .ready {
            return true
        }
        if filters.contains("failed") {
            switch state {
            case .launchFailed, .stopFailed, .restartFailed:
                return true
            case let .exited(exitCode):
                return exitCode != 0
            case .ready:
                return (session?.lastExitCode ?? 0) != 0 || session?.failureMessage != nil
            default:
                break
            }
        }
        return false
    }

    private func buildPortsPayload() async -> LocalControlPortsPayload {
        let liveListeners = await fetchLiveListeners()
        let ownedByPID = runCoordinator.ownedConfigurationByPID()
        return DevEnvPortInspector.inspectPorts(
            liveListeners: liveListeners,
            configurations: projectsModel.document.runConfigurations,
            workspaces: projectsModel.document.workspaces,
            ownedConfigurationByPID: ownedByPID
        )
    }

    private func fetchLiveListeners() async -> [PortListenerProcess] {
        let scanner = scanListeningPorts
        return await Task.detached(priority: .utility) {
            scanner()
        }.value
    }

    private func resolveWorkspace(id: String?, name: String?) -> ControlResult<Workspace?> {
        var resolvedByID: Workspace?
        var resolvedByName: Workspace?

        if let rawID = id {
            let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "工作区标识（--workspace）不能为空"))
            }
            if let exact = projectsModel.document.workspaces.first(where: { $0.id == trimmed }) {
                resolvedByID = exact
            } else {
                let byName = projectsModel.document.workspaces.filter {
                    $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
                }
                if byName.isEmpty {
                    return .failure(LocalControlErrorPayload(code: "workspace_not_found", message: "未找到匹配的工作区：\(trimmed)"))
                }
                if byName.count > 1 {
                    let list = byName.map { "\($0.name) [\($0.id)]" }.joined(separator: "、")
                    return .failure(LocalControlErrorPayload(
                        code: "ambiguous_workspace",
                        message: "存在多个同名工作区（\(list)），请使用精确工作区 ID 消歧"
                    ))
                }
                resolvedByID = byName[0]
            }
        }

        if let rawName = name {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "工作区名称（--workspace-name）不能为空"))
            }
            let matches = projectsModel.document.workspaces.filter {
                $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
            }
            if matches.isEmpty {
                return .failure(LocalControlErrorPayload(code: "workspace_not_found", message: "未找到匹配的工作区：\(trimmed)"))
            }
            if matches.count > 1 {
                let list = matches.map { "\($0.name) [\($0.id)]" }.joined(separator: "、")
                return .failure(LocalControlErrorPayload(
                    code: "ambiguous_workspace",
                    message: "存在多个同名工作区（\(list)），请使用精确工作区 ID 消歧"
                ))
            }
            resolvedByName = matches[0]
        }

        if let ws1 = resolvedByID, let ws2 = resolvedByName, ws1.id != ws2.id {
            return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "指定的 --workspace 与 --workspace-name 指向不同工作区"))
        }
        return .success(resolvedByID ?? resolvedByName)
    }

    private func resolveProject(
        projectID: String?,
        projectPath: String?,
        workspace: Workspace?
    ) -> ControlResult<ProjectRecord?> {
        var matchedByID: ProjectRecord?
        if let rawID = projectID {
            let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "项目 ID 不能为空"))
            }
            guard let record = projectsModel.document.records.first(where: { $0.id == trimmed }) else {
                return .failure(LocalControlErrorPayload(code: "project_not_found", message: "未找到项目记录：\(trimmed)"))
            }
            if let workspace, record.workspaceID != workspace.id {
                return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "项目记录「\(record.title)」不属于指定工作区「\(workspace.name)」"))
            }
            matchedByID = record
        }

        var matchedByPath: ProjectRecord?
        if let rawPath = projectPath {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "项目路径不能为空"))
            }
            let discovery = ProjectDiscovery()
            let canonical = discovery.canonicalPath(URL(fileURLWithPath: trimmed, isDirectory: true))
            let candidates = projectsModel.document.records.filter { record in
                let recCanonical = discovery.canonicalPath(URL(fileURLWithPath: record.path, isDirectory: true))
                return recCanonical == canonical && (workspace == nil || record.workspaceID == workspace?.id)
            }
            if candidates.isEmpty {
                return .failure(LocalControlErrorPayload(code: "project_not_found", message: "未找到路径对应的项目记录：\(trimmed)"))
            }
            if candidates.count > 1 {
                let list = candidates.map { rec -> String in
                    let wsName = projectsModel.document.workspaces.first(where: { $0.id == rec.workspaceID })?.name ?? rec.workspaceID
                    return "\(rec.title) [\(rec.id)] @ \(wsName) [\(rec.workspaceID)]"
                }.joined(separator: "、")
                return .failure(LocalControlErrorPayload(
                    code: "ambiguous_project",
                    message: "路径「\(trimmed)」匹配到多个项目记录（\(list)），请使用 --project-id 或补充 --workspace 消歧"
                ))
            }
            matchedByPath = candidates[0]
        }

        if let p1 = matchedByID, let p2 = matchedByPath, p1.id != p2.id {
            return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "指定的 --project-id 与 --project-path 指向不同项目记录"))
        }
        return .success(matchedByID ?? matchedByPath)
    }

    private func resolveConfigurationTarget(
        _ request: LocalControlRequest,
        allowPositionalNameFallback: Bool,
        useRequestNameAsFilter: Bool
    ) -> ControlResult<ProjectRunConfiguration> {
        let workspaceFilter: Workspace?
        switch resolveWorkspace(id: request.workspaceID, name: request.workspaceName) {
        case let .success(ws):
            workspaceFilter = ws
        case let .failure(error):
            return .failure(error)
        }

        let explicitProject: ProjectRecord?
        if request.projectID != nil {
            switch resolveProject(projectID: request.projectID, projectPath: nil, workspace: workspaceFilter) {
            case let .success(proj):
                explicitProject = proj
            case let .failure(error):
                return .failure(error)
            }
        } else {
            explicitProject = nil
        }

        let canonicalProjectPath: String?
        if let rawPath = request.projectPath {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "项目路径不能为空"))
            }
            canonicalProjectPath = ProjectDiscovery().canonicalPath(URL(fileURLWithPath: trimmed, isDirectory: true))
        } else {
            canonicalProjectPath = nil
        }

        let matchedPathProjectIDs: Set<String>
        if let canonicalProjectPath {
            let discovery = ProjectDiscovery()
            matchedPathProjectIDs = Set(projectsModel.document.records.compactMap { record in
                if let workspaceFilter, record.workspaceID != workspaceFilter.id { return nil }
                let recCanonical = discovery.canonicalPath(URL(fileURLWithPath: record.path, isDirectory: true))
                return recCanonical == canonicalProjectPath ? record.id : nil
            })
        } else {
            matchedPathProjectIDs = []
        }

        func matchesScope(_ config: ProjectRunConfiguration) -> Bool {
            if let workspaceFilter, config.workspaceID != workspaceFilter.id { return false }
            if let explicitProject, config.projectID != explicitProject.id { return false }
            if let canonicalProjectPath {
                let matchesProject = config.projectID.map(matchedPathProjectIDs.contains) == true
                let resolvedCwd = resolvedWorkingDirectoryPath(for: config).map {
                    ProjectDiscovery().canonicalPath(URL(fileURLWithPath: $0, isDirectory: true))
                }
                let matchesCwd = resolvedCwd == canonicalProjectPath
                    || (resolvedCwd?.hasPrefix(canonicalProjectPath + "/") == true)
                if !matchesProject && !matchesCwd { return false }
            }
            return true
        }

        let allConfigs = runCoordinator.runConfigurations()

        if let rawConfigID = request.configurationID {
            let trimmed = rawConfigID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "运行配置标识不能为空"))
            }
            if let exact = allConfigs.first(where: { $0.id == trimmed }) {
                if !matchesScope(exact) {
                    return .failure(LocalControlErrorPayload(
                        code: "invalid_argument",
                        message: "指定的运行配置「\(exact.name)」与工作区或项目过滤条件冲突"
                    ))
                }
                if useRequestNameAsFilter,
                   let reqName = request.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !reqName.isEmpty,
                   exact.name.localizedCaseInsensitiveCompare(reqName) != .orderedSame {
                    return .failure(LocalControlErrorPayload(
                        code: "invalid_argument",
                        message: "指定的运行配置 ID 与 --name 不匹配"
                    ))
                }
                return .success(exact)
            }
            guard allowPositionalNameFallback else {
                return .failure(LocalControlErrorPayload(code: "configuration_not_found", message: "未找到指定运行配置：\(trimmed)"))
            }
            let byName = allConfigs.filter {
                matchesScope($0) && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
            }
            if byName.isEmpty {
                return .failure(LocalControlErrorPayload(code: "configuration_not_found", message: "未找到指定运行配置：\(trimmed)"))
            }
            if byName.count > 1 {
                let list = byName.map { cfg -> String in
                    let wsName = projectsModel.document.workspaces.first(where: { $0.id == cfg.workspaceID })?.name ?? cfg.workspaceID
                    return "\(cfg.name) [\(cfg.id)] @ \(wsName)"
                }.joined(separator: "、")
                return .failure(LocalControlErrorPayload(
                    code: "ambiguous_configuration",
                    message: "匹配到多个同名运行配置（\(list)），请使用精确配置 ID 或补充 --workspace / --project-path / --project-id 消歧"
                ))
            }
            return .success(byName[0])
        }

        if useRequestNameAsFilter, let rawName = request.name {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(LocalControlErrorPayload(code: "invalid_argument", message: "运行配置名称（--name）不能为空"))
            }
            let matches = allConfigs.filter {
                matchesScope($0) && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
            }
            if matches.isEmpty {
                return .failure(LocalControlErrorPayload(code: "configuration_not_found", message: "未找到匹配的运行配置：\(trimmed)"))
            }
            if matches.count > 1 {
                let list = matches.map { cfg -> String in
                    let wsName = projectsModel.document.workspaces.first(where: { $0.id == cfg.workspaceID })?.name ?? cfg.workspaceID
                    return "\(cfg.name) [\(cfg.id)] @ \(wsName)"
                }.joined(separator: "、")
                return .failure(LocalControlErrorPayload(
                    code: "ambiguous_configuration",
                    message: "匹配到多个同名运行配置（\(list)），请使用精确配置 ID 或补充 --workspace / --project-path / --project-id 消歧"
                ))
            }
            return .success(matches[0])
        }

        return .failure(LocalControlErrorPayload(
            code: "invalid_argument",
            message: "必须指定运行配置 ID，或通过 --name（配合 --workspace / --project-path / --project-id）定位目标"
        ))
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
        let cachedRepo = projectsModel.repositoryState(for: project)
        let repoState: ProjectRepositoryState = if cachedRepo != .unknown {
            cachedRepo
        } else if FileManager.default.fileExists(atPath: project.path) {
            ProjectRepositoryState.read(projectRoot: project.path)
        } else {
            .unknown
        }
        let gitBranch: String? = switch repoState {
        case let .branch(branch): branch
        case let .detached(sha): "detached@\(sha)"
        case .nonGit, .unknown: nil
        }
        return LocalControlProjectItem(
            id: project.id,
            workspaceID: project.workspaceID,
            title: project.title,
            path: project.path,
            availability: availability,
            environmentInjectionCommand: project.normalizedEnvironmentInjectionCommand,
            gitBranch: gitBranch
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
        liveListeners: [PortListenerProcess],
        ownedByPID: [Int32: ProjectRunConfiguration]
    ) -> LocalControlConfigurationItem {
        let workspaceName = projectsModel.document.workspaces.first { $0.id == configuration.workspaceID }?.name
            ?? configuration.workspaceID
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let liveOwnedPIDs: Set<pid_t>? = state.isLive ? session?.ownedProcessIDs : nil
        let hasInvalidAssociation = configuration.deletedProjectPath != nil
            || (configuration.projectID != nil && project == nil)

        var listeners: [LocalControlListenerItem] = []
        if state.isLive {
            for process in liveListeners where ownedByPID[process.pid]?.id == configuration.id {
                for binding in process.bindings {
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
            autoOpenWebDelaySeconds: configuration.autoOpenWebDelaySeconds,
            isEnabled: configuration.isEnabled,
            hasInvalidProjectAssociation: hasInvalidAssociation,
            effectiveEnvironmentInjection: project?.normalizedEnvironmentInjectionCommand,
            sessionState: sessionStateCode(state),
            statusTitle: state.statusTitle,
            isLive: state.isLive,
            isRunning: state == .running || state == .starting || state == .restarting,
            isReady: state == .ready,
            startedAt: session?.startedAt,
            lastExitCode: session?.lastExitCode,
            failureMessage: session?.failureMessage,
            ownedProcessIDs: liveOwnedPIDs.map { $0.sorted() },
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

    var onFocusTerminal: (@MainActor (String, Bool) -> Bool)? {
        get { handler.onFocusTerminal }
        set { handler.onFocusTerminal = newValue }
    }

    init(
        projectsModel: ProjectsViewModel,
        runCoordinator: ProjectRunCoordinator,
        socketURL: URL = LocalControlConfiguration.defaultSocketURL(),
        defaults: UserDefaults = .standard,
        scanListeningPorts: @escaping @Sendable () -> [PortListenerProcess] = { PortScanner().scanProcesses() }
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
            scanListeningPorts: scanListeningPorts,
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
