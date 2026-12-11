import Darwin
import Foundation

enum ListenerAddressFamily: String, Codable, Sendable {
    case ipv4 = "IPv4"
    case ipv6 = "IPv6"
}

struct ListenerBinding: Codable, Hashable, Sendable {
    let address: String
    let port: UInt16
    let family: ListenerAddressFamily

    var isLoopback: Bool {
        family == .ipv4 ? address.split(separator: ".").first == "127" : address == "::1"
    }
}

struct PortListenerProcess: Codable, Equatable, Identifiable, Sendable {
    var id: Int32 { pid }

    let processName: String
    let pid: Int32
    let bindings: [ListenerBinding]
}

enum PortScanError: LocalizedError, Equatable, Sendable {
    case timedOut
    case failed(status: Int32)

    var errorDescription: String? {
        switch self {
        case .timedOut: "端口监听读取超时"
        case .failed: "端口监听读取失败"
        }
    }
}

struct PortCommandResult: Equatable, Sendable {
    let output: String
    let status: Int32
    let timedOut: Bool
}

protocol PortCommandRunning: Sendable {
    func run(executable: String, arguments: [String], timeout: TimeInterval) -> PortCommandResult
}

struct LivePortCommandRunner: PortCommandRunning {
    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func store(_ value: Data) {
            lock.lock()
            data = value
            lock.unlock()
        }

        func load() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    func run(executable: String, arguments: [String], timeout: TimeInterval) -> PortCommandResult {
        let process = Process()
        let stdoutPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        do {
            try process.run()
        } catch {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            return PortCommandResult(output: "", status: -1, timedOut: false)
        }

        // Close parent's write end immediately so EOF arrives as soon as the child exits.
        try? stdoutPipe.fileHandleForWriting.close()

        // Drain stdout asynchronously while waiting so outputs >64KB never deadlock the pipe buffer.
        let outputBox = OutputBox()
        let readGroup = DispatchGroup()
        let readHandle = stdoutPipe.fileHandleForReading
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let collected = (try? readHandle.readToEnd()) ?? Data()
            outputBox.store(collected)
            try? readHandle.close()
            readGroup.leave()
        }

        let effectiveTimeout = max(timeout, 0.05)
        let timedOut = finished.wait(timeout: .now() + effectiveTimeout) == .timedOut
        if timedOut {
            if process.isRunning { process.terminate() }
            if finished.wait(timeout: .now() + 1) == .timedOut {
                if process.isRunning, process.processIdentifier > 0 {
                    kill(process.processIdentifier, SIGKILL)
                }
                process.waitUntilExit()
            }
        }

        _ = readGroup.wait(timeout: .now() + 1)
        let output = String(decoding: outputBox.load(), as: UTF8.self)
        return PortCommandResult(output: output, status: process.terminationStatus, timedOut: timedOut)
    }
}

struct PortScanner: Sendable {
    static let lsofExecutablePath = "/usr/sbin/lsof"
    static let lsofArguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcftn"]
    static let defaultTimeout: TimeInterval = 2

    private struct Accumulator {
        var processName = ""
        var bindings: Set<ListenerBinding> = []
    }

    private let runner: any PortCommandRunning
    private let timeout: TimeInterval

    init(
        runner: any PortCommandRunning = LivePortCommandRunner(),
        timeout: TimeInterval = PortScanner.defaultTimeout
    ) {
        self.runner = runner
        self.timeout = timeout
    }

    func scan() -> Result<[PortListenerProcess], PortScanError> {
        let result = runner.run(
            executable: Self.lsofExecutablePath,
            arguments: Self.lsofArguments,
            timeout: timeout
        )
        return Self.interpret(result)
    }

    func scanProcesses() -> [PortListenerProcess] {
        switch scan() {
        case let .success(processes): processes
        case .failure: []
        }
    }

    static func interpret(_ result: PortCommandResult) -> Result<[PortListenerProcess], PortScanError> {
        if result.timedOut {
            return .failure(.timedOut)
        }
        let hasNoMatches = result.status == 1
            && result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard result.status == 0 || hasNoMatches else {
            return .failure(.failed(status: result.status))
        }
        return .success(parseLsofOutput(result.output))
    }

    static func parseLsofOutput(_ output: String) -> [PortListenerProcess] {
        var processes: [Int32: Accumulator] = [:]
        var currentPID: Int32?
        var currentFamily: ListenerAddressFamily?

        for line in output.split(whereSeparator: \.isNewline) {
            guard let field = line.first else { continue }
            let value = String(line.dropFirst())
            switch field {
            case "p":
                currentPID = Int32(value)
                currentFamily = nil
            case "c":
                if let currentPID {
                    processes[currentPID, default: Accumulator()].processName = value
                }
            case "f":
                currentFamily = nil
            case "t":
                currentFamily = ListenerAddressFamily(rawValue: value)
            case "n":
                guard let currentPID, let currentFamily,
                      let binding = listenerBinding(from: value, family: currentFamily) else { continue }
                processes[currentPID, default: Accumulator()].bindings.insert(binding)
            default:
                continue
            }
        }

        return processes.compactMap { pid, accumulator -> PortListenerProcess? in
            guard !accumulator.processName.isEmpty, !accumulator.bindings.isEmpty else { return nil }
            let bindings = accumulator.bindings.sorted {
                if $0.port != $1.port { return $0.port < $1.port }
                if $0.family != $1.family { return $0.family.rawValue < $1.family.rawValue }
                return $0.address < $1.address
            }
            return PortListenerProcess(processName: accumulator.processName, pid: pid, bindings: bindings)
        }.sorted {
            if $0.bindings[0].port != $1.bindings[0].port { return $0.bindings[0].port < $1.bindings[0].port }
            if $0.processName != $1.processName { return $0.processName < $1.processName }
            return $0.pid < $1.pid
        }
    }

    static func listenerBinding(from name: String, family: ListenerAddressFamily) -> ListenerBinding? {
        let value = name.hasSuffix(" (LISTEN)") ? String(name.dropLast(9)) : name
        guard let separator = value.lastIndex(of: ":"),
              let port = UInt16(value[value.index(after: separator)...]),
              port > 0 else { return nil }
        var address = String(value[..<separator])
        if address.first == "[", address.last == "]" {
            address = String(address.dropFirst().dropLast())
        }
        guard !address.isEmpty else { return nil }
        return ListenerBinding(address: address, port: port, family: family)
    }
}
