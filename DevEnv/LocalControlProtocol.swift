import Darwin
import Foundation

enum LocalControlConfiguration {
    static let enabledDefaultsKey = "DevEnv.localControlEnabled"
    static let defaultEnabled = true
    static let maxMessageBytes = 4 * 1024 * 1024
    static let defaultClientTimeoutSeconds: Double = 15.0
    static let defaultAutoLaunchTimeoutSeconds: Double = 10.0

    static func defaultSocketURL(
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["DEVENV_SOCKET"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DevEnv", isDirectory: true)
            .appendingPathComponent("control.sock")
        if isValidUnixSocketPath(appSupport.path) {
            return appSupport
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
    case projectAdd = "project.add"
    case projectSetEnvInjection = "project.setEnvInjection"
    case configCreate = "config.create"
    case configUpdate = "config.update"
    case runStart = "run.start"
    case runStop = "run.stop"
    case runRestart = "run.restart"
    case runLogs = "run.logs"
    case portsList = "ports.list"
    case portsRecommend = "ports.recommend"
}

struct LocalControlRequest: Codable, Sendable {
    let id: String
    let action: String
    let workspaceID: String?
    let workspaceName: String?
    let projectID: String?
    let projectPath: String?
    let configurationID: String?
    let name: String?
    let title: String?
    let command: String?
    let workingDirectory: String?
    let webURL: String?
    let autoOpenWeb: Bool?
    let environmentInjectionCommand: String?
    let clearEnvironmentInjection: Bool?
    let reuseExisting: Bool?
    let runningOnly: Bool?
    let waitSeconds: Double?
    let tailLines: Int?
    let preferredPort: Int?
    let rangeStart: Int?
    let rangeEnd: Int?
    let excludePorts: [Int]?

    init(
        id: String = UUID().uuidString,
        action: String,
        workspaceID: String? = nil,
        workspaceName: String? = nil,
        projectID: String? = nil,
        projectPath: String? = nil,
        configurationID: String? = nil,
        name: String? = nil,
        title: String? = nil,
        command: String? = nil,
        workingDirectory: String? = nil,
        webURL: String? = nil,
        autoOpenWeb: Bool? = nil,
        environmentInjectionCommand: String? = nil,
        clearEnvironmentInjection: Bool? = nil,
        reuseExisting: Bool? = nil,
        runningOnly: Bool? = nil,
        waitSeconds: Double? = nil,
        tailLines: Int? = nil,
        preferredPort: Int? = nil,
        rangeStart: Int? = nil,
        rangeEnd: Int? = nil,
        excludePorts: [Int]? = nil
    ) {
        self.id = id
        self.action = action
        self.workspaceID = workspaceID
        self.workspaceName = workspaceName
        self.projectID = projectID
        self.projectPath = projectPath
        self.configurationID = configurationID
        self.name = name
        self.title = title
        self.command = command
        self.workingDirectory = workingDirectory
        self.webURL = webURL
        self.autoOpenWeb = autoOpenWeb
        self.environmentInjectionCommand = environmentInjectionCommand
        self.clearEnvironmentInjection = clearEnvironmentInjection
        self.reuseExisting = reuseExisting
        self.runningOnly = runningOnly
        self.waitSeconds = waitSeconds
        self.tailLines = tailLines
        self.preferredPort = preferredPort
        self.rangeStart = rangeStart
        self.rangeEnd = rangeEnd
        self.excludePorts = excludePorts
    }
}

struct LocalControlErrorPayload: Codable, Equatable, Sendable {
    let code: String
    let message: String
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
}

struct LocalControlProjectItem: Codable, Equatable, Sendable {
    let id: String
    let workspaceID: String
    let title: String
    let path: String
    let availability: String
    let environmentInjectionCommand: String?
}

struct LocalControlListenerItem: Codable, Equatable, Sendable {
    let address: String
    let port: UInt16
    let family: String
    let isLoopback: Bool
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
    let isEnabled: Bool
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
}

struct LocalControlStatusPayload: Codable, Equatable, Sendable {
    let workspaces: [LocalControlWorkspaceItem]
    let projects: [LocalControlProjectItem]
    let configurations: [LocalControlConfigurationItem]
}

struct LocalControlWorkspaceMutationPayload: Codable, Equatable, Sendable {
    let workspace: LocalControlWorkspaceItem
    let created: Bool
}

struct LocalControlProjectMutationPayload: Codable, Equatable, Sendable {
    let project: LocalControlProjectItem
    let workspace: LocalControlWorkspaceItem
    let created: Bool
}

struct LocalControlConfigurationMutationPayload: Codable, Equatable, Sendable {
    let configuration: LocalControlConfigurationItem
    let created: Bool
}

struct LocalControlRunActionPayload: Codable, Equatable, Sendable {
    let action: String
    let configuration: LocalControlConfigurationItem
    let recentOutput: String?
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
    let logs: LocalControlLogsPayload?
    let ports: LocalControlPortsPayload?
    let portRecommendation: LocalControlPortRecommendationPayload?

    init(
        ping: LocalControlPingPayload? = nil,
        status: LocalControlStatusPayload? = nil,
        workspaceMutation: LocalControlWorkspaceMutationPayload? = nil,
        projectMutation: LocalControlProjectMutationPayload? = nil,
        configurationMutation: LocalControlConfigurationMutationPayload? = nil,
        runAction: LocalControlRunActionPayload? = nil,
        logs: LocalControlLogsPayload? = nil,
        ports: LocalControlPortsPayload? = nil,
        portRecommendation: LocalControlPortRecommendationPayload? = nil
    ) {
        self.ping = ping
        self.status = status
        self.workspaceMutation = workspaceMutation
        self.projectMutation = projectMutation
        self.configurationMutation = configurationMutation
        self.runAction = runAction
        self.logs = logs
        self.ports = ports
        self.portRecommendation = portRecommendation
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

    static func failure(id: String, code: String, message: String) -> Self {
        Self(id: id, ok: false, error: LocalControlErrorPayload(code: code, message: message), data: nil)
    }
}

enum LocalControlTransportError: LocalizedError, Equatable, Sendable {
    case invalidSocketPath(String)
    case socketUnavailable(String)
    case connectionFailed(Int32, String)
    case readFailed(String)
    case writeFailed(String)
    case responseTooLarge
    case invalidPayload(String)

    var errorDescription: String? {
        switch self {
        case let .invalidSocketPath(path): "控制 Socket 路径无效或过长：\(path)"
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

    static func configureSocketTimeouts(fd: Int32, timeoutSeconds: Double) {
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let wholeSeconds = Int(timeoutSeconds)
        let microseconds = Int32((timeoutSeconds - Double(wholeSeconds)) * 1_000_000)
        var tv = timeval(tv_sec: wholeSeconds, tv_usec: microseconds)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeLine(_ data: Data, to fd: Int32) throws {
        var payload = data
        payload.append(0x0A)
        try payload.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < payload.count {
                let sent = Darwin.send(fd, base.advanced(by: totalSent), payload.count - totalSent, 0)
                if sent < 0 {
                    if errno == EINTR { continue }
                    throw LocalControlTransportError.writeFailed(String(cString: strerror(errno)))
                }
                if sent == 0 {
                    throw LocalControlTransportError.writeFailed("连接已提前关闭")
                }
                totalSent += sent
            }
        }
    }

    static func readLine(from fd: Int32, maxBytes: Int = LocalControlConfiguration.maxMessageBytes) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.recv(fd, &buffer, buffer.count, 0)
            if count < 0 {
                if errno == EINTR { continue }
                throw LocalControlTransportError.readFailed(String(cString: strerror(errno)))
            }
            if count == 0 {
                break
            }
            if let newlineIndex = buffer[..<count].firstIndex(of: 0x0A) {
                result.append(contentsOf: buffer[..<newlineIndex])
                if result.count > maxBytes {
                    throw LocalControlTransportError.responseTooLarge
                }
                return result
            }
            result.append(contentsOf: buffer[..<count])
            if result.count > maxBytes {
                throw LocalControlTransportError.responseTooLarge
            }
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
            throw LocalControlTransportError.connectionFailed(err, String(cString: strerror(err)))
        }

        let encoded = try makeEncoder().encode(request)
        try writeLine(encoded, to: fd)
        let responseData = try readLine(from: fd)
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
