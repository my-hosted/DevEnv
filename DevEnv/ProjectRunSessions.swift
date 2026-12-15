import AppKit
import Combine
import Darwin
import Foundation
import SwiftTerm

enum ProjectRunSessionState: Equatable, Sendable {
    case inactive
    case starting
    case running
    case ready
    case stopping
    case stopFailed(String)
    case restarting
    case restartFailed(String)
    case stopped(Int32)
    case exited(Int32)
    case launchFailed(String)

    var isLive: Bool {
        switch self {
        case .starting, .running, .ready, .stopping, .stopFailed, .restarting, .restartFailed: true
        case .inactive, .stopped, .exited, .launchFailed: false
        }
    }

    var isStopping: Bool {
        switch self {
        case .stopping, .stopFailed, .restarting: true
        default: false
        }
    }

    var canRestart: Bool {
        switch self {
        case .running, .ready, .stopFailed, .restartFailed: true
        default: false
        }
    }

    var canStart: Bool { self == .ready || !isLive }

    var stopActionTitle: String { self == .ready ? "关闭" : "停止" }
    var stopActionSymbol: String { self == .ready ? "xmark" : "stop.fill" }

    var statusTitle: String {
        switch self {
        case .inactive: "未启动"
        case .starting: "正在启动"
        case .running: "运行中"
        case .ready: "终端就绪"
        case .stopping: "正在停止"
        case .stopFailed: "停止失败"
        case .restarting: "正在重启"
        case .restartFailed: "重启失败"
        case .stopped: "已停止"
        case let .exited(code): code == 0 ? "已停止" : "异常退出"
        case .launchFailed: "启动失败"
        }
    }

    var summaryCategory: ProjectRunSessionSummaryCategory {
        switch self {
        case .starting, .running, .stopping, .restarting: .running
        case .ready: .ready
        case .stopped, .exited(0): .stopped
        case .inactive: .ignored
        case .stopFailed, .restartFailed, .launchFailed, .exited: .exceptional
        }
    }
}

struct ProjectRunSessionSummary: Equatable, Sendable {
    var running: Int
    var stopped: Int
    var exceptional: Int
    var ready: Int = 0
}

struct ProjectRunExecution: Identifiable, Equatable, Sendable {
    let id: UUID
    let configurationID: String
    let command: String
    let projectRoot: String?
    let workingDirectory: String?

    init(
        id: UUID = UUID(),
        configurationID: String,
        command: String,
        projectRoot: String?,
        workingDirectory: String?
    ) {
        self.id = id
        self.configurationID = configurationID
        self.command = command
        self.projectRoot = projectRoot
        self.workingDirectory = workingDirectory
    }
}

enum ProjectRunSessionSummaryCategory: Equatable, Sendable {
    case running
    case ready
    case stopped
    case exceptional
    case ignored
}

struct ProjectRunFrozenStartRequest: Equatable, Sendable {
    var configuration: ProjectRunConfiguration
    var preservesProjectContextAfterMove = false
    let projectRoot: String?
    let command: String
    let workingDirectory: String
    let commandWasDraft: Bool
    let environmentInjection: String?

    init(
        configuration: ProjectRunConfiguration,
        projectRoot: String?,
        command: String,
        workingDirectory: String,
        commandWasDraft: Bool = false,
        environmentInjection: String? = nil
    ) {
        self.configuration = configuration
        self.projectRoot = projectRoot
        self.command = command
        self.workingDirectory = workingDirectory
        self.commandWasDraft = commandWasDraft
        self.environmentInjection = environmentInjection
    }
}

/// Compose the shell snippet that DevEnv hands to the interactive shell for a
/// Run Execution: the project's environment injection command comes first, then
/// the configuration command. The injection runs after the shell has changed
/// into the execution working directory, so relative paths like `source .env`
/// resolve from there.
enum ProjectRunCommandScript {
    static func compose(command: String, environmentInjection: String?) -> String {
        guard let injection = environmentInjection?.trimmingCharacters(in: .whitespacesAndNewlines),
              !injection.isEmpty else { return command }
        return "\(injection)\n\(command)"
    }
}

struct ProjectRunBatchIntent: Equatable, Sendable {
    let startRequests: [ProjectRunFrozenStartRequest]
}

struct ProjectRunBatchStopIntent: Equatable, Sendable {
    let executionIDs: [ProjectRunExecution.ID]
    let closesTerminals: Bool
}

enum ProjectRunActionResult: Equatable, Sendable {
    case started
    case rejected(String)
}

enum ProjectRunSignalTargets {
    static func signal(
        _ signal: Int32,
        requestedGroups: Set<pid_t>,
        ownedGroups: Set<pid_t>,
        currentProcessGroup: () -> pid_t = getpgrp,
        send: (pid_t, Int32) -> Bool = { group, signal in
            Darwin.kill(-group, signal) == 0 || errno == ESRCH
        }
    ) -> Bool {
        let currentProcessGroup = currentProcessGroup()
        let targets = requestedGroups.intersection(ownedGroups)
            .filter { $0 > 1 && $0 != currentProcessGroup }
            .sorted()
        var succeeded = true
        for group in targets {
            if !send(group, signal) {
                succeeded = false
            }
        }
        return succeeded
    }
}

struct ProjectRunOwnedProcess {
    let userID: uid_t
    let terminalDevice: UInt32
    let processGroup: pid_t
}

struct ProjectRunProcessSnapshot: Sendable {
    let processID: pid_t
    let userID: uid_t
    let terminalDevice: UInt32
    let processGroup: pid_t
    let startSeconds: UInt64
    let startMicroseconds: UInt64
}

enum ProjectRunProcessSnapshotReader {
    static func read(userID: uid_t) -> [ProjectRunProcessSnapshot]? {
        guard let processes = allProcessIDs(userID: userID) else { return nil }
        var snapshots: [ProjectRunProcessSnapshot] = []
        for process in processes where process > 1 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(process, PROC_PIDTBSDINFO, 0, &info, size) == size else {
                continue
            }
            guard info.pbi_status != UInt32(SZOMB) else { continue }
            snapshots.append(ProjectRunProcessSnapshot(
                processID: process,
                userID: info.pbi_uid,
                terminalDevice: info.e_tdev,
                processGroup: pid_t(info.pbi_pgid),
                startSeconds: info.pbi_start_tvsec,
                startMicroseconds: info.pbi_start_tvusec
            ))
        }
        return snapshots
    }

    private static func allProcessIDs(userID: uid_t) -> [pid_t]? {
        let type = UInt32(PROC_UID_ONLY)
        let typeInfo = UInt32(userID)
        var byteCapacity = Int(proc_listpids(type, typeInfo, nil, 0)) + 32 * MemoryLayout<pid_t>.size
        guard byteCapacity > 32 * MemoryLayout<pid_t>.size else { return nil }
        for _ in 0..<3 {
            var processes = [pid_t](
                repeating: 0,
                count: byteCapacity / MemoryLayout<pid_t>.size
            )
            let byteCount = processes.withUnsafeMutableBytes {
                proc_listpids(
                    type,
                    typeInfo,
                    $0.baseAddress,
                    Int32($0.count * MemoryLayout<pid_t>.size)
                )
            }
            guard byteCount > 0 else { return nil }
            if byteCount < byteCapacity {
                return Array(processes.prefix(Int(byteCount) / MemoryLayout<pid_t>.size))
            }
            byteCapacity *= 2
        }
        return nil
    }
}

enum ProjectRunPhysicalMemory {
    static func total(processIDs: Set<pid_t>) -> UInt64? {
        total(processIDs: processIDs, read: physicalFootprint)
    }

    static func total(
        processIDs: Set<pid_t>,
        read: (pid_t) -> UInt64?
    ) -> UInt64? {
        var total: UInt64 = 0
        for processID in processIDs {
            guard let bytes = read(processID) else { return nil }
            let addition = total.addingReportingOverflow(bytes)
            guard !addition.overflow else { return nil }
            total = addition.partialValue
        }
        return total
    }

    private static func physicalFootprint(processID: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(processID, RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? info.ri_phys_footprint : nil
    }
}

enum ProjectRunProcessOwnership {
    static func processGroups(
        in processes: [ProjectRunOwnedProcess],
        userID: uid_t,
        terminalDevice: UInt32
    ) -> Set<pid_t> {
        Set(processes.compactMap { process in
            guard process.userID == userID,
                  process.terminalDevice == terminalDevice,
                  process.processGroup > 1 else { return nil }
            return process.processGroup
        })
    }

    static func revalidatedGroup(witnessedGroup: pid_t, currentGroup: pid_t) -> pid_t? {
        witnessedGroup > 1 && currentGroup == witnessedGroup ? witnessedGroup : nil
    }
}

final class ProjectRunPTYOwnershipToken {
    let terminalDevice: UInt32
    private let masterDescriptor: Int32

    init?(masterDescriptor: Int32) {
        guard masterDescriptor >= 0 else { return nil }
        let descriptorFlags = fcntl(masterDescriptor, F_GETFD)
        guard descriptorFlags >= 0,
              fcntl(masterDescriptor, F_SETFD, descriptorFlags | FD_CLOEXEC) == 0 else { return nil }
        let heldDescriptor = dup(masterDescriptor)
        guard heldDescriptor >= 0 else { return nil }
        guard fcntl(heldDescriptor, F_SETFD, FD_CLOEXEC) == 0 else {
            close(heldDescriptor)
            return nil
        }
        guard let slaveName = ptsname(heldDescriptor) else {
            close(heldDescriptor)
            return nil
        }
        var metadata = stat()
        guard lstat(slaveName, &metadata) == 0 else {
            close(heldDescriptor)
            return nil
        }
        let terminalDevice = UInt32(metadata.st_rdev)
        guard terminalDevice > 0, terminalDevice != UInt32.max else {
            close(heldDescriptor)
            return nil
        }
        self.masterDescriptor = heldDescriptor
        self.terminalDevice = terminalDevice
    }

    deinit {
        close(masterDescriptor)
    }
}

enum ProjectRunProcessIdentityState {
    case current(processGroup: pid_t)
    case gone
    case uncertain
}

struct ProjectRunProcessIdentityToken {
    let processID: pid_t
    private let startSeconds: UInt64
    private let startMicroseconds: UInt64

    init?(processID: pid_t) {
        guard let info = Self.info(for: processID) else { return nil }
        self.init(processID: processID, info: info)
    }

    init(processID: pid_t, info: proc_bsdinfo) {
        self.processID = processID
        startSeconds = info.pbi_start_tvsec
        startMicroseconds = info.pbi_start_tvusec
    }

    init(snapshot: ProjectRunProcessSnapshot) {
        processID = snapshot.processID
        startSeconds = snapshot.startSeconds
        startMicroseconds = snapshot.startMicroseconds
    }

    var state: ProjectRunProcessIdentityState {
        guard let info = Self.info(for: processID) else {
            return Darwin.kill(processID, 0) != 0 && errno == ESRCH ? .gone : .uncertain
        }
        return Self.state(
            fromBSDStatus: info.pbi_status,
            startSeconds: info.pbi_start_tvsec,
            startMicroseconds: info.pbi_start_tvusec,
            expectedStartSeconds: startSeconds,
            expectedStartMicroseconds: startMicroseconds,
            processGroup: pid_t(info.pbi_pgid)
        )
    }

    static func state(
        fromBSDStatus status: UInt32,
        startSeconds: UInt64,
        startMicroseconds: UInt64,
        expectedStartSeconds: UInt64,
        expectedStartMicroseconds: UInt64,
        processGroup: pid_t
    ) -> ProjectRunProcessIdentityState {
        guard status != UInt32(SZOMB) else { return .gone }
        guard startSeconds == expectedStartSeconds,
              startMicroseconds == expectedStartMicroseconds else { return .gone }
        return .current(processGroup: processGroup)
    }

    func terminate() -> Bool {
        switch state {
        case .current: break
        case .gone: return true
        case .uncertain: return false
        }
        return Darwin.kill(processID, SIGKILL) == 0 || errno == ESRCH
    }

    private static func info(for processID: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard processID > 1,
              proc_pidinfo(processID, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }
}

@MainActor
protocol ProjectRunProcessEngine: AnyObject {
    var terminalView: NSView { get }
    var onExit: ((Int32?) -> Void)? { get set }
    var ownedProcessIDs: Set<pid_t>? { get }
    var physicalMemoryBytes: UInt64? { get }
    var onShellState: ((Bool, Int32?) -> Void)? { get set }
    var onUserInterrupt: (() -> Void)? { get set }
    var isShellReady: Bool { get }

    func startShell(executable: String, workingDirectory: String) throws
    func execute(command: String, workingDirectory: String) throws
    func interrupt() -> Bool

    func start(
        executable: String,
        arguments: [String],
        loginName: String,
        workingDirectory: String
    ) throws
    func clearTerminal()
    func signalProcessGroups(_ signal: Int32) -> Bool
    func signalProcessGroups(_ signal: Int32, preloadedSnapshot: [ProjectRunProcessSnapshot]?) -> Bool
    func tearDownForForcedRemoval()
    func recentOutputText() -> String
}

extension ProjectRunProcessEngine {
    func signalProcessGroups(_ signal: Int32, preloadedSnapshot _: [ProjectRunProcessSnapshot]?) -> Bool {
        signalProcessGroups(signal)
    }

    func tearDownForForcedRemoval() {}

    func recentOutputText() -> String { "" }
}

protocol ProjectRunShellProviding {
    func defaultLoginShell() throws -> String
}

@MainActor
protocol ProjectRunScheduling {
    func schedule(after delay: Duration, _ action: @escaping () -> Void)
}

enum ProjectRunLaunchError: LocalizedError, Equatable {
    case defaultLoginShellUnavailable
    case processDidNotStart
    case processCouldNotBeContained
    case previousProcessesStillRunning
    case reviewedWorkingDirectoryChanged
    case unsupportedInteractiveShell(String)
    case shellNotReady
    case configurationDisabled

    var errorDescription: String? {
        switch self {
        case .defaultLoginShellUnavailable: "Default Login Shell 不可用或不可执行"
        case .processDidNotStart: "PTY 进程启动失败"
        case .processCouldNotBeContained: "PTY 所有权建立失败，启动进程未能安全终止"
        case .previousProcessesStillRunning: "上一次运行仍有进程未退出"
        case .reviewedWorkingDirectoryChanged: "工作目录已变化，需要重新确认"
        case let .unsupportedInteractiveShell(shell): "暂不支持 \(shell) 的交互状态检测，请使用 zsh、bash、fish 或 sh"
        case .shellNotReady: "终端尚未就绪，未发送配置命令"
        case .configurationDisabled: "运行配置已禁用"
        }
    }
}

struct LiveProjectRunShellProvider: ProjectRunShellProviding {
    func defaultLoginShell() throws -> String {
        guard let shellPointer = getpwuid(getuid())?.pointee.pw_shell else {
            throw ProjectRunLaunchError.defaultLoginShellUnavailable
        }
        let shell = URL(fileURLWithPath: String(cString: shellPointer)).standardizedFileURL.path
        guard NSString(string: shell).isAbsolutePath,
              FileManager.default.isExecutableFile(atPath: shell) else {
            throw ProjectRunLaunchError.defaultLoginShellUnavailable
        }
        return shell
    }
}

@MainActor
struct MainProjectRunScheduler: ProjectRunScheduling {
    func schedule(after delay: Duration, _ action: @escaping () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            action()
        }
    }
}

func projectRunBrowserURL(_ address: String) -> URL? {
    let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let hasScheme = trimmed.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
    let candidate = hasScheme ? trimmed : "https://\(trimmed)"
    return URL(string: candidate) ?? URL(string: candidate.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? candidate)
}

private final class ProjectRunDispatchSourceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var source: (any DispatchSourceProtocol)?

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return source != nil
    }

    func replace(with newSource: any DispatchSourceProtocol) {
        lock.lock()
        let previous = source
        source = newSource
        lock.unlock()
        previous?.cancel()
    }

    func cancel() {
        lock.lock()
        let current = source
        source = nil
        lock.unlock()
        current?.cancel()
    }
}

/// 共享单定时器进程快照调度中心：多会话共用同一后台轮询，避免 N 个会话并发枚举全系统进程压垮主线程。
@MainActor
final class ProjectRunProcessSnapshotMonitor {
    static let shared = ProjectRunProcessSnapshotMonitor()

    private let interval: DispatchTimeInterval
    private let leeway: DispatchTimeInterval
    private let reader: @Sendable () -> [ProjectRunProcessSnapshot]?
    private let pollQueue = DispatchQueue(
        label: "io.github.zh826256645.DevEnv.processSnapshotMonitor",
        qos: .utility
    )
    private var subscribers: [UUID: ([ProjectRunProcessSnapshot]) -> Void] = [:]
    private let timerBox = ProjectRunDispatchSourceBox()
    private var isPolling = false
    private var pollGeneration: UInt64 = 0

    init(
        interval: DispatchTimeInterval = .milliseconds(500),
        leeway: DispatchTimeInterval = .milliseconds(100),
        reader: @escaping @Sendable () -> [ProjectRunProcessSnapshot]? = {
            ProjectRunProcessSnapshotReader.read(userID: getuid())
        }
    ) {
        self.interval = interval
        self.leeway = leeway
        self.reader = reader
    }

    deinit {
        timerBox.cancel()
    }

    var subscriberCount: Int { subscribers.count }
    var isTimerActive: Bool { timerBox.isActive }

    func subscribe(_ handler: @escaping ([ProjectRunProcessSnapshot]) -> Void) -> UUID {
        let id = UUID()
        subscribers[id] = handler
        startTimerIfNeeded()
        return id
    }

    func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        if subscribers.isEmpty {
            pollGeneration &+= 1
            timerBox.cancel()
        }
    }

    private func startTimerIfNeeded() {
        guard !timerBox.isActive else { return }
        let source = DispatchSource.makeTimerSource(queue: pollQueue)
        source.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        let reader = self.reader
        source.setEventHandler(handler: Self.makeTimerEventHandler(monitor: self, reader: reader))
        timerBox.replace(with: source)
        source.activate()
    }

    private nonisolated static func makeTimerEventHandler(
        monitor: ProjectRunProcessSnapshotMonitor,
        reader: @escaping @Sendable () -> [ProjectRunProcessSnapshot]?
    ) -> @Sendable () -> Void {
        { [weak monitor] in
            Task { @MainActor [weak monitor] in
                monitor?.triggerPollIfIdle(using: reader)
            }
        }
    }

    private nonisolated static func makePollWorkItem(
        monitor: ProjectRunProcessSnapshotMonitor,
        generation: UInt64,
        reader: @escaping @Sendable () -> [ProjectRunProcessSnapshot]?
    ) -> @Sendable () -> Void {
        { [weak monitor] in
            let snapshot = reader()
            Task { @MainActor [weak monitor] in
                monitor?.completePoll(generation: generation, with: snapshot)
            }
        }
    }

    private func triggerPollIfIdle(using reader: @escaping @Sendable () -> [ProjectRunProcessSnapshot]?) {
        guard !subscribers.isEmpty, !isPolling else { return }
        isPolling = true
        let generation = pollGeneration
        pollQueue.async(execute: Self.makePollWorkItem(monitor: self, generation: generation, reader: reader))
    }

    private func completePoll(generation: UInt64, with snapshot: [ProjectRunProcessSnapshot]?) {
        isPolling = false
        guard generation == pollGeneration, let snapshot, !subscribers.isEmpty else { return }
        let handlers = Array(subscribers.values)
        for handler in handlers {
            handler(snapshot)
        }
    }
}

@MainActor
final class AdaptiveProjectRunTerminalView: LocalProcessTerminalView {
    var onInput: ((ArraySlice<UInt8>) -> Void)?
    var onAutoScrollLockChange: ((Bool) -> Void)?
    private(set) var isAutoScrollLocked = false
    private(set) var terminalColorSchemePreference = TerminalColorSchemePreference.load()
    private(set) var appliedTerminalPalette: TerminalPalette?
    private(set) var appliedFontSize: Double = TerminalFontSettings.defaultSize
    private var isApplyingTerminalTheme = false
    private var historyGrowthLines = TerminalOptions.default.scrollback
    private var maximumHistoryLines = 10_000
    private var historyLines = TerminalOptions.default.scrollback
    private var estimatedOutputRows = 0
    private var currentOutputColumn = 0
    private var isIgnoringScrollCallbacks = false
    private var isReceivingLockedData = false
    private var batchScrollCount = 0
    private var totalScrollEvents = 0
    private var trackedLinesTop = 0

    func configureHistoryCapacity(initialLines: Int, maximumLines: Int) {
        let clampedInitial = max(1, initialLines)
        let clampedMax = max(clampedInitial, maximumLines)
        historyGrowthLines = clampedInitial
        maximumHistoryLines = clampedMax
        historyLines = clampedInitial
        terminal.changeHistorySize(clampedInitial)
    }

    func applyTerminalTheme(
        preference: TerminalColorSchemePreference? = nil,
        themePreset: AppThemePreset? = nil,
        appearanceOverride: NSAppearance? = nil,
        force: Bool = false
    ) {
        if let preference {
            terminalColorSchemePreference = preference
        }
        guard !isApplyingTerminalTheme else { return }
        isApplyingTerminalTheme = true
        defer { isApplyingTerminalTheme = false }

        let targetViewAppearance: NSAppearance? = terminalColorSchemePreference == .alwaysDark
            ? NSAppearance(named: .darkAqua)
            : nil
        if appearance?.name != targetViewAppearance?.name {
            appearance = targetViewAppearance
        }

        let resolvedAppearance = appearanceOverride
            ?? (window != nil ? effectiveAppearance : NSApplication.shared.effectiveAppearance)
        let isDark = terminalColorSchemePreference.resolvesToDark(appearance: resolvedAppearance)
        let resolvedPreset = themePreset ?? AppThemePreset.current
        let palette = TerminalPalette.palette(preset: resolvedPreset, style: isDark ? .dark : .light)

        guard force || appliedTerminalPalette != palette else { return }
        appliedTerminalPalette = palette
        nativeBackgroundColor = palette.background
        nativeForegroundColor = palette.foreground
        caretColor = palette.caret
        caretTextColor = palette.caretText
        selectedTextBackgroundColor = palette.selectionBackground
        installColors(palette.ansiRGB.map { rgb in
            SwiftTerm.Color(
                red: UInt16(rgb.red) * 257,
                green: UInt16(rgb.green) * 257,
                blue: UInt16(rgb.blue) * 257
            )
        })
        layer?.backgroundColor = palette.background.cgColor
        needsDisplay = true
    }

    func applyTerminalFontSize(_ size: Double, force: Bool = false) {
        let clamped = TerminalFontSettings.clamped(size)
        guard force || abs(appliedFontSize - clamped) > 0.01 || abs(Double(font.pointSize) - clamped) > 0.01 else {
            return
        }
        let previousIgnore = isIgnoringScrollCallbacks
        isIgnoringScrollCallbacks = true
        defer { isIgnoringScrollCallbacks = previousIgnore }
        appliedFontSize = clamped
        font = TerminalFontSettings.resolvedFont(size: clamped)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTerminalTheme()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyTerminalTheme()
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        onInput?(data)
        super.send(source: source, data: data)
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        growHistory(for: slice)
        let shouldPinViewport = isAutoScrollLocked
        let oldTopRow = shouldPinViewport ? terminal.getTopVisibleRow() : 0
        let oldLinesTop = shouldPinViewport ? resolveCurrentLinesTop() : 0

        let previousIgnore = isIgnoringScrollCallbacks
        let previousLockedReceive = isReceivingLockedData
        let previousBatchScrollCount = batchScrollCount
        isIgnoringScrollCallbacks = true
        isReceivingLockedData = shouldPinViewport
        batchScrollCount = 0

        defer {
            isIgnoringScrollCallbacks = previousIgnore
            isReceivingLockedData = previousLockedReceive
            batchScrollCount = previousBatchScrollCount
        }

        super.dataReceived(slice: slice)

        guard shouldPinViewport, batchScrollCount > 0 else { return }
        guard canScroll else {
            super.scrolled(source: terminal, yDisp: terminal.getTopVisibleRow())
            return
        }
        let newLinesTop = resolveCurrentLinesTop()
        let trimmedLines = max(0, newLinesTop - oldLinesTop)
        let targetTopRow = max(0, oldTopRow - trimmedLines)
        let currentTopRow = terminal.getTopVisibleRow()
        if currentTopRow > targetTopRow {
            scrollUp(lines: currentTopRow - targetTopRow)
        } else {
            super.scrolled(source: terminal, yDisp: currentTopRow)
        }
    }

    override func scrolled(source terminal: Terminal, yDisp: Int) {
        totalScrollEvents += 1
        if isReceivingLockedData {
            batchScrollCount += 1
            return
        }
        super.scrolled(source: terminal, yDisp: yDisp)
    }

    override func scrolled(source: TerminalView, position: Double) {
        super.scrolled(source: source, position: position)
        guard !isIgnoringScrollCallbacks else { return }
        guard canScroll else {
            if isAutoScrollLocked {
                updateAutoScrollLock(false)
            }
            return
        }
        let isAtBottom = position >= 1.0 - 1e-9
        updateAutoScrollLock(!isAtBottom)
    }

    func setAutoScrollLocked(_ locked: Bool, scrollToBottomIfUnlocked: Bool = true) {
        updateAutoScrollLock(locked)
        if !locked, scrollToBottomIfUnlocked {
            scrollToBottom()
        }
    }

    func scrollToBottom() {
        guard canScroll else { return }
        let previousIgnore = isIgnoringScrollCallbacks
        isIgnoringScrollCallbacks = true
        defer { isIgnoringScrollCallbacks = previousIgnore }
        scroll(toPosition: 1.0)
    }

    /// 仅基于 SwiftTerm 公开 API `getScrollInvariantLine(row:)` 精确求取当前 `linesTop`（已裁剪的顶部历史行数）。
    private func resolveCurrentLinesTop() -> Int {
        if terminal.getScrollInvariantLine(row: 0) != nil {
            trackedLinesTop = 0
            return 0
        }

        let upperBound = max(totalScrollEvents, trackedLinesTop)
        let stride = max(terminal.rows - 1, 1)

        if terminal.getScrollInvariantLine(row: trackedLinesTop) != nil {
            if trackedLinesTop == 0 || terminal.getScrollInvariantLine(row: trackedLinesTop - 1) == nil {
                return trackedLinesTop
            }
            let exact = findFirstValidScrollInvariantRow(in: 0...trackedLinesTop)
            trackedLinesTop = exact
            return exact
        }

        if let found = scanForFirstValidScrollInvariantRow(from: trackedLinesTop, upTo: upperBound, stride: stride) {
            trackedLinesTop = found
            return found
        }

        if trackedLinesTop > 0,
           let found = scanForFirstValidScrollInvariantRow(from: 0, upTo: trackedLinesTop, stride: stride) {
            trackedLinesTop = found
            return found
        }

        return trackedLinesTop
    }

    private func scanForFirstValidScrollInvariantRow(from start: Int, upTo end: Int, stride: Int) -> Int? {
        guard start <= end else { return nil }
        var previous = start
        var probe = start
        while probe <= end {
            if terminal.getScrollInvariantLine(row: probe) != nil {
                return findFirstValidScrollInvariantRow(in: previous...probe)
            }
            if probe == end { break }
            previous = probe
            probe = min(probe + stride, end)
        }
        return nil
    }

    private func findFirstValidScrollInvariantRow(in range: ClosedRange<Int>) -> Int {
        var low = range.lowerBound
        var high = range.upperBound
        while low < high {
            let mid = low + (high - low) / 2
            if terminal.getScrollInvariantLine(row: mid) != nil {
                high = mid
            } else {
                low = mid + 1
            }
        }
        return low
    }

    func scrollToBottomAndUnlock() {
        setAutoScrollLocked(false, scrollToBottomIfUnlocked: true)
    }

    static func isScrollToBottomKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .command else { return false }
        let downArrowString = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        return event.keyCode == 125 || event.charactersIgnoringModifiers == downArrowString
    }

    /// 仅当当前终端自身为 `firstResponder` 时响应 `⌘↓` 滚至底部并解锁，绝不劫持任何文本输入框的系统 `⌘↓`（REV-003）。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.isScrollToBottomKeyEquivalent(event),
           window?.firstResponder === self {
            scrollToBottomAndUnlock()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @discardableResult
    func searchNext(
        _ term: String,
        caseSensitive: Bool = false,
        regex: Bool = false,
        wholeWord: Bool = false
    ) -> Bool {
        let trimmed = term
        guard !trimmed.isEmpty else {
            clearLogSearch()
            return false
        }
        return findNext(
            trimmed,
            options: SearchOptions(caseSensitive: caseSensitive, regex: regex, wholeWord: wholeWord),
            scrollToResult: true
        )
    }

    @discardableResult
    func searchPrevious(
        _ term: String,
        caseSensitive: Bool = false,
        regex: Bool = false,
        wholeWord: Bool = false
    ) -> Bool {
        let trimmed = term
        guard !trimmed.isEmpty else {
            clearLogSearch()
            return false
        }
        return findPrevious(
            trimmed,
            options: SearchOptions(caseSensitive: caseSensitive, regex: regex, wholeWord: wholeWord),
            scrollToResult: true
        )
    }

    func clearLogSearch() {
        clearSearch()
    }

    private func updateAutoScrollLock(_ locked: Bool) {
        guard isAutoScrollLocked != locked else { return }
        isAutoScrollLocked = locked
        onAutoScrollLockChange?(locked)
    }

    func resetHistory() {
        historyLines = historyGrowthLines
        estimatedOutputRows = 0
        currentOutputColumn = 0
        trackedLinesTop = 0
        totalScrollEvents = 0
        batchScrollCount = 0
        terminal.changeHistorySize(historyLines)
        updateAutoScrollLock(false)
    }

    /// 供「复制终端输出」使用：去掉宽字符占位产生的 NUL 和滚动历史首尾的空行，
    /// 避免复制内容里夹着不可见字符或一大段空白。
    func copyableBufferText() -> String {
        let raw = String(decoding: terminal.getBufferAsData(kind: .active), as: UTF8.self)
            .replacingOccurrences(of: "\u{0}", with: "")
        var lines = raw.components(separatedBy: "\n")
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    private func growHistory(for bytes: ArraySlice<UInt8>) {
        let columns = max(terminal.cols, 1)
        // ponytail: raw bytes can overestimate ANSI/UTF-8 width; use SwiftTerm row callbacks if exposed.
        for byte in bytes {
            switch byte {
            case 0x0A:
                recordOutputRow()
                currentOutputColumn = 0
            case 0x0D:
                currentOutputColumn = 0
            case 0x08:
                currentOutputColumn = max(currentOutputColumn - 1, 0)
            default:
                currentOutputColumn += 1
                if currentOutputColumn >= columns {
                    recordOutputRow()
                    currentOutputColumn = 0
                }
            }
        }
        let targetLines = min(
            maximumHistoryLines,
            max(
                historyGrowthLines,
                ((estimatedOutputRows + historyGrowthLines - 1) / historyGrowthLines)
                    * historyGrowthLines
            )
        )
        guard targetLines > historyLines else { return }
        historyLines = targetLines
        terminal.changeHistorySize(historyLines)
    }

    private func recordOutputRow() {
        estimatedOutputRows = min(estimatedOutputRows + 1, maximumHistoryLines)
    }
}

@MainActor
final class SwiftTermProjectRunEngine: NSObject, ProjectRunProcessEngine, @preconcurrency LocalProcessTerminalViewDelegate {
    let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
    var terminalView: NSView { terminal }
    var onExit: ((Int32?) -> Void)?
    var onShellState: ((Bool, Int32?) -> Void)?
    var onUserInterrupt: (() -> Void)?
    private(set) var isShellReady = false
    private var shellIntegration: ProjectRunShellIntegration?
    private(set) var ownedProcessIDs: Set<pid_t>?
    var physicalMemoryBytes: UInt64? {
        guard ownedProcessIDs != nil else { return nil }
        var processIDs: Set<pid_t> = []
        for witness in ownedGroupWitnesses.values.flatMap(\.values) {
            switch witness.state {
            case .current:
                processIDs.insert(witness.processID)
            case .gone:
                continue
            case .uncertain:
                return nil
            }
        }
        return ProjectRunPhysicalMemory.total(processIDs: processIDs)
    }

    private let processMonitorBox = ProjectRunDispatchSourceBox()
    private var ownershipSubscriptionID: UUID?
    private var ownershipMonitorGeneration = UUID()
    private var monitoredPID: pid_t?
    private var trackedProcessGroups: Set<pid_t> = []
    private var ownershipToken: ProjectRunPTYOwnershipToken?
    private var uncontainedProcess: ProjectRunProcessIdentityToken?
    private var unresolvedProcessID: pid_t?
    private var ownedGroupWitnesses: [pid_t: [pid_t: ProjectRunProcessIdentityToken]] = [:]

    override init() {
        super.init()
        terminal.applyTerminalFontSize(TerminalFontSettings.load(), force: true)
        terminal.applyTerminalTheme(preference: TerminalColorSchemePreference.load(), force: true)
        terminal.processDelegate = self
        terminal.onInput = { [weak self] data in
            guard data.contains(10) || data.contains(13) || data.contains(3) || data.contains(4) else { return }
            if data.elementsEqual([3]) { self?.onUserInterrupt?() }
            self?.markShellBusy()
        }
        terminal.terminal.registerOscHandler(code: ProjectRunShellIntegration.oscCode) { [weak self] data in
            guard let self, let integration = self.shellIntegration else { return }
            let fields = String(decoding: data, as: UTF8.self).split(separator: ";")
            guard let token = fields.first, token == integration.token else { return }
            if fields.count == 2, fields[1] == "C" {
                self.markShellBusy()
            } else if fields.count == 3, fields[1] == "P", let code = Int32(fields[2]), (0...255).contains(code) {
                guard tcgetpgrp(self.terminal.process.childfd) == self.terminal.process.shellPid else { return }
                self.isShellReady = true
                self.onShellState?(true, code)
            }
        }
    }

    func startShell(executable: String, workingDirectory: String) throws {
        shellIntegration = try ProjectRunShellIntegration(executable: executable)
        guard let integration = shellIntegration else { return }
        isShellReady = false
        try start(executable: executable, arguments: integration.arguments,
                  loginName: integration.loginName, workingDirectory: workingDirectory)
    }

    func execute(command: String, workingDirectory: String) throws {
        guard isShellReady, tcgetpgrp(terminal.process.childfd) == terminal.process.shellPid,
              let shellIntegration else { throw ProjectRunLaunchError.shellNotReady }
        let input = try shellIntegration.commandInput(command, workingDirectory: workingDirectory)
        markShellBusy()
        terminal.process.send(data: Array(input.utf8)[...])
    }

    func interrupt() -> Bool {
        guard terminal.process.running else { return false }
        markShellBusy()
        terminal.process.send(data: [3][...])
        return true
    }

    private func markShellBusy() {
        guard shellIntegration != nil else { return }
        isShellReady = false
        onShellState?(false, nil)
    }

    func start(
        executable: String,
        arguments: [String],
        loginName: String,
        workingDirectory: String
    ) throws {
        ownedProcessIDs = nil
        if let unresolvedProcessID {
            guard Darwin.kill(unresolvedProcessID, 0) != 0, errno == ESRCH else {
                throw ProjectRunLaunchError.previousProcessesStillRunning
            }
            self.unresolvedProcessID = nil
        }
        if let uncontainedProcess {
            _ = uncontainedProcess.terminate()
            guard case .gone = uncontainedProcess.state else {
                throw ProjectRunLaunchError.previousProcessesStillRunning
            }
            self.uncontainedProcess = nil
        }
        if let ownershipToken {
            guard let ownership = refreshOwnedProcessGroups(
                onTerminal: ownershipToken.terminalDevice
            ), ownership.groups.isEmpty, !ownership.isUncertain else {
                throw ProjectRunLaunchError.previousProcessesStillRunning
            }
            self.ownershipToken = nil
            trackedProcessGroups.removeAll()
            ownedGroupWitnesses.removeAll()
        }
        let previousPID = terminal.process.shellPid
        // forkpty inherits this thread's signal mask. Dispatch/XCTest may block SIGINT;
        // Bash builtins then ignore terminal Ctrl+C unless the child starts unblocked.
        var emptyMask = sigset_t(0)
        var previousMask = sigset_t(0)
        guard pthread_sigmask(SIG_SETMASK, &emptyMask, &previousMask) == 0 else {
            throw ProjectRunLaunchError.processDidNotStart
        }
        defer { pthread_sigmask(SIG_SETMASK, &previousMask, nil) }
        terminal.startProcess(
            executable: executable,
            args: arguments,
            environment: shellIntegration?.environment,
            execName: loginName,
            currentDirectory: workingDirectory
        )
        let pid = terminal.process.shellPid
        guard pid > 1, pid != previousPID || terminal.process.running else {
            throw ProjectRunLaunchError.processDidNotStart
        }
        let childProcessToken = ProjectRunProcessIdentityToken(processID: pid)
        guard let ownershipToken = ProjectRunPTYOwnershipToken(
            masterDescriptor: terminal.process.childfd
        ) else {
            guard let childProcessToken else {
                if Darwin.kill(pid, 0) != 0, errno == ESRCH {
                    throw ProjectRunLaunchError.processDidNotStart
                }
                unresolvedProcessID = pid
                throw ProjectRunLaunchError.processCouldNotBeContained
            }
            uncontainedProcess = childProcessToken
            _ = childProcessToken.terminate()
            throw ProjectRunLaunchError.processCouldNotBeContained
        }
        trackedProcessGroups = [pid]
        self.ownershipToken = ownershipToken
        _ = refreshOwnedProcessGroups(onTerminal: ownershipToken.terminalDevice)
        monitor(pid)
        monitorOwnership(ownershipToken)
    }

    func clearTerminal() {
        if terminal.terminal.isCurrentBufferAlternate {
            terminal.terminal.resetNormalBuffer()
        }
        terminal.feed(text: "\u{1B}[3J\u{1B}[2J\u{1B}[H")
        terminal.resetHistory()
    }

    func recentOutputText() -> String {
        terminal.copyableBufferText()
    }

    func signalProcessGroups(_ signal: Int32) -> Bool {
        signalProcessGroups(signal, preloadedSnapshot: nil)
    }

    func signalProcessGroups(
        _ signal: Int32,
        preloadedSnapshot: [ProjectRunProcessSnapshot]?
    ) -> Bool {
        reapChild()
        if let unresolvedProcessID {
            guard Darwin.kill(unresolvedProcessID, 0) != 0, errno == ESRCH else { return false }
            self.unresolvedProcessID = nil
            return true
        }
        if let uncontainedProcess {
            return uncontainedProcess.terminate()
        }
        let rootPID = terminal.process.shellPid
        if rootPID > 0 {
            trackedProcessGroups.formUnion(processGroups(rootedAt: rootPID))
        }
        guard let ownershipToken,
              let ownership = refreshOwnedProcessGroups(
                  onTerminal: ownershipToken.terminalDevice,
                  preloadedSnapshot: preloadedSnapshot
              ) else {
            return false
        }
        let ownedProcessGroups = ownership.groups
        trackedProcessGroups.formUnion(ownedProcessGroups)
        let signaled = ProjectRunSignalTargets.signal(
            signal,
            requestedGroups: trackedProcessGroups,
            ownedGroups: ownedProcessGroups
        )
        return signaled && !ownership.isUncertain
    }

    func processTerminated(source _: TerminalView, exitCode rawWaitStatus: Int32?) {
        reapChild(fallbackWaitStatus: rawWaitStatus)
    }

    private func reapChild(fallbackWaitStatus: Int32? = nil) {
        guard let pid = monitoredPID else { return }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid {
            finish(pid: pid, rawWaitStatus: status)
        } else if result == -1, errno == ECHILD {
            // SwiftTerm may have already reaped this child before notifying us.
            finish(pid: pid, rawWaitStatus: fallbackWaitStatus)
        }
    }

    func sizeChanged(source _: LocalProcessTerminalView, newCols _: Int, newRows _: Int) {}
    func setTerminalTitle(source _: LocalProcessTerminalView, title _: String) {}
    func hostCurrentDirectoryUpdate(source _: TerminalView, directory _: String?) {}

    private func monitor(_ pid: pid_t) {
        monitoredPID = pid
        let monitor = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        monitor.setEventHandler { [weak self] in
            self?.reapChild()
        }
        processMonitorBox.replace(with: monitor)
        monitor.activate()
    }

    func tearDownForForcedRemoval() {
        reapChild()
        monitoredPID = nil
        processMonitorBox.cancel()
        ownershipMonitorGeneration = UUID()
        if let subscriptionID = ownershipSubscriptionID {
            ProjectRunProcessSnapshotMonitor.shared.unsubscribe(subscriptionID)
            ownershipSubscriptionID = nil
        }
    }

    private func monitorOwnership(_ ownershipToken: ProjectRunPTYOwnershipToken) {
        if let existing = ownershipSubscriptionID {
            ProjectRunProcessSnapshotMonitor.shared.unsubscribe(existing)
            ownershipSubscriptionID = nil
        }
        let generation = UUID()
        ownershipMonitorGeneration = generation
        let terminalDevice = ownershipToken.terminalDevice
        ownershipSubscriptionID = ProjectRunProcessSnapshotMonitor.shared.subscribe { [weak self] snapshot in
            guard let self,
                  self.ownershipMonitorGeneration == generation,
                  self.ownershipToken?.terminalDevice == terminalDevice else { return }
            self.reapChild()
            guard self.ownershipMonitorGeneration == generation else { return }
            _ = self.applyOwnedProcessSnapshot(snapshot, terminalDevice: terminalDevice)
        }
    }

    deinit {
        processMonitorBox.cancel()
        let subscriptionID = ownershipSubscriptionID
        if let subscriptionID {
            Task { @MainActor in
                ProjectRunProcessSnapshotMonitor.shared.unsubscribe(subscriptionID)
            }
        }
    }

    private func processGroups(rootedAt rootPID: pid_t) -> Set<pid_t> {
        var pending = [rootPID]
        var processes: Set<pid_t> = []
        while let process = pending.popLast() {
            guard processes.insert(process).inserted else { continue }
            let capacity = Int(proc_listchildpids(process, nil, 0))
            guard capacity > 0 else { continue }
            var children = [pid_t](
                repeating: 0,
                count: (capacity + MemoryLayout<pid_t>.size - 1) / MemoryLayout<pid_t>.size
            )
            let count = children.withUnsafeMutableBytes {
                proc_listchildpids(
                    process,
                    $0.baseAddress,
                    Int32($0.count * MemoryLayout<pid_t>.size)
                )
            }
            if count > 0 {
                pending.append(contentsOf: children.prefix(Int(count) / MemoryLayout<pid_t>.size))
            }
        }
        return Set(processes.compactMap { process in
            let group = getpgid(process)
            return group > 0 ? group : nil
        })
    }

    private func refreshOwnedProcessGroups(
        onTerminal terminalDevice: UInt32,
        preloadedSnapshot: [ProjectRunProcessSnapshot]? = nil
    ) -> (groups: Set<pid_t>, isUncertain: Bool)? {
        let snapshot: [ProjectRunProcessSnapshot]
        if let preloadedSnapshot {
            snapshot = preloadedSnapshot
        } else if let fresh = ProjectRunProcessSnapshotReader.read(userID: getuid()) {
            snapshot = fresh
        } else {
            return nil
        }
        return applyOwnedProcessSnapshot(snapshot, terminalDevice: terminalDevice)
    }

    private func applyOwnedProcessSnapshot(
        _ snapshot: [ProjectRunProcessSnapshot],
        terminalDevice: UInt32
    ) -> (groups: Set<pid_t>, isUncertain: Bool) {
        let ownedProcesses = snapshot.map {
            ProjectRunOwnedProcess(
                userID: $0.userID,
                terminalDevice: $0.terminalDevice,
                processGroup: $0.processGroup
            )
        }
        let attachedGroups = ProjectRunProcessOwnership.processGroups(
            in: ownedProcesses,
            userID: getuid(),
            terminalDevice: terminalDevice
        )
        for process in snapshot {
            let group = process.processGroup
            guard attachedGroups.contains(group) else { continue }
            ownedGroupWitnesses[group, default: [:]][process.processID] = ProjectRunProcessIdentityToken(
                snapshot: process
            )
        }

        var groups: Set<pid_t> = []
        var isUncertain = false
        var validatedWitnesses: [pid_t: [pid_t: ProjectRunProcessIdentityToken]] = [:]
        for (ownedGroup, witnesses) in ownedGroupWitnesses {
            for (processID, witness) in witnesses {
                switch witness.state {
                case let .current(processGroup):
                    guard let group = ProjectRunProcessOwnership.revalidatedGroup(
                        witnessedGroup: ownedGroup,
                        currentGroup: processGroup
                    ) else { continue }
                    validatedWitnesses[group, default: [:]][processID] = witness
                    groups.insert(group)
                case .gone:
                    continue
                case .uncertain:
                    validatedWitnesses[ownedGroup, default: [:]][processID] = witness
                    isUncertain = true
                }
            }
        }
        ownedGroupWitnesses = validatedWitnesses
        ownedProcessIDs = isUncertain ? nil : Set(validatedWitnesses.values.flatMap { $0.keys })
        return (groups, isUncertain)
    }

    private func finish(pid: pid_t, rawWaitStatus: Int32?) {
        guard monitoredPID == pid else { return }
        monitoredPID = nil
        processMonitorBox.cancel()
        ownershipMonitorGeneration = UUID()
        if let subscriptionID = ownershipSubscriptionID {
            ProjectRunProcessSnapshotMonitor.shared.unsubscribe(subscriptionID)
            ownershipSubscriptionID = nil
        }
        if let ownershipToken {
            _ = refreshOwnedProcessGroups(onTerminal: ownershipToken.terminalDevice)
        }
        isShellReady = false
        shellIntegration = nil
        guard let rawWaitStatus else {
            onExit?(nil)
            return
        }
        let signal = rawWaitStatus & 0x7f
        onExit?(signal == 0 ? (rawWaitStatus >> 8) & 0xff : 128 + signal)
    }
}

@MainActor
final class ProjectRunSession: ObservableObject, Identifiable {
    let id: String
    let terminalView: NSView
    @Published fileprivate(set) var state: ProjectRunSessionState = .inactive
    @Published fileprivate(set) var currentExecution: ProjectRunExecution?
    @Published fileprivate(set) var failureExecution: ProjectRunExecution?
    @Published fileprivate(set) var lastSuccessfulCommand: String?
    @Published fileprivate(set) var startedAt: Date?
    @Published fileprivate(set) var failureMessage: String?
    @Published fileprivate(set) var failureAt: Date?
    @Published fileprivate(set) var lastExitCode: Int32?
    @Published fileprivate(set) var hasTerminal = false
    @Published private(set) var isAutoScrollLocked = false
    fileprivate var onAutoScrollLockStateChange: (() -> Void)?
    fileprivate var shellID = UUID()
    fileprivate var activityID = UUID()
    fileprivate var executionIsRunning = false
    fileprivate var pendingLaunch: ProjectRunFrozenStartRequest?
    fileprivate var interruptID: UUID?
    fileprivate(set) var isClosing = false
    fileprivate var removeAfterClose = false

    var activeExecution: ProjectRunExecution? {
        state.isLive && (executionIsRunning || pendingLaunch != nil) ? currentExecution : nil
    }

    var ownedProcessIDs: Set<pid_t>? { engine.ownedProcessIDs }
    var physicalMemoryBytes: UInt64? { engine.physicalMemoryBytes }
    var recentOutputText: String { engine.recentOutputText() }
    var hasPendingRunTransition: Bool { pendingLaunch != nil || pendingRestart != nil }
    fileprivate(set) var currentRunOutputBaseline: String?

    var currentRunOutputText: String {
        Self.sliceOutputSinceBaseline(fullText: recentOutputText, baseline: currentRunOutputBaseline)
    }

    static func sliceOutputSinceBaseline(fullText: String, baseline: String?) -> String {
        guard let baseline, !baseline.isEmpty else { return fullText }
        if fullText == baseline { return "" }
        if fullText.hasPrefix(baseline) {
            var suffix = String(fullText.dropFirst(baseline.count))
            if suffix.hasPrefix("\r\n") {
                suffix.removeFirst(2)
            } else if suffix.hasPrefix("\n") {
                suffix.removeFirst()
            }
            return suffix
        }
        let baselineLines = baseline.components(separatedBy: "\n")
        let fullLines = fullText.components(separatedBy: "\n")
        if baselineLines.count > 1 {
            let stablePrefix = Array(baselineLines.dropLast())
            if fullLines.count >= stablePrefix.count,
               Array(fullLines.prefix(stablePrefix.count)) == stablePrefix {
                if fullLines.count >= baselineLines.count,
                   fullLines[baselineLines.count - 1] == baselineLines.last {
                    return fullLines.dropFirst(baselineLines.count).joined(separator: "\n")
                }
                return fullLines.dropFirst(stablePrefix.count).joined(separator: "\n")
            }
        } else if let firstBaseline = baselineLines.first, !firstBaseline.isEmpty {
            if fullLines.first == firstBaseline {
                return fullLines.dropFirst(1).joined(separator: "\n")
            }
        }

        // Scrollback eviction only removes lines from the top, so any surviving baseline tail
        // must align at the start (prefix) of `fullLines`. Never scan backwards from the end
        // with a single-line prompt anchor, which would falsely match a post-crash prompt.
        let maxExactOverlap = min(baselineLines.count, fullLines.count)
        if maxExactOverlap >= 2 {
            for overlap in stride(from: maxExactOverlap, through: 2, by: -1) {
                let tail = Array(baselineLines.suffix(overlap))
                if tail.filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).count >= 2,
                   Array(fullLines.prefix(overlap)) == tail {
                    return fullLines.dropFirst(overlap).joined(separator: "\n")
                }
            }
        }

        // Also handle top eviction when the final baseline line was an interactive prompt
        // overwritten in place by the new command (e.g. baseline ending with "% ").
        if baselineLines.count > 1, let promptLine = baselineLines.last {
            let stableLines = Array(baselineLines.dropLast())
            let maxStableOverlap = min(stableLines.count, fullLines.count)
            if maxStableOverlap >= 1 {
                for overlap in stride(from: maxStableOverlap, through: 1, by: -1) {
                    let tail = Array(stableLines.suffix(overlap))
                    let nonEmptyCount = tail.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
                    let matchesPrefix = Array(fullLines.prefix(overlap)) == tail
                    guard matchesPrefix else { continue }
                    if nonEmptyCount >= 2 {
                        return fullLines.dropFirst(overlap).joined(separator: "\n")
                    }
                    if nonEmptyCount == 1,
                       !promptLine.isEmpty,
                       fullLines.count > overlap,
                       fullLines[overlap].hasPrefix(promptLine) {
                        return fullLines.dropFirst(overlap).joined(separator: "\n")
                    }
                }
            }
        }

        return fullText
    }

    fileprivate let engine: any ProjectRunProcessEngine
    fileprivate var pendingStopExitCode: Int32?
    fileprivate var pendingRestart: ProjectRunFrozenStartRequest?
    fileprivate var stopRequestedByUser = false
    fileprivate var autoOpenGeneration = UUID()

    fileprivate init(configurationID: String, engine: any ProjectRunProcessEngine) {
        id = configurationID
        terminalView = engine.terminalView
        self.engine = engine
        if let terminal = engine.terminalView as? AdaptiveProjectRunTerminalView {
            terminal.onAutoScrollLockChange = { [weak self] locked in
                guard let self else { return }
                self.isAutoScrollLocked = locked
                self.onAutoScrollLockStateChange?()
            }
        }
    }

    func setAutoScrollLocked(_ locked: Bool) {
        if let terminal = terminalView as? AdaptiveProjectRunTerminalView {
            terminal.setAutoScrollLocked(locked, scrollToBottomIfUnlocked: true)
        } else if isAutoScrollLocked != locked {
            isAutoScrollLocked = locked
            onAutoScrollLockStateChange?()
        }
    }

    func scrollToBottomAndUnlock() {
        setAutoScrollLocked(false)
    }
}

struct ProjectRunWorkingDirectory {
    static func normalize(path: String) throws -> String {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.contains("\0") else { throw ProjectRunConfigurationError.workingDirectoryInaccessible }
        return path
    }

    static func location(projectRoot: String?, workingDirectory: String) throws -> URL {
        let path = try normalize(path: workingDirectory)
        let unresolved: URL
        if path.isEmpty {
            unresolved = projectRoot.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser
        } else if NSString(string: path).isAbsolutePath {
            unresolved = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            guard let projectRoot else { throw ProjectRunConfigurationError.relativeDirectoryNeedsProject }
            unresolved = URL(fileURLWithPath: projectRoot, isDirectory: true).appendingPathComponent(path, isDirectory: true)
        }
        return unresolved.standardizedFileURL
    }

    static func resolve(projectRoot: String?, workingDirectory: String) throws -> URL {
        let directory = try location(projectRoot: projectRoot, workingDirectory: workingDirectory)
            .resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) else {
            throw ProjectRunConfigurationError.workingDirectoryMissing
        }
        guard isDirectory.boolValue else { throw ProjectRunConfigurationError.workingDirectoryNotDirectory }
        guard FileManager.default.isReadableFile(atPath: directory.path), access(directory.path, X_OK) == 0 else {
            throw ProjectRunConfigurationError.workingDirectoryInaccessible
        }
        return directory
    }
}

struct ProjectRunDeletionIntent {
    let workspaceID: String?
    let configurations: [ProjectRunConfiguration]
    let executionIDs: [String: ProjectRunExecution.ID]
    let title: String
    let projectIDs: Set<String>
    let accounts: [WorkspaceAccount]

    var configurationIDs: Set<String> { Set(configurations.map(\.id)) }
    var message: String {
        let targetDescription: String
        if workspaceID != nil {
            targetDescription = "将删除“\(title)”的 \(configurations.count) 个运行配置、\(projectIDs.count) 个项目记录、\(accounts.count) 个关联账号及工作区管理数据"
        } else if configurations.count > 1 {
            targetDescription = "将删除所选的 \(configurations.count) 个运行配置"
        } else {
            targetDescription = "将删除“\(title)”的 \(configurations.count) 个运行配置"
        }
        return targetDescription
            + "，并先停止 \(executionIDs.count) 个相关活动运行。停止或保存失败将保留记录。不会修改磁盘项目目录及文件。"
    }
}

struct ProjectRunBatchStartSummary {
    let totalCount: Int
    let previewNames: [String]
    let remainingCount: Int

    var message: String {
        let listed = previewNames.map { "• \($0)" }.joined(separator: "\n")
        let extra = remainingCount > 0 ? "\n…等共 \(totalCount) 个运行配置" : ""
        return "即将一次性启动 \(totalCount) 个运行配置，可能同时拉起多个终端与进程：\n\n\(listed)\(extra)\n\n确认继续全部启动吗？"
    }
}

struct ProjectRunLaunchEvent: Equatable, Sendable {
    let id: UUID
    let configurationID: String

    init(id: UUID = UUID(), configurationID: String) {
        self.id = id
        self.configurationID = configurationID
    }
}

@MainActor
final class ProjectRunCoordinator: ObservableObject {
    static let batchStartConfirmationThreshold = 5
    static let defaultBatchStartChunkSize = 4

    @Published private(set) var sessions: [String: ProjectRunSession] = [:]
    @Published private(set) var lastLaunchedEvent: ProjectRunLaunchEvent?
    @Published private(set) var pendingDeletion: ProjectRunDeletionIntent?
    @Published private(set) var activeDeletion: ProjectRunDeletionIntent?
    @Published private(set) var canEscapeActiveDeletion = false
    @Published private(set) var activeDeletionFailureMessage: String?
    @Published var deletionError: String?
    @Published private(set) var pendingBatchStart: ProjectRunBatchIntent?
    @Published var batchActionNotice: String?
    @Published private(set) var liveListeners: [PortListenerProcess]?
    @Published private(set) var lastPortScanAt: Date?
    @Published private(set) var portScanError: String?
    @Published private(set) var isRefreshingListeningPorts = false

    private let projectsModel: ProjectsViewModel
    private let makeEngine: () -> any ProjectRunProcessEngine
    private let shellProvider: any ProjectRunShellProviding
    private let scheduler: any ProjectRunScheduling
    private let scanListeningPorts: @Sendable () -> Result<[PortListenerProcess], PortScanError>
    private let autoRefreshPortsOnLifecycleChanges: Bool
    private let deletionEscapeDelay: Duration
    private let batchStartChunkSize: Int
    private let batchStartChunkDelay: Duration
    private var commandDrafts: [String: String] = [:]
    private var activeDeletionGeneration = UUID()
    private var deletionEscapeTask: Task<Void, Never>?
    private var batchStartTasks: [UUID: Task<Void, Never>] = [:]
    private var portRefreshTask: Task<Void, Never>?
    private var portRefreshPending = false
    private var terminalColorSchemePreference = TerminalColorSchemePreference.load()
    private var activeAppAppearance: AppAppearance = AppAppearance.load()
    private var terminalFontSize: Double = TerminalFontSettings.load()

    init(
        projectsModel: ProjectsViewModel,
        makeEngine: @escaping () -> any ProjectRunProcessEngine,
        shellProvider: any ProjectRunShellProviding,
        scheduler: any ProjectRunScheduling,
        deletionEscapeDelay: Duration = .seconds(6),
        batchStartChunkSize: Int = ProjectRunCoordinator.defaultBatchStartChunkSize,
        batchStartChunkDelay: Duration = .milliseconds(120),
        scanListeningPorts: @escaping @Sendable () -> Result<[PortListenerProcess], PortScanError> = { PortScanner().scan() },
        autoRefreshPortsOnLifecycleChanges: Bool = false
    ) {
        self.projectsModel = projectsModel
        self.makeEngine = makeEngine
        self.shellProvider = shellProvider
        self.scheduler = scheduler
        self.deletionEscapeDelay = deletionEscapeDelay
        self.batchStartChunkSize = max(batchStartChunkSize, 1)
        self.batchStartChunkDelay = batchStartChunkDelay
        self.scanListeningPorts = scanListeningPorts
        self.autoRefreshPortsOnLifecycleChanges = autoRefreshPortsOnLifecycleChanges
    }

    convenience init(projectsModel: ProjectsViewModel) {
        self.init(
            projectsModel: projectsModel,
            makeEngine: { SwiftTermProjectRunEngine() },
            shellProvider: LiveProjectRunShellProvider(),
            scheduler: MainProjectRunScheduler(),
            scanListeningPorts: { PortScanner().scan() },
            autoRefreshPortsOnLifecycleChanges: true
        )
    }

    var hasActivePortTrackingSessions: Bool {
        sessions.values.contains { session in
            switch session.state {
            case .starting, .running, .ready, .restarting: true
            default: false
            }
        }
    }

    func listenerBindings(for configurationID: String) -> [ListenerBinding]? {
        guard let session = sessions[configurationID],
              session.state == .running || session.state == .ready,
              let ownedPIDs = session.ownedProcessIDs,
              let listeners = liveListeners else {
            return nil
        }
        let bindings = Set(
            listeners
                .filter { ownedPIDs.contains($0.pid) }
                .flatMap(\.bindings)
        )
        return bindings.sorted {
            if $0.port != $1.port { return $0.port < $1.port }
            if $0.family != $1.family { return $0.family.rawValue < $1.family.rawValue }
            return $0.address < $1.address
        }
    }

    func listeningPorts(for configurationID: String) -> [Int] {
        guard let bindings = listenerBindings(for: configurationID) else { return [] }
        return Set(bindings.map { Int($0.port) }).sorted()
    }

    private static func pidOwnershipPriority(for state: ProjectRunSessionState) -> Int {
        switch state {
        case .running: 0
        case .starting, .restarting: 1
        case .ready: 2
        case .stopping, .stopFailed, .restartFailed: 3
        case .inactive, .stopped, .exited, .launchFailed: 4
        }
    }

    func ownedConfigurationByPID() -> [Int32: ProjectRunConfiguration] {
        let configByID = Dictionary(uniqueKeysWithValues: projectsModel.document.runConfigurations.map { ($0.id, $0) })
        let liveEntries = sessions
            .compactMap { configID, session -> (config: ProjectRunConfiguration, session: ProjectRunSession, pids: Set<Int32>)? in
                guard session.state.isLive,
                      let config = configByID[configID],
                      let pids = session.ownedProcessIDs,
                      !pids.isEmpty else { return nil }
                return (config, session, pids)
            }
            .sorted { lhs, rhs in
                let lhsRank = Self.pidOwnershipPriority(for: lhs.session.state)
                let rhsRank = Self.pidOwnershipPriority(for: rhs.session.state)
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return lhs.config.id < rhs.config.id
            }

        var owners: [Int32: ProjectRunConfiguration] = [:]
        for entry in liveEntries {
            for pid in entry.pids where owners[pid] == nil {
                owners[pid] = entry.config
            }
        }
        return owners
    }

    func refreshListeningPorts(force: Bool = false) {
        if isRefreshingListeningPorts {
            if force { portRefreshPending = true }
            return
        }
        isRefreshingListeningPorts = true
        let scanner = scanListeningPorts
        let detachedScan = Task.detached(priority: .utility) {
            scanner()
        }
        portRefreshTask = Task { @MainActor [weak self] in
            let result = await detachedScan.value
            guard let self, !Task.isCancelled else { return }
            switch result {
            case let .success(processes):
                self.liveListeners = processes
                self.lastPortScanAt = Date()
                self.portScanError = nil
            case let .failure(error):
                self.portScanError = error.localizedDescription
            }
            self.isRefreshingListeningPorts = false
            self.portRefreshTask = nil
            if self.portRefreshPending {
                self.portRefreshPending = false
                self.refreshListeningPorts()
            }
        }
    }

    private func refreshPortsIfNeededForLifecycleChange() {
        guard autoRefreshPortsOnLifecycleChanges else { return }
        refreshListeningPorts(force: true)
    }

    var activeDeletionProgress: (stopped: Int, total: Int)? {
        guard let intent = activeDeletion else { return nil }
        let total = intent.executionIDs.count
        let stopped = intent.executionIDs.keys.reduce(into: 0) { count, id in
            if sessions[id]?.state.isLive != true {
                count += 1
            }
        }
        return (stopped, total)
    }

    var pendingBatchStartSummary: ProjectRunBatchStartSummary? {
        guard let intent = pendingBatchStart else { return nil }
        let names = intent.startRequests.map(\.configuration.name)
        let previewLimit = 6
        let preview = Array(names.prefix(previewLimit))
        return ProjectRunBatchStartSummary(
            totalCount: names.count,
            previewNames: preview,
            remainingCount: max(names.count - preview.count, 0)
        )
    }

    func runConfigurations(projectID: String? = nil, workspaceID: String? = nil) -> [ProjectRunConfiguration] {
        projectsModel.runConfigurations(projectID: projectID, workspaceID: workspaceID).map { configuration in
            guard let command = commandDrafts[configuration.id] else { return configuration }
            var draft = configuration
            draft.command = command
            return draft
        }
    }

    var isRefreshingProjects: Bool {
        projectsModel.isRefreshingProjects
    }

    func refreshProjects() {
        projectsModel.refreshProjects()
        objectWillChange.send()
    }

    @discardableResult
    func createRunConfiguration(
        projectID: String? = nil,
        name: String,
        command: String,
        workingDirectory: String,
        webURL: String? = nil,
        autoOpenWeb: Bool = false,
        autoOpenWebDelaySeconds: Int = 2
    ) -> ProjectRunConfiguration? {
        projectsModel.createRunConfiguration(
            projectID: projectID,
            name: name,
            command: command,
            workingDirectory: workingDirectory,
            webURL: webURL,
            autoOpenWeb: autoOpenWeb,
            autoOpenWebDelaySeconds: autoOpenWebDelaySeconds
        )
    }

    @discardableResult
    func updateRunConfiguration(
        _ configuration: ProjectRunConfiguration,
        name: String,
        command: String,
        workingDirectory: String,
        webURL: String? = nil,
        autoOpenWeb: Bool = false,
        autoOpenWebDelaySeconds: Int = 2,
        reassociateProject: Bool = false
    ) -> Bool {
        guard activeDeletion?.configurationIDs.contains(configuration.id) != true,
              let remembered = projectsModel.runConfigurations().first(where: { $0.id == configuration.id }),
              projectsModel.updateRunConfiguration(
                  configuration,
                  name: name,
                  command: command,
                  workingDirectory: workingDirectory,
                  webURL: webURL,
                  autoOpenWeb: autoOpenWeb,
                  autoOpenWebDelaySeconds: autoOpenWebDelaySeconds,
                  rememberCommand: false,
                  reassociateProject: reassociateProject
              ) else { return false }
        if command == remembered.command {
            commandDrafts.removeValue(forKey: configuration.id)
        } else {
            commandDrafts[configuration.id] = command
        }
        objectWillChange.send()
        return true
    }

    @discardableResult
    func setRunConfigurationEnabled(_ configuration: ProjectRunConfiguration, isEnabled: Bool) -> Bool {
        guard isEnabled || sessions[configuration.id]?.state.isLive != true,
              projectsModel.setRunConfigurationEnabled(configuration, isEnabled: isEnabled) else {
            return false
        }
        objectWillChange.send()
        return true
    }

    @discardableResult
    func setRunConfigurationsEnabled(
        _ configurations: [ProjectRunConfiguration],
        isEnabled: Bool
    ) -> (updated: Int, skippedLive: Int)? {
        guard activeDeletion == nil else { return nil }
        var targetIDs: Set<String> = []
        var skippedLive = 0
        for configuration in configurations {
            if !isEnabled, sessions[configuration.id]?.state.isLive == true {
                skippedLive += 1
                continue
            }
            targetIDs.insert(configuration.id)
        }
        guard let updated = projectsModel.setRunConfigurationsEnabled(
            ids: targetIDs,
            isEnabled: isEnabled
        ) else {
            return nil
        }
        let action = isEnabled ? "启用" : "禁用"
        if updated > 0, skippedLive > 0 {
            batchActionNotice = "已\(action) \(updated) 个运行配置（已跳过 \(skippedLive) 个活动会话）"
        } else if updated > 0 {
            batchActionNotice = "已\(action) \(updated) 个运行配置"
        } else if skippedLive > 0 {
            batchActionNotice = "已跳过 \(skippedLive) 个活动会话，未变更配置状态"
        } else {
            batchActionNotice = "所选配置已是目标状态"
        }
        objectWillChange.send()
        return (updated, skippedLive)
    }

    func clearBatchActionNotice() {
        batchActionNotice = nil
    }

    @discardableResult
    func move(_ target: WorkspaceMoveTarget, to workspaceID: String, includingRelated: Bool) -> Bool {
        guard activeDeletion == nil else { return false }
        let restarts = sessions.values.compactMap { session -> ProjectRunFrozenStartRequest? in
            guard let request = session.pendingRestart ?? session.pendingLaunch,
                  (try? validateProjectContext(
                      request.configuration, projectRoot: request.projectRoot,
                      preservesProjectContextAfterMove: request.preservesProjectContextAfterMove
                  )) != nil else { return nil }
            return request
        }
        guard projectsModel.move(target, to: workspaceID, includingRelated: includingRelated) else { return false }
        for var request in restarts {
            guard let current = projectsModel.document.runConfigurations.first(where: { $0.id == request.configuration.id }),
                  current.workspaceID != request.configuration.workspaceID
                    || current.deletedProjectPath != request.configuration.deletedProjectPath else { continue }
            // Only ownership changes; the submitted command and directory remain frozen.
            request.configuration.workspaceID = current.workspaceID
            request.configuration.deletedProjectTitle = current.deletedProjectTitle
            request.configuration.deletedProjectPath = current.deletedProjectPath
            request.preservesProjectContextAfterMove = true
            if sessions[current.id]?.pendingRestart != nil { sessions[current.id]?.pendingRestart = request }
            else { sessions[current.id]?.pendingLaunch = request }
        }
        objectWillChange.send()
        return true
    }

    func requestDeletion(configurationID: String? = nil, workspaceID: String? = nil) {
        if let workspaceID {
            requestWorkspaceDeletion(workspaceID: workspaceID)
        } else if let configurationID {
            requestDeletion(configurationIDs: [configurationID])
        }
    }

    func requestDeletion(configurationIDs: Set<String>) {
        guard activeDeletion == nil, !projectsModel.mutationsArePaused, !configurationIDs.isEmpty else { return }
        let configurations = projectsModel.runConfigurations().filter { configurationIDs.contains($0.id) }
        guard !configurations.isEmpty else { return }
        deletionError = nil
        pendingDeletion = ProjectRunDeletionIntent(
            workspaceID: nil,
            configurations: configurations,
            executionIDs: Dictionary(uniqueKeysWithValues: configurations.compactMap { configuration in
                sessions[configuration.id].flatMap { $0.state.isLive ? (configuration.id, $0.activityID) : nil }
            }),
            title: configurations.count == 1 ? configurations[0].name : "所选的 \(configurations.count) 个运行配置",
            projectIDs: [],
            accounts: []
        )
    }

    private func requestWorkspaceDeletion(workspaceID: String) {
        guard activeDeletion == nil, !projectsModel.mutationsArePaused else { return }
        guard let workspace = projectsModel.document.workspaces.first(where: { $0.id == workspaceID }) else { return }
        let configurations = projectsModel.runConfigurations().filter { $0.workspaceID == workspaceID }
        deletionError = nil
        pendingDeletion = ProjectRunDeletionIntent(
            workspaceID: workspaceID,
            configurations: configurations,
            executionIDs: Dictionary(uniqueKeysWithValues: configurations.compactMap { configuration in
                sessions[configuration.id].flatMap { $0.state.isLive ? (configuration.id, $0.activityID) : nil }
            }),
            title: workspace.name,
            projectIDs: Set(projectsModel.records.filter { $0.workspaceID == workspaceID }.map(\.id)),
            accounts: workspace.accounts
        )
    }

    func cancelDeletion() { pendingDeletion = nil }

    func cancelActiveDeletion() {
        guard activeDeletion != nil else { return }
        clearActiveDeletionState()
        objectWillChange.send()
    }

    func forceCompleteActiveDeletion() {
        guard let intent = activeDeletion else { return }
        let liveSessions = intent.executionIDs.keys.compactMap { id -> ProjectRunSession? in
            guard let session = sessions[id], session.state.isLive else { return nil }
            return session
        }
        let sharedSnapshot: [ProjectRunProcessSnapshot]? = liveSessions.count > 1
            ? ProjectRunProcessSnapshotReader.read(userID: getuid())
            : nil
        for session in liveSessions {
            _ = session.engine.signalProcessGroups(SIGKILL, preloadedSnapshot: sharedSnapshot)
        }
        commitDeletionContent(intent, tearDownSessions: true)
        objectWillChange.send()
    }

    func confirmDeletion() {
        guard let intent = pendingDeletion, activeDeletion == nil else { return }
        pendingDeletion = nil
        guard deletionContentsMatch(intent), intent.configurations.allSatisfy({
            (sessions[$0.id].flatMap { $0.state.isLive ? $0.activityID : nil }) == intent.executionIDs[$0.id]
        }) else {
            deletionError = "保存内容或运行已变化，请重新确认删除。"
            return
        }
        pendingBatchStart = nil
        cancelPendingBatchStartTasks()
        activeDeletion = intent
        canEscapeActiveDeletion = false
        activeDeletionFailureMessage = nil
        let generation = UUID()
        activeDeletionGeneration = generation
        let targets = intent.executionIDs.keys.compactMap { sessions[$0] }
        let sharedSnapshot: [ProjectRunProcessSnapshot]? = targets.count > 1
            ? ProjectRunProcessSnapshotReader.read(userID: getuid())
            : nil
        for session in targets {
            beginClosing(session, preloadedSnapshot: sharedSnapshot, notifyChange: false)
        }
        finishDeletionIfReady()
        if activeDeletion != nil, !canEscapeActiveDeletion {
            scheduleActiveDeletionEscape(for: generation)
        }
        objectWillChange.send()
    }

    private func clearActiveDeletionState() {
        activeDeletion = nil
        canEscapeActiveDeletion = false
        activeDeletionFailureMessage = nil
        activeDeletionGeneration = UUID()
        deletionEscapeTask?.cancel()
        deletionEscapeTask = nil
    }

    private func scheduleActiveDeletionEscape(for generation: UUID) {
        deletionEscapeTask?.cancel()
        let delay = deletionEscapeDelay
        deletionEscapeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self,
                  !Task.isCancelled,
                  self.activeDeletion != nil,
                  self.activeDeletionGeneration == generation else { return }
            self.canEscapeActiveDeletion = true
            self.objectWillChange.send()
        }
    }

    private func deletionContentsMatch(_ intent: ProjectRunDeletionIntent) -> Bool {
        let configurations = projectsModel.runConfigurations().filter {
            intent.workspaceID == nil ? intent.configurationIDs.contains($0.id) : $0.workspaceID == intent.workspaceID
        }
        guard configurations == intent.configurations else { return false }
        guard let workspaceID = intent.workspaceID else { return true }
        guard let workspace = projectsModel.document.workspaces.first(where: { $0.id == workspaceID }) else {
            return false
        }
        return Set(projectsModel.records.filter { $0.workspaceID == workspaceID }.map(\.id)) == intent.projectIDs
            && workspace.accounts == intent.accounts
    }

    private func finishDeletionIfReady() {
        guard let intent = activeDeletion else { return }
        if intent.configurationIDs.contains(where: {
            if case .stopFailed = sessions[$0]?.state { return true }
            return false
        }) {
            // 停止失败时默认仍保留全部保存记录（ADR-0014），但不退出删除态，
            // 立即开放逃生按钮供用户选择「取消删除」或「强制删除记录（跳过残留进程）」。
            deletionEscapeTask?.cancel()
            deletionEscapeTask = nil
            canEscapeActiveDeletion = true
            activeDeletionFailureMessage = "部分相关运行停止失败，已保留全部记录；可取消删除或强制删除记录（跳过残留进程）。"
            return
        }
        guard intent.configurationIDs.allSatisfy({ sessions[$0]?.state.isLive != true }) else { return }
        commitDeletionContent(intent, tearDownSessions: false)
    }

    private func commitDeletionContent(_ intent: ProjectRunDeletionIntent, tearDownSessions: Bool) {
        defer { clearActiveDeletionState() }
        guard deletionContentsMatch(intent) else {
            deletionError = "保存内容已变化，已保留记录，请重新确认删除。"
            return
        }
        let saved = projectsModel.deleteSavedContent(configurationIDs: intent.configurationIDs, workspaceID: intent.workspaceID)
        guard saved else {
            deletionError = projectsModel.operationError ?? "删除未完成，已保留记录，请重试。"
            return
        }
        for id in intent.configurationIDs {
            if tearDownSessions {
                sessions[id]?.engine.tearDownForForcedRemoval()
            }
            sessions.removeValue(forKey: id)
            commandDrafts.removeValue(forKey: id)
        }
    }

    func hasCommandDraft(configurationID: String) -> Bool {
        commandDrafts[configurationID] != nil
    }

    func session(for configurationID: String) -> ProjectRunSession? {
        sessions[configurationID]
    }

    var sessionSummary: ProjectRunSessionSummary {
        sessions.values.reduce(into: ProjectRunSessionSummary(running: 0, stopped: 0, exceptional: 0)) { summary, session in
            if session.failureMessage != nil { summary.exceptional += 1; return }
            switch session.state.summaryCategory {
            case .running: summary.running += 1
            case .ready: summary.ready += 1
            case .stopped: summary.stopped += 1
            case .exceptional: summary.exceptional += 1
            case .ignored: break
            }
        }
    }

    private func batchStopSessions(
        in scope: [ProjectRunConfiguration]
    ) -> [ProjectRunSession] {
        var includedExecutionIDs: Set<ProjectRunExecution.ID> = []
        return scope.compactMap { configuration in
            guard let session = sessions[configuration.id],
                  session.state.isLive,
                  !session.isClosing,
                  case let executionID = session.activityID,
                  includedExecutionIDs.insert(executionID).inserted else {
                return nil
            }
            return session
        }
    }

    func canStopBatch(in scope: [ProjectRunConfiguration]) -> Bool {
        !batchStopSessions(in: scope).isEmpty
    }

    func canCloseBatch(in scope: [ProjectRunConfiguration]) -> Bool {
        let targets = batchStopSessions(in: scope)
        return !targets.isEmpty && targets.allSatisfy { $0.state == .ready }
    }

    func stopBatch(in scope: [ProjectRunConfiguration], closeReadyTerminals: Bool = false) {
        guard let intent = makeBatchStopIntent(in: scope, closeReadyTerminals: closeReadyTerminals) else { return }
        submitBatchStop(intent)
    }

    func makeBatchStopIntent(
        in scope: [ProjectRunConfiguration], closeReadyTerminals: Bool = false
    ) -> ProjectRunBatchStopIntent? {
        let targets = batchStopSessions(in: scope)
        return targets.isEmpty
            ? nil
            : ProjectRunBatchStopIntent(
                executionIDs: targets.map(\.activityID),
                closesTerminals: closeReadyTerminals && targets.allSatisfy { $0.state == .ready }
            )
    }

    func submitBatchStop(_ intent: ProjectRunBatchStopIntent) {
        for executionID in intent.executionIDs {
            if intent.closesTerminals {
                guard let session = sessions.values.first(where: {
                    $0.activityID == executionID && $0.state == .ready && !$0.isClosing
                }) else { continue }
                closeTerminal(configurationID: session.id)
            } else {
                stop(executionID: executionID)
            }
        }
    }

    func batchStartCandidates(
        in scope: [ProjectRunConfiguration]
    ) -> [ProjectRunConfiguration] {
        let effectiveConfigurations = Dictionary(
            uniqueKeysWithValues: runConfigurations().map { ($0.id, $0) }
        )
        var includedConfigurationIDs: Set<String> = []
        return scope.compactMap { scopedConfiguration in
            guard includedConfigurationIDs.insert(scopedConfiguration.id).inserted,
                  let configuration = effectiveConfigurations[scopedConfiguration.id],
                  configuration.isEnabled,
                  sessions[configuration.id]?.state.canStart != false else {
                return nil
            }
            if configuration.projectID != nil {
                guard let project = configuration.associatedProject(in: projectsModel.records),
                      !project.availability.isUnavailable else { return nil }
            }
            return configuration
        }
    }

    func canStartBatch(in scope: [ProjectRunConfiguration]) -> Bool {
        !batchStartCandidates(in: scope).isEmpty
    }

    func makeBatchStartIntent(
        in scope: [ProjectRunConfiguration]
    ) -> ProjectRunBatchIntent {
        let requests: [ProjectRunFrozenStartRequest] = batchStartCandidates(in: scope).compactMap { configuration in
            let project = configuration.associatedProject(in: projectsModel.records)
            do {
                try validateProjectContext(configuration, projectRoot: project?.path)
                let directory = try ProjectRunWorkingDirectory.resolve(
                    projectRoot: project?.path,
                    workingDirectory: configuration.workingDirectory
                )
                return ProjectRunFrozenStartRequest(
                    configuration: configuration,
                    projectRoot: project?.path,
                    command: configuration.command,
                    workingDirectory: directory.path,
                    commandWasDraft: hasCommandDraft(configurationID: configuration.id),
                    environmentInjection: project?.normalizedEnvironmentInjectionCommand
                )
            } catch {
                _ = rejectStartAttempt(
                    configuration: configuration,
                    projectRoot: project?.path,
                    workingDirectory: nil,
                    error: error
                )
                return nil
            }
        }
        return ProjectRunBatchIntent(startRequests: requests)
    }

    func submitBatchStart(_ intent: ProjectRunBatchIntent) {
        guard activeDeletion == nil else { return }
        let requests = intent.startRequests
        guard !requests.isEmpty else { return }
        let firstEnd = min(batchStartChunkSize, requests.count)
        submitBatchStartChunk(requests[..<firstEnd])
        guard firstEnd < requests.count else { return }

        let remaining = Array(requests[firstEnd...])
        let chunkSize = batchStartChunkSize
        let chunkDelay = batchStartChunkDelay
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            defer { self?.batchStartTasks.removeValue(forKey: taskID) }
            var index = 0
            while index < remaining.count {
                try? await Task.sleep(for: chunkDelay)
                guard let self, !Task.isCancelled, self.activeDeletion == nil else { return }
                let nextIndex = min(index + chunkSize, remaining.count)
                self.submitBatchStartChunk(remaining[index..<nextIndex])
                index = nextIndex
            }
        }
        batchStartTasks[taskID] = task
    }

    private func submitBatchStartChunk(_ chunk: ArraySlice<ProjectRunFrozenStartRequest>) {
        for request in chunk {
            if let project = request.configuration.associatedProject(in: projectsModel.records),
               let message = availabilityMessage(project) {
                _ = rejectStartRequest(request, message: message)
                continue
            }
            _ = launch(request)
        }
    }

    private func cancelPendingBatchStartTasks() {
        for task in batchStartTasks.values {
            task.cancel()
        }
        batchStartTasks.removeAll()
    }

    func startBatch(in scope: [ProjectRunConfiguration]) {
        guard activeDeletion == nil else { return }
        requestBatchStart(makeBatchStartIntent(in: scope))
    }

    func requestBatchStart(_ intent: ProjectRunBatchIntent) {
        guard activeDeletion == nil, !intent.startRequests.isEmpty else { return }
        if intent.startRequests.count > Self.batchStartConfirmationThreshold {
            pendingBatchStart = intent
            return
        }
        submitBatchStart(intent)
    }

    func confirmBatchStart() {
        guard activeDeletion == nil, let intent = pendingBatchStart else { return }
        pendingBatchStart = nil
        submitBatchStart(intent)
    }

    func cancelBatchStart() {
        pendingBatchStart = nil
    }

    func activeConfigurationsFirst(
        _ configurations: [ProjectRunConfiguration]
    ) -> [ProjectRunConfiguration] {
        configurations.filter { sessions[$0.id]?.state.isLive == true }
            + configurations.filter { sessions[$0.id]?.state.isLive != true }
    }

    func run(_ configuration: ProjectRunConfiguration, project: ProjectRecord? = nil) -> ProjectRunActionResult {
        guard activeDeletion?.configurationIDs.contains(configuration.id) != true else { return .rejected("正在删除运行配置") }
        if let project, let message = availabilityMessage(project) {
            return rejectStartAttempt(configuration: configuration, projectRoot: project.path, workingDirectory: nil, message: message)
        }
        return run(configuration, projectRoot: project?.path ?? configuration.associatedProject(in: projectsModel.records)?.path)
    }

    func run(_ configuration: ProjectRunConfiguration, projectRoot: String?) -> ProjectRunActionResult {
        guard activeDeletion?.configurationIDs.contains(configuration.id) != true else { return .rejected("正在删除运行配置") }
        guard isRunConfigurationEnabled(configuration) else { return .rejected("运行配置已禁用") }
        guard sessions[configuration.id]?.state.canStart != false else {
            return .rejected("终端正忙，请停止或重启当前命令")
        }
        do {
            try validateProjectContext(configuration, projectRoot: projectRoot)
            let directory = try ProjectRunWorkingDirectory.resolve(
                projectRoot: projectRoot,
                workingDirectory: configuration.workingDirectory
            )
            let request = ProjectRunFrozenStartRequest(
                configuration: configuration,
                projectRoot: projectRoot,
                command: configuration.command,
                workingDirectory: directory.path,
                commandWasDraft: hasCommandDraft(configurationID: configuration.id),
                environmentInjection: projectEnvironmentInjection(for: configuration)
            )
            return launch(request)
        } catch {
            return rejectStartAttempt(
                configuration: configuration,
                projectRoot: projectRoot,
                workingDirectory: nil,
                error: error
            )
        }
    }

    func stop(executionID: ProjectRunExecution.ID) {
        guard let session = sessions.values.first(where: { $0.state.isLive && $0.activityID == executionID }) else { return }
        stop(configurationID: session.id)
    }

    func stop(configurationID: String) {
        guard let session = sessions[configurationID], session.state.isLive, !session.isClosing else { return }
        session.pendingRestart = nil
        session.pendingLaunch = nil
        beginInterrupt(session, restarting: false)
    }

    func stopOrCloseTerminal(configurationID: String) {
        if sessions[configurationID]?.state == .ready {
            closeTerminal(configurationID: configurationID)
        } else {
            stop(configurationID: configurationID)
        }
    }

    private func beginInterrupt(_ session: ProjectRunSession, restarting: Bool, sendInput: Bool = true) {
        session.autoOpenGeneration = UUID()
        let interruptID = UUID()
        session.interruptID = interruptID
        session.stopRequestedByUser = true
        session.state = restarting ? .restarting : .stopping
        if sendInput { _ = session.engine.interrupt() }
        objectWillChange.send()
        scheduler.schedule(after: .seconds(3)) { [weak self, weak session] in
            guard let self, let session, session.interruptID == interruptID, !session.isClosing else { return }
            session.interruptID = nil
            session.pendingLaunch = nil
            if restarting { self.failRestart(session, message: "中断未完成，未发送配置命令") }
            else { self.failStop(session, message: "中断未完成，可再次停止或关闭终端") }
        }
    }

    func restart(_ configuration: ProjectRunConfiguration, project: ProjectRecord? = nil) {
        guard activeDeletion?.configurationIDs.contains(configuration.id) != true else { return }
        if let project, let message = availabilityMessage(project) {
            failRestartAttempt(configuration: configuration, projectRoot: project.path, workingDirectory: nil, message: message)
            return
        }
        restart(configuration, projectRoot: project?.path ?? configuration.associatedProject(in: projectsModel.records)?.path)
    }

    func restart(_ configuration: ProjectRunConfiguration, projectRoot: String?) {
        guard activeDeletion?.configurationIDs.contains(configuration.id) != true else { return }
        guard let session = sessions[configuration.id], session.state.canRestart, !session.isClosing else { return }
        do {
            guard isRunConfigurationEnabled(configuration) else { throw ProjectRunConfigurationError.configurationNotFound }
            try validateProjectContext(configuration, projectRoot: projectRoot)
            let directory = try ProjectRunWorkingDirectory.resolve(
                projectRoot: projectRoot,
                workingDirectory: configuration.workingDirectory
            )
            session.pendingRestart = ProjectRunFrozenStartRequest(
                configuration: configuration,
                projectRoot: projectRoot,
                command: configuration.command,
                workingDirectory: directory.path,
                commandWasDraft: hasCommandDraft(configurationID: configuration.id),
                environmentInjection: projectEnvironmentInjection(for: configuration)
            )
            session.failureExecution = nil
            session.failureMessage = nil
            session.failureAt = nil
            beginInterrupt(session, restarting: true)
        } catch {
            failRestart(
                session,
                message: error.localizedDescription,
                failureExecution: makeExecution(
                    configuration: configuration,
                    projectRoot: projectRoot,
                    workingDirectory: nil
                )
            )
        }
    }

    private func beginClosing(
        _ session: ProjectRunSession,
        preloadedSnapshot: [ProjectRunProcessSnapshot]? = nil,
        notifyChange: Bool = true
    ) {
        session.autoOpenGeneration = UUID()
        session.isClosing = true
        session.interruptID = nil
        session.pendingLaunch = nil
        session.pendingRestart = nil
        session.pendingStopExitCode = nil
        session.stopRequestedByUser = true
        session.state = .stopping
        session.failureExecution = nil
        session.failureMessage = nil
        session.failureAt = nil
        let shellID = session.shellID
        // 交互式 Shell（zsh -i / bash -i）默认忽略 SIGINT/SIGTERM，关闭会话首选 SIGHUP 触发正常挂断退出。
        _ = session.engine.signalProcessGroups(SIGHUP, preloadedSnapshot: preloadedSnapshot)
        if notifyChange { objectWillChange.send() }
        scheduler.schedule(after: .seconds(1)) { [weak self, weak session] in
            guard let self, let session, session.shellID == shellID, session.isClosing else { return }
            _ = session.engine.signalProcessGroups(SIGTERM)
            self.scheduler.schedule(after: .seconds(1)) { [weak self, weak session] in
                guard let self, let session, session.shellID == shellID, session.isClosing else { return }
                if session.engine.signalProcessGroups(SIGKILL) { self.finishStopping(session) }
                else { self.failStop(session, message: "仍有进程未退出") }
                self.objectWillChange.send()
            }
        }
    }

    private func finishStopping(_ session: ProjectRunSession) {
        let exitCode = session.pendingStopExitCode ?? 137
        finishStoppingWhenProcessesExit(session, exitCode: exitCode, checksRemaining: 10)
    }

    private func finishStoppingWhenProcessesExit(
        _ session: ProjectRunSession,
        exitCode: Int32,
        checksRemaining: Int
    ) {
        guard session.isClosing, session.state.isStopping else { return }
        if session.engine.signalProcessGroups(0), session.ownedProcessIDs?.isEmpty == true {
            let stoppedByUser = session.stopRequestedByUser
            session.pendingRestart = nil
            session.pendingStopExitCode = nil
            session.stopRequestedByUser = false
            if !stoppedByUser && exitCode != 0 {
                session.failureExecution = session.currentExecution
                session.failureMessage = "命令以状态码 \(exitCode) 退出"
                session.failureAt = Date()
            } else {
                session.failureExecution = nil
                session.failureMessage = nil
                session.failureAt = nil
            }
            session.state = stoppedByUser ? .stopped(exitCode) : .exited(exitCode)
            session.executionIsRunning = false
            session.isClosing = false
            if session.removeAfterClose { sessions.removeValue(forKey: session.id) }
            finishDeletionIfReady()
            refreshPortsIfNeededForLifecycleChange()
            objectWillChange.send()
        } else if checksRemaining > 0 {
            let executionID = session.currentExecution?.id
            scheduler.schedule(after: .milliseconds(100)) { [weak self, weak session] in
                guard let self, let session, session.currentExecution?.id == executionID else { return }
                self.finishStoppingWhenProcessesExit(
                    session,
                    exitCode: exitCode,
                    checksRemaining: checksRemaining - 1
                )
            }
        } else if session.state == .restarting {
            failRestart(session, message: "上一次运行仍有进程未退出")
        } else {
            failStop(session, message: "仍有进程未退出")
        }
    }

    private func failRestartAttempt(
        configuration: ProjectRunConfiguration,
        projectRoot: String?,
        workingDirectory: String?,
        message: String
    ) {
        guard let session = sessions[configuration.id], session.state.canRestart, !session.isClosing else { return }
        failRestart(
            session,
            message: message,
            failureExecution: makeExecution(
                configuration: configuration,
                projectRoot: projectRoot,
                workingDirectory: workingDirectory
            )
        )
    }

    private func failRestart(
        _ session: ProjectRunSession,
        message: String,
        failureExecution: ProjectRunExecution? = nil
    ) {
        session.pendingRestart = nil
        session.failureExecution = failureExecution ?? session.currentExecution
        session.failureMessage = "重启失败：\(message)"
        session.failureAt = Date()
        session.state = .restartFailed(message)
        objectWillChange.send()
    }

    private func failStop(_ session: ProjectRunSession, message: String) {
        session.failureExecution = session.currentExecution
        session.failureMessage = "停止失败：\(message)"
        session.failureAt = Date()
        session.state = .stopFailed(message)
        if session.isClosing { recheckFailedStop(session) }
        finishDeletionIfReady()
        objectWillChange.send()
    }

    private func recheckFailedStop(_ session: ProjectRunSession) {
        let failureAt = session.failureAt
        scheduler.schedule(after: .seconds(1)) { [weak self, weak session] in
            guard let self, let session,
                  self.sessions[session.id] === session,
                  session.failureAt == failureAt,
                  case .stopFailed = session.state else { return }
            if session.engine.signalProcessGroups(0), session.ownedProcessIDs?.isEmpty == true {
                self.finishStopping(session)
                self.objectWillChange.send()
            } else {
                self.recheckFailedStop(session)
            }
        }
    }

    func removeProjects(
        projectIDs: Set<String>
    ) -> ProjectRemovalSummary? {
        let configurationIDs = Set(
            projectsModel.runConfigurations()
                .filter { $0.projectID.map(projectIDs.contains) == true }
                .map(\.id)
        )
        // Keep the in-flight safe-stop lifecycle owned by the deletion operation.
        guard activeDeletion.map({ $0.configurationIDs.isDisjoint(with: configurationIDs) }) ?? true else { return nil }
        guard let summary = projectsModel.remove(projectIDs: projectIDs) else { return nil }
        objectWillChange.send()
        return summary
    }

    func terminateAllForApplicationExit() -> Bool {
        pendingBatchStart = nil
        cancelPendingBatchStartTasks()
        portRefreshTask?.cancel()
        portRefreshTask = nil
        portRefreshPending = false
        isRefreshingListeningPorts = false
        var succeeded = true
        for session in sessions.values where session.state.isLive {
            session.pendingRestart = nil
            session.pendingLaunch = nil
            session.interruptID = nil
            session.isClosing = true
            if !session.engine.signalProcessGroups(SIGKILL) {
                session.state = .stopping
                succeeded = false
            }
        }
        if succeeded { sessions.removeAll() }
        objectWillChange.send()
        return succeeded
    }

    func closeTerminal(configurationID: String) {
        guard let session = sessions[configurationID] else { return }
        if session.state.isLive {
            session.removeAfterClose = true
            beginClosing(session)
        } else {
            sessions.removeValue(forKey: configurationID)
            objectWillChange.send()
        }
    }

    @discardableResult
    func openTerminal(_ configuration: ProjectRunConfiguration) -> ProjectRunActionResult {
        guard activeDeletion?.configurationIDs.contains(configuration.id) != true else { return .rejected("正在删除运行配置") }
        if sessions[configuration.id]?.state.isLive == true { return .started }
        guard isRunConfigurationEnabled(configuration) else { return .rejected("运行配置已禁用") }
        let projectRoot = configuration.associatedProject(in: projectsModel.records)?.path
        do {
            try validateProjectContext(configuration, projectRoot: projectRoot)
            let directory = try ProjectRunWorkingDirectory.resolve(projectRoot: projectRoot, workingDirectory: configuration.workingDirectory)
            let session = sessions[configuration.id] ?? makeSession(for: configuration.id)
            try startShell(session, workingDirectory: directory.path)
            return .started
        } catch {
            return rejectStartAttempt(configuration: configuration, projectRoot: projectRoot, workingDirectory: nil, error: error)
        }
    }

    private func startShell(_ session: ProjectRunSession, workingDirectory: String) throws {
        session.shellID = UUID()
        session.activityID = session.pendingLaunch != nil ? session.currentExecution?.id ?? UUID() : UUID()
        session.isClosing = false
        session.removeAfterClose = false
        session.currentRunOutputBaseline = nil
        session.state = .starting
        try session.engine.startShell(executable: shellProvider.defaultLoginShell(), workingDirectory: workingDirectory)
        session.hasTerminal = true
        let shellID = session.shellID
        guard session.state == .starting else { objectWillChange.send(); return }
        scheduler.schedule(after: .seconds(10)) { [weak self, weak session] in
            guard let self, let session, session.shellID == shellID,
                  session.state == .starting, !session.engine.isShellReady else { return }
            session.pendingLaunch = nil
            session.failureMessage = "尚未收到 Shell 就绪通知，可在终端检查初始化状态"
            session.failureAt = Date()
            session.state = .stopFailed("Shell 尚未就绪")
            self.objectWillChange.send()
        }
        objectWillChange.send()
    }

    func clearTerminal(configurationID: String) {
        guard let session = sessions[configurationID] else { return }
        session.engine.clearTerminal()
        session.currentRunOutputBaseline = ""
    }

    private func availabilityMessage(_ project: ProjectRecord) -> String? {
        switch project.availability {
        case .available: nil
        case .unknown: "正在确认项目是否可用"
        case let .unavailable(reason): "项目不可用，不能执行：\(reason)"
        }
    }

    /// Current environment injection command for the project that owns a
    /// configuration, read from the live project records at freeze time.
    private func projectEnvironmentInjection(for configuration: ProjectRunConfiguration) -> String? {
        configuration.associatedProject(in: projectsModel.records)?.normalizedEnvironmentInjectionCommand
    }

    private func validateProjectContext(
        _ configuration: ProjectRunConfiguration, projectRoot: String?, preservesProjectContextAfterMove: Bool = false
    ) throws {
        guard let current = projectsModel.runConfigurations().first(where: { $0.id == configuration.id }),
              current.workspaceID == configuration.workspaceID,
              current.projectID == configuration.projectID else {
            throw ProjectRunConfigurationError.configurationNotFound
        }
        guard let projectID = current.projectID else {
            guard projectRoot == nil else { throw ProjectRunConfigurationError.projectNotFound }
            return
        }
        guard current.deletedProjectPath == configuration.deletedProjectPath else {
            throw ProjectRunConfigurationError.projectNotFound
        }
        let project = preservesProjectContextAfterMove
            ? projectsModel.records.first { $0.id == projectID }
            : current.associatedProject(in: projectsModel.records)
        guard let project, project.path == projectRoot else {
            throw ProjectRunConfigurationError.projectNotFound
        }
    }

    private func validateStart(_ request: ProjectRunFrozenStartRequest) throws {
        try validateProjectContext(request.configuration, projectRoot: request.projectRoot,
                                   preservesProjectContextAfterMove: request.preservesProjectContextAfterMove)
        guard !request.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !request.command.contains("\0") else { throw ProjectRunConfigurationError.commandRequired }
        guard isRunConfigurationEnabled(request.configuration) else { throw ProjectRunLaunchError.configurationDisabled }
        let directory = try ProjectRunWorkingDirectory.resolve(projectRoot: request.projectRoot,
                                                               workingDirectory: request.configuration.workingDirectory)
        guard directory.path == request.workingDirectory else { throw ProjectRunLaunchError.reviewedWorkingDirectoryChanged }
    }

    private func launch(_ request: ProjectRunFrozenStartRequest) -> ProjectRunActionResult {
        guard activeDeletion?.configurationIDs.contains(request.configuration.id) != true else { return .rejected("正在删除运行配置") }
        do { try validateStart(request) }
        catch { return rejectStartRequest(request, message: error.localizedDescription) }
        guard sessions[request.configuration.id]?.state.canStart != false else {
            return rejectStartRequest(request, message: "终端正忙，请停止或重启当前命令")
        }
        let session = sessions[request.configuration.id] ?? makeSession(for: request.configuration.id)
        session.currentExecution = makeExecution(configuration: request.configuration, projectRoot: request.projectRoot,
                                                 workingDirectory: request.workingDirectory, command: request.command)
        session.activityID = session.currentExecution?.id ?? UUID()
        session.pendingLaunch = request
        do {
            if session.state.isLive {
                // Clear any partially typed command, then wait for a new prompt before dispatch.
                beginInterrupt(session, restarting: true)
            } else {
                try startShell(session, workingDirectory: request.workingDirectory)
            }
            lastLaunchedEvent = ProjectRunLaunchEvent(configurationID: request.configuration.id)
            return .started
        } catch {
            session.pendingLaunch = nil
            session.currentExecution = makeExecution(configuration: request.configuration, projectRoot: request.projectRoot,
                                                     workingDirectory: request.workingDirectory, command: request.command)
            return rejectCurrentExecution(configurationID: request.configuration.id, error: error)
        }
    }

    private func execute(_ request: ProjectRunFrozenStartRequest, in session: ProjectRunSession, execution: ProjectRunExecution? = nil) {
        session.autoOpenGeneration = UUID()
        do {
            guard activeDeletion?.configurationIDs.contains(session.id) != true else { return }
            try validateStart(request)
            session.currentExecution = execution ?? makeExecution(configuration: request.configuration, projectRoot: request.projectRoot,
                                                     workingDirectory: request.workingDirectory, command: request.command)
            if let execution = session.currentExecution { session.activityID = execution.id }
            session.state = .running
            session.executionIsRunning = true
            session.stopRequestedByUser = false
            session.failureExecution = nil
            session.failureMessage = nil
            session.failureAt = nil
            session.lastExitCode = nil
            session.currentRunOutputBaseline = session.engine.recentOutputText()
            let script = ProjectRunCommandScript.compose(
                command: request.command,
                environmentInjection: request.environmentInjection
            )
            try session.engine.execute(command: script, workingDirectory: request.workingDirectory)
            session.lastSuccessfulCommand = request.command
            session.startedAt = Date()
            session.state = .running
            refreshPortsIfNeededForLifecycleChange()
            if request.configuration.autoOpenWeb,
               let address = request.configuration.webURL,
               let executionID = session.currentExecution?.id {
                let generation = session.autoOpenGeneration
                scheduler.schedule(after: .seconds(request.configuration.autoOpenWebDelaySeconds)) { [weak session] in
                    guard let session,
                          session.autoOpenGeneration == generation,
                          session.currentExecution?.id == executionID,
                          session.state == .running,
                          session.executionIsRunning else { return }
                    if let url = projectRunBrowserURL(address) { NSWorkspace.shared.open(url) }
                }
            }
            if request.commandWasDraft,
               let current = projectsModel.runConfigurations().first(where: { $0.id == request.configuration.id }) {
                let draft = commandDrafts[current.id]
                if projectsModel.updateRunConfiguration(current, name: current.name, command: request.command,
                                                        workingDirectory: current.workingDirectory,
                                                        webURL: current.webURL,
                                                        autoOpenWeb: current.autoOpenWeb,
                                                        autoOpenWebDelaySeconds: current.autoOpenWebDelaySeconds),
                   draft == request.command, commandDrafts[current.id] == request.command {
                    commandDrafts.removeValue(forKey: current.id)
                }
            }
        } catch {
            session.autoOpenGeneration = UUID()
            session.executionIsRunning = false
            session.state = session.engine.isShellReady ? .ready : .running
            session.failureExecution = session.currentExecution
            session.failureMessage = error.localizedDescription
            session.failureAt = Date()
        }
        objectWillChange.send()
    }

    private func isRunConfigurationEnabled(_ configuration: ProjectRunConfiguration) -> Bool {
        projectsModel.runConfigurations().first { $0.id == configuration.id }?.isEnabled ?? false
    }

    @discardableResult
    func openWebPage(for configuration: ProjectRunConfiguration) -> Bool {
        guard sessions[configuration.id]?.state == .running,
              let address = configuration.webURL,
              let url = projectRunBrowserURL(address) else { return false }
        return NSWorkspace.shared.open(url)
    }

    func canOpenWebPage(for configuration: ProjectRunConfiguration) -> Bool {
        configuration.webURL?.isEmpty == false && sessions[configuration.id]?.state == .running
    }

    func applyTerminalColorSchemePreference(
        _ preference: TerminalColorSchemePreference,
        appAppearance: AppAppearance
    ) {
        terminalColorSchemePreference = preference
        activeAppAppearance = appAppearance
        let appearanceOverride = appAppearance.nsAppearance
        for session in sessions.values {
            if let terminal = session.terminalView as? AdaptiveProjectRunTerminalView {
                terminal.applyTerminalTheme(
                    preference: preference,
                    appearanceOverride: appearanceOverride,
                    force: true
                )
            }
        }
    }

    func applyTerminalFontSize(_ size: Double) {
        let clamped = TerminalFontSettings.clamped(size)
        terminalFontSize = clamped
        for session in sessions.values {
            if let terminal = session.terminalView as? AdaptiveProjectRunTerminalView {
                terminal.applyTerminalFontSize(clamped)
            }
        }
    }

    private func makeSession(for configurationID: String) -> ProjectRunSession {
        let session = ProjectRunSession(configurationID: configurationID, engine: makeEngine())
        if let terminal = session.terminalView as? AdaptiveProjectRunTerminalView {
            terminal.applyTerminalFontSize(terminalFontSize, force: true)
            terminal.applyTerminalTheme(
                preference: terminalColorSchemePreference,
                appearanceOverride: activeAppAppearance.nsAppearance,
                force: true
            )
        }
        session.onAutoScrollLockStateChange = { [weak self] in
            self?.objectWillChange.send()
        }
        session.engine.onUserInterrupt = { [weak self, weak session] in
            guard let self, let session, session.state.isLive, !session.isClosing else { return }
            session.pendingLaunch = nil
            session.pendingRestart = nil
            self.beginInterrupt(session, restarting: false, sendInput: false)
        }
        session.engine.onShellState = { [weak self, weak session] ready, exitCode in
            guard let self, let session, self.sessions[session.id] === session,
                  session.state.isLive, !session.isClosing else { return }
            if ready {
                if session.executionIsRunning {
                    session.lastExitCode = exitCode
                    if let exitCode, exitCode != 0, !session.stopRequestedByUser {
                        session.failureExecution = session.currentExecution
                        session.failureMessage = "命令以状态码 \(exitCode) 退出"
                        session.failureAt = Date()
                    }
                }
                if session.stopRequestedByUser {
                    session.failureExecution = nil
                    session.failureMessage = nil
                    session.failureAt = nil
                }
                session.executionIsRunning = false
                session.stopRequestedByUser = false
                session.interruptID = nil
                session.state = .ready
                session.activityID = UUID()
                let request = session.pendingRestart ?? session.pendingLaunch
                let execution = session.pendingLaunch != nil ? session.currentExecution : nil
                session.pendingRestart = nil
                session.pendingLaunch = nil
                if let request { self.execute(request, in: session, execution: execution) }
                else { self.refreshPortsIfNeededForLifecycleChange() }
            } else if session.state == .ready {
                session.activityID = UUID()
                session.startedAt = Date()
                session.state = .running
                self.refreshPortsIfNeededForLifecycleChange()
            }
            self.objectWillChange.send()
        }
        session.engine.onExit = { [weak self, weak session] exitCode in
            guard let self, let session, self.sessions[session.id] === session else { return }
            if session.isClosing {
                session.pendingStopExitCode = session.pendingStopExitCode ?? exitCode
                if case .stopFailed = session.state { self.finishStopping(session) }
                else if session.ownedProcessIDs?.isEmpty == true { self.finishStopping(session) }
                self.objectWillChange.send()
                return
            }
            session.interruptID = nil
            session.autoOpenGeneration = UUID()
            session.pendingLaunch = nil
            session.pendingRestart = nil
            if session.executionIsRunning {
                session.lastExitCode = exitCode
                if exitCode != 0, !session.stopRequestedByUser {
                    session.failureExecution = session.currentExecution
                    session.failureMessage = "命令以状态码 \(exitCode ?? -1) 退出"
                    session.failureAt = Date()
                }
            }
            session.pendingStopExitCode = session.executionIsRunning ? exitCode : 0
            session.executionIsRunning = false
            session.isClosing = true
            session.state = .stopping
            _ = session.engine.signalProcessGroups(SIGKILL)
            self.finishStopping(session)
            self.objectWillChange.send()
        }
        sessions[configurationID] = session
        return session
    }

    private func makeExecution(
        configuration: ProjectRunConfiguration,
        projectRoot: String?,
        workingDirectory: String?,
        command: String? = nil
    ) -> ProjectRunExecution {
        ProjectRunExecution(
            configurationID: configuration.id,
            command: command ?? configuration.command,
            projectRoot: projectRoot,
            workingDirectory: workingDirectory
        )
    }

    private func rejectStartAttempt(
        configuration: ProjectRunConfiguration,
        projectRoot: String?,
        workingDirectory: String?,
        error: Error
    ) -> ProjectRunActionResult {
        rejectStartAttempt(
            configuration: configuration,
            projectRoot: projectRoot,
            workingDirectory: workingDirectory,
            message: error.localizedDescription
        )
    }

    private func rejectStartAttempt(
        configuration: ProjectRunConfiguration,
        projectRoot: String?,
        workingDirectory: String?,
        message: String
    ) -> ProjectRunActionResult {
        recordRejectedStart(
            configurationID: configuration.id,
            execution: makeExecution(
                configuration: configuration,
                projectRoot: projectRoot,
                workingDirectory: workingDirectory
            ),
            message: message
        )
    }

    private func rejectStartRequest(
        _ request: ProjectRunFrozenStartRequest,
        message: String
    ) -> ProjectRunActionResult {
        recordRejectedStart(
            configurationID: request.configuration.id,
            execution: makeExecution(
                configuration: request.configuration,
                projectRoot: request.projectRoot,
                workingDirectory: request.workingDirectory,
                command: request.command
            ),
            message: message
        )
    }

    private func recordRejectedStart(
        configurationID: String,
        execution: ProjectRunExecution,
        message: String
    ) -> ProjectRunActionResult {
        guard projectsModel.runConfigurations().contains(where: { $0.id == configurationID }) else { return .rejected(message) }
        let session = sessions[configurationID] ?? makeSession(for: configurationID)
        let isLive = session.state.isLive
        session.failureExecution = execution
        session.failureMessage = message
        session.failureAt = Date()
        if !isLive {
            session.currentExecution = execution
            session.state = .launchFailed(message)
        }
        objectWillChange.send()
        return .rejected(message)
    }

    private func rejectCurrentExecution(
        configurationID: String,
        error: Error
    ) -> ProjectRunActionResult {
        let message = error.localizedDescription
        let session = sessions[configurationID] ?? makeSession(for: configurationID)
        session.failureExecution = session.currentExecution
        session.failureMessage = message
        session.failureAt = Date()
        if let launchError = error as? ProjectRunLaunchError,
           launchError == .previousProcessesStillRunning || launchError == .processCouldNotBeContained {
            session.state = .stopping
        } else {
            session.state = .launchFailed(message)
        }
        objectWillChange.send()
        return .rejected(message)
    }
}
