import Darwin
import Foundation

enum LocalControlConfiguration {
    static let enabledDefaultsKey = "DevEnv.localControlEnabled"
    static let defaultEnabled = true
    static let allowAccountCredentialsDefaultsKey = "DevEnv.localControlAllowAccountCredentials"
    static let defaultAllowAccountCredentials = true
    static let maxMessageBytes = 4 * 1024 * 1024
    static let defaultClientTimeoutSeconds: Double = 30.0
    static let defaultServerReadTimeoutSeconds: Double = 10.0
    static let defaultServerWriteTimeoutSeconds: Double = 30.0
    static let defaultAutoLaunchTimeoutSeconds: Double = 10.0
    static let maxConcurrentConnections = 16

    static func defaultSocketURL(
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["DEVENV_SOCKET"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let appSupportRun = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DevEnv", isDirectory: true)
            .appendingPathComponent("run", isDirectory: true)
            .appendingPathComponent("control.sock")
        if isValidUnixSocketPath(appSupportRun.path) {
            return appSupportRun
        }
        // Per-user 0700 temporary directory on macOS (/var/folders/.../T/)
        let userTemp = fileManager.temporaryDirectory
            .appendingPathComponent("devenv-run", isDirectory: true)
            .appendingPathComponent("control.sock")
        if isValidUnixSocketPath(userTemp.path) {
            return userTemp
        }
        return URL(fileURLWithPath: "/tmp/devenv-\(getuid())/control.sock")
    }

    static func isValidUnixSocketPath(_ path: String) -> Bool {
        var addr = sockaddr_un()
        let maxLength = MemoryLayout.size(ofValue: addr.sun_path)
        return !path.isEmpty && path.utf8.count < maxLength
    }
}

enum LocalControlAction: String, Codable, Sendable {
    case ping
    case status
    case list
    case workspaceCreate = "workspace.create"
    case workspaceRename = "workspace.rename"
    case projectAdd = "project.add"
    case projectRename = "project.rename"
    case projectMove = "project.move"
    case projectSetEnvInjection = "project.setEnvInjection"
    case configCreate = "config.create"
    case configUpdate = "config.update"
    case configMove = "config.move"
    case configDisable = "config.disable"
    case configEnable = "config.enable"
    case workspaceAccounts = "workspace.accounts"
    case runStart = "run.start"
    case runStop = "run.stop"
    case runRestart = "run.restart"
    case runWait = "run.wait"
    case runClose = "run.close"
    case runClear = "run.clear"
    case runFocus = "run.focus"
    case runOpen = "run.open"
    case runBatchStart = "run.batchStart"
    case runBatchStop = "run.batchStop"
    case runLogs = "run.logs"
    case portsList = "ports.list"
    case portsRecommend = "ports.recommend"
}

struct LocalControlRequest: Codable, Sendable {
    let id: String
    let action: String
    let workspaceID: String?
    let workspaceName: String?
    let targetWorkspaceID: String?
    let targetWorkspaceName: String?
    let projectID: String?
    let projectPath: String?
    let configurationID: String?
    let name: String?
    let title: String?
    let command: String?
    let workingDirectory: String?
    let webURL: String?
    let clearWebURL: Bool?
    let clearProject: Bool?
    let autoOpenWeb: Bool?
    let autoOpenWebDelaySeconds: Int?
    let includeRelated: Bool?
    let startAfterCreate: Bool?
    let environmentInjectionCommand: String?
    let clearEnvironmentInjection: Bool?
    let reuseExisting: Bool?
    let runningOnly: Bool?
    let stateFilter: [String]?
    let compact: Bool?
    let waitSeconds: Double?
    let waitPort: Int?
    let waitAnyPort: Bool?
    let waitLogPattern: String?
    let tailLines: Int?
    let grepPattern: String?
    let sinceCurrentRun: Bool?
    let force: Bool?
    let openInspector: Bool?
    let confirmed: Bool?
    let preferredPort: Int?
    let rangeStart: Int?
    let rangeEnd: Int?
    let excludePorts: [Int]?
    let accountQuery: String?
    let revealCredentials: Bool?

    init(
        id: String = UUID().uuidString,
        action: String,
        workspaceID: String? = nil,
        workspaceName: String? = nil,
        targetWorkspaceID: String? = nil,
        targetWorkspaceName: String? = nil,
        projectID: String? = nil,
        projectPath: String? = nil,
        configurationID: String? = nil,
        name: String? = nil,
        title: String? = nil,
        command: String? = nil,
        workingDirectory: String? = nil,
        webURL: String? = nil,
        clearWebURL: Bool? = nil,
        clearProject: Bool? = nil,
        autoOpenWeb: Bool? = nil,
        autoOpenWebDelaySeconds: Int? = nil,
        includeRelated: Bool? = nil,
        startAfterCreate: Bool? = nil,
        environmentInjectionCommand: String? = nil,
        clearEnvironmentInjection: Bool? = nil,
        reuseExisting: Bool? = nil,
        runningOnly: Bool? = nil,
        stateFilter: [String]? = nil,
        compact: Bool? = nil,
        waitSeconds: Double? = nil,
        waitPort: Int? = nil,
        waitAnyPort: Bool? = nil,
        waitLogPattern: String? = nil,
        tailLines: Int? = nil,
        grepPattern: String? = nil,
        sinceCurrentRun: Bool? = nil,
        force: Bool? = nil,
        openInspector: Bool? = nil,
        confirmed: Bool? = nil,
        preferredPort: Int? = nil,
        rangeStart: Int? = nil,
        rangeEnd: Int? = nil,
        excludePorts: [Int]? = nil,
        accountQuery: String? = nil,
        revealCredentials: Bool? = nil
    ) {
        self.id = id
        self.action = action
        self.workspaceID = workspaceID
        self.workspaceName = workspaceName
        self.targetWorkspaceID = targetWorkspaceID
        self.targetWorkspaceName = targetWorkspaceName
        self.projectID = projectID
        self.projectPath = projectPath
        self.configurationID = configurationID
        self.name = name
        self.title = title
        self.command = command
        self.workingDirectory = workingDirectory
        self.webURL = webURL
        self.clearWebURL = clearWebURL
        self.clearProject = clearProject
        self.autoOpenWeb = autoOpenWeb
        self.autoOpenWebDelaySeconds = autoOpenWebDelaySeconds
        self.includeRelated = includeRelated
        self.startAfterCreate = startAfterCreate
        self.environmentInjectionCommand = environmentInjectionCommand
        self.clearEnvironmentInjection = clearEnvironmentInjection
        self.reuseExisting = reuseExisting
        self.runningOnly = runningOnly
        self.stateFilter = stateFilter
        self.compact = compact
        self.waitSeconds = waitSeconds
        self.waitPort = waitPort
        self.waitAnyPort = waitAnyPort
        self.waitLogPattern = waitLogPattern
        self.tailLines = tailLines
        self.grepPattern = grepPattern
        self.sinceCurrentRun = sinceCurrentRun
        self.force = force
        self.openInspector = openInspector
        self.confirmed = confirmed
        self.preferredPort = preferredPort
        self.rangeStart = rangeStart
        self.rangeEnd = rangeEnd
        self.excludePorts = excludePorts
        self.accountQuery = accountQuery
        self.revealCredentials = revealCredentials
    }
}

struct LocalControlErrorPayload: Codable, Equatable, Sendable {
    let code: String
    let message: String
    let reason: String?
    let hints: [String]?

    init(
        code: String,
        message: String,
        reason: String? = nil,
        hints: [String]? = nil
    ) {
        self.code = code
        self.message = message
        self.reason = reason
        self.hints = hints?.isEmpty == false ? hints : nil
    }
}

struct LocalControlPingPayload: Codable, Equatable, Sendable {
    let appVersion: String
    let appBuild: String
    let pid: Int32
    let socketPath: String
    let schemaVersion: Int
}

struct LocalControlWorkspaceItem: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let isSelected: Bool
    let accounts: [LocalControlAccountSummaryItem]
}

struct LocalControlProjectItem: Codable, Equatable, Sendable {
    let id: String
    let workspaceID: String
    let title: String
    let path: String
    let availability: String
    let environmentInjectionCommand: String?
    let gitBranch: String?

    init(
        id: String,
        workspaceID: String,
        title: String,
        path: String,
        availability: String,
        environmentInjectionCommand: String?,
        gitBranch: String? = nil
    ) {
        self.id = id
        self.workspaceID = workspaceID
        self.title = title
        self.path = path
        self.availability = availability
        self.environmentInjectionCommand = environmentInjectionCommand
        self.gitBranch = gitBranch
    }
}

struct LocalControlListenerItem: Codable, Equatable, Sendable {
    let address: String
    let port: UInt16
    let family: String
    let isLoopback: Bool
}

struct LocalControlAccountSummaryItem: Codable, Equatable, Sendable {
    let id: String
    let label: String?
    let username: String
    let loginURL: String?
    let note: String?
    let isDefault: Bool
    let hasPassword: Bool
}

struct LocalControlAccountCredentialItem: Codable, Equatable, Sendable {
    let id: String
    let label: String?
    let username: String
    let password: String?
    let loginURL: String?
    let note: String?
    let isDefault: Bool
    let hasPassword: Bool
}

struct LocalControlAccountsPayload: Codable, Equatable, Sendable {
    let workspaceID: String
    let workspaceName: String
    let revealed: Bool
    let defaultAccountID: String?
    let accounts: [LocalControlAccountCredentialItem]
}

struct LocalControlConfigurationItem: Codable, Equatable, Sendable {
    let id: String
    let workspaceID: String
    let workspaceName: String
    let projectID: String?
    let projectTitle: String?
    let projectPath: String?
    let name: String
    let command: String
    let workingDirectory: String
    let resolvedWorkingDirectory: String?
    let webURL: String?
    let autoOpenWeb: Bool
    let autoOpenWebDelaySeconds: Int?
    let isEnabled: Bool
    let hasInvalidProjectAssociation: Bool?
    let effectiveEnvironmentInjection: String?
    let sessionState: String
    let statusTitle: String
    let isLive: Bool
    let isRunning: Bool
    let isReady: Bool
    let startedAt: Date?
    let lastExitCode: Int32?
    let failureMessage: String?
    let ownedProcessIDs: [Int32]?
    let listeners: [LocalControlListenerItem]

    init(
        id: String,
        workspaceID: String,
        workspaceName: String,
        projectID: String?,
        projectTitle: String?,
        projectPath: String?,
        name: String,
        command: String,
        workingDirectory: String,
        resolvedWorkingDirectory: String?,
        webURL: String?,
        autoOpenWeb: Bool,
        autoOpenWebDelaySeconds: Int? = nil,
        isEnabled: Bool,
        hasInvalidProjectAssociation: Bool? = nil,
        effectiveEnvironmentInjection: String? = nil,
        sessionState: String,
        statusTitle: String,
        isLive: Bool,
        isRunning: Bool,
        isReady: Bool,
        startedAt: Date?,
        lastExitCode: Int32?,
        failureMessage: String?,
        ownedProcessIDs: [Int32]?,
        listeners: [LocalControlListenerItem]
    ) {
        self.id = id
        self.workspaceID = workspaceID
        self.workspaceName = workspaceName
        self.projectID = projectID
        self.projectTitle = projectTitle
        self.projectPath = projectPath
        self.name = name
        self.command = command
        self.workingDirectory = workingDirectory
        self.resolvedWorkingDirectory = resolvedWorkingDirectory
        self.webURL = webURL
        self.autoOpenWeb = autoOpenWeb
        self.autoOpenWebDelaySeconds = autoOpenWebDelaySeconds
        self.isEnabled = isEnabled
        self.hasInvalidProjectAssociation = hasInvalidProjectAssociation
        self.effectiveEnvironmentInjection = effectiveEnvironmentInjection
        self.sessionState = sessionState
        self.statusTitle = statusTitle
        self.isLive = isLive
        self.isRunning = isRunning
        self.isReady = isReady
        self.startedAt = startedAt
        self.lastExitCode = lastExitCode
        self.failureMessage = failureMessage
        self.ownedProcessIDs = ownedProcessIDs
        self.listeners = listeners
    }
}

struct LocalControlStatusPayload: Codable, Equatable, Sendable {
    let workspaces: [LocalControlWorkspaceItem]
    let projects: [LocalControlProjectItem]
    let configurations: [LocalControlConfigurationItem]
}

struct LocalControlWorkspaceMutationPayload: Codable, Equatable, Sendable {
    let workspace: LocalControlWorkspaceItem
    let created: Bool
    let warnings: [String]?
    let hints: [String]?

    init(
        workspace: LocalControlWorkspaceItem,
        created: Bool,
        warnings: [String]? = nil,
        hints: [String]? = nil
    ) {
        self.workspace = workspace
        self.created = created
        self.warnings = warnings?.isEmpty == false ? warnings : nil
        self.hints = hints?.isEmpty == false ? hints : nil
    }
}

struct LocalControlProjectMutationPayload: Codable, Equatable, Sendable {
    let project: LocalControlProjectItem
    let workspace: LocalControlWorkspaceItem
    let created: Bool
    let warnings: [String]?
    let hints: [String]?

    init(
        project: LocalControlProjectItem,
        workspace: LocalControlWorkspaceItem,
        created: Bool,
        warnings: [String]? = nil,
        hints: [String]? = nil
    ) {
        self.project = project
        self.workspace = workspace
        self.created = created
        self.warnings = warnings?.isEmpty == false ? warnings : nil
        self.hints = hints?.isEmpty == false ? hints : nil
    }
}

struct LocalControlConfigurationMutationPayload: Codable, Equatable, Sendable {
    let configuration: LocalControlConfigurationItem
    let created: Bool
    let warnings: [String]?
    let hints: [String]?

    init(
        configuration: LocalControlConfigurationItem,
        created: Bool,
        warnings: [String]? = nil,
        hints: [String]? = nil
    ) {
        self.configuration = configuration
        self.created = created
        self.warnings = warnings?.isEmpty == false ? warnings : nil
        self.hints = hints?.isEmpty == false ? hints : nil
    }
}

struct LocalControlRunActionPayload: Codable, Equatable, Sendable {
    let action: String
    let configuration: LocalControlConfigurationItem
    let recentOutput: String?
    let waitSatisfied: Bool?
    let waitTimedOut: Bool?
    let waitReason: String?
    let matchedPort: UInt16?
    let openedURL: String?
    let warnings: [String]?
    let hints: [String]?

    init(
        action: String,
        configuration: LocalControlConfigurationItem,
        recentOutput: String?,
        waitSatisfied: Bool? = nil,
        waitTimedOut: Bool? = nil,
        waitReason: String? = nil,
        matchedPort: UInt16? = nil,
        openedURL: String? = nil,
        warnings: [String]? = nil,
        hints: [String]? = nil
    ) {
        self.action = action
        self.configuration = configuration
        self.recentOutput = recentOutput
        self.waitSatisfied = waitSatisfied
        self.waitTimedOut = waitTimedOut
        self.waitReason = waitReason
        self.matchedPort = matchedPort
        self.openedURL = openedURL
        self.warnings = warnings?.isEmpty == false ? warnings : nil
        self.hints = hints?.isEmpty == false ? hints : nil
    }
}

struct LocalControlBatchRunItem: Codable, Equatable, Sendable {
    let configurationID: String
    let name: String
    let outcome: String
    let sessionState: String
    let statusTitle: String
    let reason: String?
    let message: String?

    init(
        configurationID: String,
        name: String,
        outcome: String,
        sessionState: String,
        statusTitle: String,
        reason: String? = nil,
        message: String? = nil
    ) {
        self.configurationID = configurationID
        self.name = name
        self.outcome = outcome
        self.sessionState = sessionState
        self.statusTitle = statusTitle
        self.reason = reason
        self.message = message
    }
}

struct LocalControlBatchRunPayload: Codable, Equatable, Sendable {
    let action: String
    let workspaceID: String
    let workspaceName: String
    let totalCount: Int
    let succeededCount: Int
    let skippedCount: Int
    let failedCount: Int
    let results: [LocalControlBatchRunItem]
}

struct LocalControlLogsPayload: Codable, Equatable, Sendable {
    let configurationID: String
    let name: String
    let sessionState: String
    let statusTitle: String
    let lastExitCode: Int32?
    let failureMessage: String?
    let totalLines: Int
    let output: String
    let matchedLines: Int?
    let sinceCurrentRun: Bool?

    init(
        configurationID: String,
        name: String,
        sessionState: String,
        statusTitle: String,
        lastExitCode: Int32?,
        failureMessage: String?,
        totalLines: Int,
        output: String,
        matchedLines: Int? = nil,
        sinceCurrentRun: Bool? = nil
    ) {
        self.configurationID = configurationID
        self.name = name
        self.sessionState = sessionState
        self.statusTitle = statusTitle
        self.lastExitCode = lastExitCode
        self.failureMessage = failureMessage
        self.totalLines = totalLines
        self.output = output
        self.matchedLines = matchedLines
        self.sinceCurrentRun = sinceCurrentRun
    }
}

struct LocalControlLivePortItem: Codable, Equatable, Sendable {
    let port: UInt16
    let address: String
    let family: String
    let isLoopback: Bool
    let pid: Int32
    let processName: String
    let attributionName: String?
    let attributionPath: String?
    let ownedByConfigurationID: String?
    let ownedByConfigurationName: String?
}

struct LocalControlConfiguredPortItem: Codable, Equatable, Sendable {
    let port: UInt16
    let source: String
    let workspaceID: String
    let workspaceName: String
    let configurationID: String
    let configurationName: String
}

struct LocalControlPortsPayload: Codable, Equatable, Sendable {
    let liveListeners: [LocalControlLivePortItem]
    let configuredPorts: [LocalControlConfiguredPortItem]
    let occupiedPorts: [UInt16]
}

struct LocalControlPortConflict: Codable, Equatable, Sendable {
    let port: UInt16
    let sources: [String]
    let liveListeners: [LocalControlLivePortItem]
    let configuredPorts: [LocalControlConfiguredPortItem]
    let isOwnedByDevEnv: Bool
    let hasExternalProcess: Bool
}

struct LocalControlPortRecommendationPayload: Codable, Equatable, Sendable {
    let preferredPort: UInt16?
    let recommendedPort: UInt16
    let preferredPortAvailable: Bool
    let preferredPortConflict: LocalControlPortConflict?
    let occupiedPorts: [UInt16]
}

struct LocalControlResponsePayload: Codable, Equatable, Sendable {
    let ping: LocalControlPingPayload?
    let status: LocalControlStatusPayload?
    let workspaceMutation: LocalControlWorkspaceMutationPayload?
    let projectMutation: LocalControlProjectMutationPayload?
    let configurationMutation: LocalControlConfigurationMutationPayload?
    let runAction: LocalControlRunActionPayload?
    let batchRun: LocalControlBatchRunPayload?
    let logs: LocalControlLogsPayload?
    let ports: LocalControlPortsPayload?
    let portRecommendation: LocalControlPortRecommendationPayload?
    let accounts: LocalControlAccountsPayload?

    init(
        ping: LocalControlPingPayload? = nil,
        status: LocalControlStatusPayload? = nil,
        workspaceMutation: LocalControlWorkspaceMutationPayload? = nil,
        projectMutation: LocalControlProjectMutationPayload? = nil,
        configurationMutation: LocalControlConfigurationMutationPayload? = nil,
        runAction: LocalControlRunActionPayload? = nil,
        batchRun: LocalControlBatchRunPayload? = nil,
        logs: LocalControlLogsPayload? = nil,
        ports: LocalControlPortsPayload? = nil,
        portRecommendation: LocalControlPortRecommendationPayload? = nil,
        accounts: LocalControlAccountsPayload? = nil
    ) {
        self.ping = ping
        self.status = status
        self.workspaceMutation = workspaceMutation
        self.projectMutation = projectMutation
        self.configurationMutation = configurationMutation
        self.runAction = runAction
        self.batchRun = batchRun
        self.logs = logs
        self.ports = ports
        self.portRecommendation = portRecommendation
        self.accounts = accounts
    }
}

struct LocalControlResponse: Codable, Equatable, Sendable {
    let id: String
    let ok: Bool
    let error: LocalControlErrorPayload?
    let data: LocalControlResponsePayload?

    static func success(id: String, data: LocalControlResponsePayload) -> Self {
        Self(id: id, ok: true, error: nil, data: data)
    }

    static func failure(
        id: String,
        code: String,
        message: String,
        reason: String? = nil,
        hints: [String]? = nil,
        data: LocalControlResponsePayload? = nil
    ) -> Self {
        Self(
            id: id,
            ok: false,
            error: LocalControlErrorPayload(code: code, message: message, reason: reason, hints: hints),
            data: data
        )
    }
}

enum LocalControlTransportError: LocalizedError, Equatable, Sendable {
    case invalidSocketPath(String)
    case unsafeSocketPath(String)
    case socketUnavailable(String)
    case connectionFailed(Int32, String)
    case readFailed(String)
    case writeFailed(String)
    case responseTooLarge
    case invalidPayload(String)

    var errorDescription: String? {
        switch self {
        case let .invalidSocketPath(path): "控制 Socket 路径无效或过长：\(path)"
        case let .unsafeSocketPath(message): "控制 Socket 路径不安全：\(message)"
        case let .socketUnavailable(path): "无法连接到 DevEnv 本地控制服务（\(path)）"
        case let .connectionFailed(_, message): "连接 DevEnv 本地控制服务失败：\(message)"
        case let .readFailed(message): "读取 DevEnv 响应失败：\(message)"
        case let .writeFailed(message): "发送 DevEnv 请求失败：\(message)"
        case .responseTooLarge: "DevEnv 控制消息超出大小限制"
        case let .invalidPayload(message): "DevEnv 控制消息解析失败：\(message)"
        }
    }
}

enum LocalControlSocketIO {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func makePrettyEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func makeUnixAddress(path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else {
            throw LocalControlTransportError.invalidSocketPath(path)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
            for (index, byte) in bytes.enumerated() {
                rawBuffer[index] = byte
            }
            rawBuffer[bytes.count] = 0
        }
        return address
    }

    static func setCloseOnExec(fd: Int32) {
        let flags = fcntl(fd, F_GETFD)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC)
        }
    }

    static func clearNonBlocking(fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0, (flags & O_NONBLOCK) != 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
    }

    static func configureSocketTimeouts(
        fd: Int32,
        readTimeoutSeconds: Double,
        writeTimeoutSeconds: Double
    ) {
        setCloseOnExec(fd: fd)
        clearNonBlocking(fd: fd)
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let readWhole = Int(max(readTimeoutSeconds, 0.1))
        let readMicro = Int32((max(readTimeoutSeconds, 0.1) - Double(readWhole)) * 1_000_000)
        var readTV = timeval(tv_sec: readWhole, tv_usec: readMicro)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &readTV, socklen_t(MemoryLayout<timeval>.size))

        let writeWhole = Int(max(writeTimeoutSeconds, 0.1))
        let writeMicro = Int32((max(writeTimeoutSeconds, 0.1) - Double(writeWhole)) * 1_000_000)
        var writeTV = timeval(tv_sec: writeWhole, tv_usec: writeMicro)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &writeTV, socklen_t(MemoryLayout<timeval>.size))
    }

    static func configureSocketTimeouts(fd: Int32, timeoutSeconds: Double) {
        configureSocketTimeouts(fd: fd, readTimeoutSeconds: timeoutSeconds, writeTimeoutSeconds: timeoutSeconds)
    }

    static func writeLine(
        _ data: Data,
        to fd: Int32,
        timeoutSeconds: Double = LocalControlConfiguration.defaultClientTimeoutSeconds
    ) throws {
        var payload = data
        payload.append(0x0A)
        let timeoutNanos = UInt64(max(timeoutSeconds, 0.05) * 1_000_000_000)
        let deadlineNanos = DispatchTime.now().uptimeNanoseconds &+ timeoutNanos

        try payload.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < payload.count {
                let sent = Darwin.send(fd, base.advanced(by: totalSent), payload.count - totalSent, 0)
                if sent < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        let nowNanos = DispatchTime.now().uptimeNanoseconds
                        guard nowNanos < deadlineNanos else {
                            throw LocalControlTransportError.writeFailed("写入超时")
                        }
                        let remainingMs = Int32(min((deadlineNanos - nowNanos) / 1_000_000 + 1, UInt64(Int32.max)))
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let ready = Darwin.poll(&pfd, 1, remainingMs)
                        if ready < 0 {
                            if errno == EINTR { continue }
                            throw LocalControlTransportError.writeFailed(String(cString: strerror(errno)))
                        }
                        if ready == 0 {
                            throw LocalControlTransportError.writeFailed("写入超时")
                        }
                        continue
                    }
                    throw LocalControlTransportError.writeFailed(String(cString: strerror(err)))
                }
                if sent == 0 {
                    throw LocalControlTransportError.writeFailed("连接已提前关闭")
                }
                totalSent += sent
            }
        }
    }

    /// Reads one newline-delimited message enforcing both a hard byte cap and a monotonic total deadline.
    static func readLine(
        from fd: Int32,
        maxBytes: Int = LocalControlConfiguration.maxMessageBytes,
        timeoutSeconds: Double = LocalControlConfiguration.defaultClientTimeoutSeconds
    ) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let timeoutNanos = UInt64(max(timeoutSeconds, 0.05) * 1_000_000_000)
        let deadlineNanos = DispatchTime.now().uptimeNanoseconds &+ timeoutNanos

        while true {
            let nowNanos = DispatchTime.now().uptimeNanoseconds
            guard nowNanos < deadlineNanos else {
                throw LocalControlTransportError.readFailed("读取超时")
            }
            let remainingMs = Int32(min((deadlineNanos - nowNanos) / 1_000_000 + 1, UInt64(Int32.max)))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR { continue }
                throw LocalControlTransportError.readFailed(String(cString: strerror(errno)))
            }
            if ready == 0 {
                throw LocalControlTransportError.readFailed("读取超时")
            }

            let count = Darwin.recv(fd, &buffer, buffer.count, 0)
            if count < 0 {
                if errno == EINTR { continue }
                throw LocalControlTransportError.readFailed(String(cString: strerror(errno)))
            }
            if count == 0 {
                break
            }
            if let newlineIndex = buffer[..<count].firstIndex(of: 0x0A) {
                if result.count + newlineIndex > maxBytes {
                    throw LocalControlTransportError.responseTooLarge
                }
                result.append(contentsOf: buffer[..<newlineIndex])
                return result
            }
            if result.count + count > maxBytes {
                throw LocalControlTransportError.responseTooLarge
            }
            result.append(contentsOf: buffer[..<count])
        }
        return result
    }

    static func send(
        _ request: LocalControlRequest,
        to socketPath: String,
        timeoutSeconds: Double = LocalControlConfiguration.defaultClientTimeoutSeconds
    ) throws -> LocalControlResponse {
        var address = try makeUnixAddress(path: socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw LocalControlTransportError.connectionFailed(errno, String(cString: strerror(errno)))
        }
        defer { Darwin.close(fd) }
        configureSocketTimeouts(fd: fd, timeoutSeconds: timeoutSeconds)

        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connectResult != 0 {
            let err = errno
            if err == ENOENT || err == ECONNREFUSED {
                throw LocalControlTransportError.socketUnavailable(socketPath)
            }
            throw LocalControlTransportError.connectionFailed(err, String(cString: strerror(errno)))
        }

        let encoded = try makeEncoder().encode(request)
        try writeLine(encoded, to: fd, timeoutSeconds: timeoutSeconds)
        let responseData = try readLine(from: fd, timeoutSeconds: timeoutSeconds)
        guard !responseData.isEmpty else {
            throw LocalControlTransportError.invalidPayload("收到空响应")
        }
        do {
            return try makeDecoder().decode(LocalControlResponse.self, from: responseData)
        } catch {
            throw LocalControlTransportError.invalidPayload(error.localizedDescription)
        }
    }
}
