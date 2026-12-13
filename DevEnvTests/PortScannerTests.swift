import AppKit
import Foundation
import XCTest
@testable import DevEnv

final class PortScannerTests: XCTestCase {
    private final class StubPortCommandRunner: PortCommandRunning, @unchecked Sendable {
        struct Invocation: Equatable {
            let executable: String
            let arguments: [String]
            let timeout: TimeInterval
        }

        private let lock = NSLock()
        private let resultProvider: @Sendable (String, [String], TimeInterval) -> PortCommandResult
        private var recordedInvocations: [Invocation] = []

        init(result: PortCommandResult) {
            self.resultProvider = { _, _, _ in result }
        }

        init(provider: @escaping @Sendable (String, [String], TimeInterval) -> PortCommandResult) {
            self.resultProvider = provider
        }

        var invocations: [Invocation] {
            lock.lock()
            defer { lock.unlock() }
            return recordedInvocations
        }

        func run(executable: String, arguments: [String], timeout: TimeInterval) -> PortCommandResult {
            lock.lock()
            recordedInvocations.append(Invocation(executable: executable, arguments: arguments, timeout: timeout))
            lock.unlock()
            return resultProvider(executable, arguments, timeout)
        }
    }

    @MainActor
    private final class PortTestEngine: ProjectRunProcessEngine {
        let terminalView = NSView()
        var onExit: ((Int32?) -> Void)?
        var ownedProcessIDs: Set<pid_t>? = []
        var physicalMemoryBytes: UInt64?
        var onShellState: ((Bool, Int32?) -> Void)?
        var onUserInterrupt: (() -> Void)?
        var interruptCompletesImmediately = true
        private(set) var isShellReady = false

        func startShell(executable _: String, workingDirectory _: String) throws {
            isShellReady = true
            onShellState?(true, nil)
        }

        func execute(command _: String, workingDirectory _: String) throws {
            isShellReady = false
        }

        func interrupt() -> Bool {
            if interruptCompletesImmediately {
                isShellReady = true
                onShellState?(true, 0)
            }
            return true
        }

        func start(executable _: String, arguments _: [String], loginName _: String, workingDirectory _: String) throws {}
        func clearTerminal() {}
        func signalProcessGroups(_ signal: Int32) -> Bool {
            if signal == SIGHUP || signal == SIGTERM || signal == SIGKILL {
                ownedProcessIDs = []
                onExit?(0)
            }
            return true
        }
    }

    private struct StaticShellProvider: ProjectRunShellProviding {
        func defaultLoginShell() throws -> String { "/bin/zsh" }
    }

    @MainActor
    private final class ImmediateScheduler: ProjectRunScheduling {
        func schedule(after _: Duration, _ action: @escaping () -> Void) {}
    }

    private final class ScanSequenceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [Result<[PortListenerProcess], PortScanError>]
        private var callCount = 0
        private var activeCalls = 0
        private var maxConcurrentCalls = 0
        private let onScan: (@Sendable (Int) -> Void)?

        init(
            results: [Result<[PortListenerProcess], PortScanError>],
            onScan: (@Sendable (Int) -> Void)? = nil
        ) {
            self.results = results
            self.onScan = onScan
        }

        func next() -> Result<[PortListenerProcess], PortScanError> {
            lock.lock()
            callCount += 1
            let index = callCount
            activeCalls += 1
            maxConcurrentCalls = max(maxConcurrentCalls, activeCalls)
            let result = results.isEmpty ? .success([]) : results.removeFirst()
            lock.unlock()

            onScan?(index)

            lock.lock()
            activeCalls -= 1
            lock.unlock()
            return result
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return callCount
        }

        var peakConcurrency: Int {
            lock.lock()
            defer { lock.unlock() }
            return maxConcurrentCalls
        }
    }

    func testUsesFixedSystemLsofPathAndArguments() throws {
        let runner = StubPortCommandRunner(result: PortCommandResult(output: "", status: 1, timedOut: false))
        let scanner = PortScanner(runner: runner, timeout: 3.5)

        let processes = try scanner.scan().get()
        XCTAssertTrue(processes.isEmpty)
        XCTAssertEqual(runner.invocations, [
            StubPortCommandRunner.Invocation(
                executable: "/usr/sbin/lsof",
                arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcftn"],
                timeout: 3.5
            ),
        ])
    }

    func testAggregatesDeduplicatesAndSortsTCPListeners() throws {
        let output = """
        p20
        cZed
        f10
        tIPv6
        n[::1]:8080 (LISTEN)
        p10
        cAlpha
        f11
        tIPv6
        n[::1]:3000
        f12
        tIPv4
        n127.0.0.1:3000
        f13
        tIPv4
        n127.0.0.1:3000
        f14
        tIPv4
        n*:4000
        p30
        cBeta
        f15
        tIPv4
        n*:3000
        """
        let runner = StubPortCommandRunner(result: PortCommandResult(output: output, status: 0, timedOut: false))
        let processes = try PortScanner(runner: runner).scan().get()

        XCTAssertEqual(processes.map(\.processName), ["Alpha", "Beta", "Zed"])
        XCTAssertEqual(processes.map(\.pid), [10, 30, 20])
        XCTAssertEqual(processes[0].bindings, [
            ListenerBinding(address: "127.0.0.1", port: 3000, family: .ipv4),
            ListenerBinding(address: "::1", port: 3000, family: .ipv6),
            ListenerBinding(address: "*", port: 4000, family: .ipv4),
        ])
        XCTAssertEqual(processes[1].bindings, [
            ListenerBinding(address: "*", port: 3000, family: .ipv4),
        ])
        XCTAssertEqual(processes[2].bindings, [
            ListenerBinding(address: "::1", port: 8080, family: .ipv6),
        ])
    }

    func testClassifiesLoopbackAndExposedBindings() throws {
        let output = """
        p10
        cServer
        f10
        tIPv4
        n127.0.0.1:3000
        f11
        tIPv4
        n127.0.0.2:3001
        f12
        tIPv6
        n[::1]:3002
        f13
        tIPv4
        n*:3003
        f14
        tIPv4
        n0.0.0.0:3004
        f15
        tIPv4
        n192.168.1.10:3005
        """
        let runner = StubPortCommandRunner(result: PortCommandResult(output: output, status: 0, timedOut: false))
        let processes = try PortScanner(runner: runner).scan().get()

        XCTAssertEqual(processes.count, 1)
        XCTAssertEqual(
            processes[0].bindings.map(\.isLoopback),
            [true, true, true, false, false, false]
        )
    }

    func testStatusOneWithEmptyOutputIsEmptySuccess() throws {
        for output in ["", "   \n\t\n"] {
            let runner = StubPortCommandRunner(result: PortCommandResult(output: output, status: 1, timedOut: false))
            let processes = try PortScanner(runner: runner).scan().get()
            XCTAssertTrue(processes.isEmpty)
        }
    }

    func testTimeoutAndNonZeroExitReturnTypedErrors() {
        let timedOutRunner = StubPortCommandRunner(result: PortCommandResult(output: "", status: 15, timedOut: true))
        let timedOutScanner = PortScanner(runner: timedOutRunner)
        XCTAssertEqual(timedOutScanner.scan(), .failure(.timedOut))
        XCTAssertTrue(timedOutScanner.scanProcesses().isEmpty)

        let errorTextRunner = StubPortCommandRunner(result: PortCommandResult(output: "lsof: error", status: 1, timedOut: false))
        XCTAssertEqual(PortScanner(runner: errorTextRunner).scan(), .failure(.failed(status: 1)))

        let spawnFailRunner = StubPortCommandRunner(result: PortCommandResult(output: "", status: -1, timedOut: false))
        let spawnFailScanner = PortScanner(runner: spawnFailRunner)
        XCTAssertEqual(spawnFailScanner.scan(), .failure(.failed(status: -1)))
        XCTAssertTrue(spawnFailScanner.scanProcesses().isEmpty)
    }

    func testIgnoresMalformedLinesAndResetsFamilyAcrossFileDescriptors() throws {
        let output = """
        pnotanumber
        cIgnored
        f5
        tIPv4
        n127.0.0.1:1234
        p50
        cValid
        f6
        tIPv4
        n127.0.0.1:0
        f7
        tIPv4
        n:8080
        f8
        tIPv4
        n127.0.0.1:8081
        f9
        n127.0.0.1:8082
        f10
        tUNIX
        n/tmp/app.sock
        p51
        f11
        tIPv4
        n127.0.0.1:8083
        p52
        cNoBindings
        """
        let runner = StubPortCommandRunner(result: PortCommandResult(output: output, status: 0, timedOut: false))
        let processes = try PortScanner(runner: runner).scan().get()

        XCTAssertEqual(processes, [
            PortListenerProcess(
                processName: "Valid",
                pid: 50,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 8081, family: .ipv4)]
            ),
        ])
    }

    func testLiveCommandRunnerHandlesLargeOutputOver64KBAndIsolatesStderr() {
        let runner = LivePortCommandRunner()
        let result = runner.run(
            executable: "/bin/sh",
            arguments: ["-c", "echo 'cSTDERR_NOISE' >&2; python3 -c 'print(\"x\" * 140000)'"],
            timeout: 5
        )
        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.status, 0)
        XCTAssertGreaterThanOrEqual(result.output.utf8.count, 140_000)
        XCTAssertFalse(result.output.contains("STDERR_NOISE"))
    }

    func testLiveCommandRunnerTerminatesTimedOutProcessWithinBound() {
        let runner = LivePortCommandRunner()
        let start = Date()
        let result = runner.run(executable: "/bin/sleep", arguments: ["5"], timeout: 0.2)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(elapsed, 2.5)
    }

    func testLocalControlPortsJSONRemainsBackwardCompatibleWithoutAttribution() throws {
        let ws = Workspace(id: "ws-1", name: "Main")
        let cfg = ProjectRunConfiguration(
            id: "cfg-1",
            name: "Web",
            command: "vite --port 5173",
            workingDirectory: "/tmp",
            webURL: "http://localhost:5173",
            workspaceID: ws.id
        )
        let listeners = [
            PortListenerProcess(
                processName: "node",
                pid: 1001,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 5173, family: .ipv4)]
            ),
            PortListenerProcess(
                processName: "python3",
                pid: 2002,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 8000, family: .ipv4)]
            ),
        ]

        let payload = DevEnvPortInspector.inspectPorts(
            liveListeners: listeners,
            configurations: [cfg],
            workspaces: [ws],
            ownedProcessIDsByConfig: ["cfg-1": [1001]]
        )

        let encoded = try LocalControlSocketIO.makeEncoder().encode(payload)
        let decoded = try LocalControlSocketIO.makeDecoder().decode(LocalControlPortsPayload.self, from: encoded)
        XCTAssertEqual(decoded, payload)
        XCTAssertEqual(decoded.occupiedPorts, [5173, 8000])
        XCTAssertEqual(decoded.liveListeners.count, 2)
        XCTAssertEqual(decoded.liveListeners[0].ownedByConfigurationID, "cfg-1")
        XCTAssertEqual(decoded.liveListeners[0].ownedByConfigurationName, "Web")
        XCTAssertNil(decoded.liveListeners[0].attributionName)
        XCTAssertNil(decoded.liveListeners[0].attributionPath)
        XCTAssertNil(decoded.liveListeners[1].ownedByConfigurationID)
        XCTAssertNil(decoded.liveListeners[1].attributionName)
    }

    @MainActor
    func testProjectRunCoordinatorMapsSessionListeningPortsAndFailsClosedWhenOwnershipUncertain() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("devenv-ports-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectRecordStore(fileURL: tempDir.appendingPathComponent("project-records.json"))
        let projectsModel = ProjectsViewModel(store: store)
        let engine = PortTestEngine()
        engine.ownedProcessIDs = [555]

        let sequence = ScanSequenceBox(results: [
            .success([
                PortListenerProcess(
                    processName: "node",
                    pid: 555,
                    bindings: [
                        ListenerBinding(address: "::1", port: 3000, family: .ipv6),
                        ListenerBinding(address: "127.0.0.1", port: 3000, family: .ipv4),
                        ListenerBinding(address: "127.0.0.1", port: 5173, family: .ipv4),
                    ]
                ),
                PortListenerProcess(
                    processName: "other",
                    pid: 999,
                    bindings: [ListenerBinding(address: "127.0.0.1", port: 9000, family: .ipv4)]
                ),
            ]),
            .failure(.timedOut),
            .success([]),
        ])

        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: { engine },
            shellProvider: StaticShellProvider(),
            scheduler: ImmediateScheduler(),
            scanListeningPorts: { sequence.next() },
            autoRefreshPortsOnLifecycleChanges: false
        )

        let config = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Dev Server",
            command: "npm run dev",
            workingDirectory: tempDir.path
        ))
        XCTAssertEqual(coordinator.run(config, projectRoot: nil), .started)
        XCTAssertTrue(coordinator.hasActivePortTrackingSessions)

        // Before any port scan succeeds, listenerBindings must fail closed as nil.
        XCTAssertNil(coordinator.listenerBindings(for: config.id))
        XCTAssertEqual(coordinator.listeningPorts(for: config.id), [])

        coordinator.refreshListeningPorts()
        try await waitUntil { !coordinator.isRefreshingListeningPorts && coordinator.lastPortScanAt != nil }

        XCTAssertEqual(coordinator.listeningPorts(for: config.id), [3000, 5173])
        XCTAssertEqual(coordinator.listenerBindings(for: config.id), [
            ListenerBinding(address: "127.0.0.1", port: 3000, family: .ipv4),
            ListenerBinding(address: "::1", port: 3000, family: .ipv6),
            ListenerBinding(address: "127.0.0.1", port: 5173, family: .ipv4),
        ])
        XCTAssertEqual(coordinator.ownedConfigurationByPID()[555]?.id, config.id)
        XCTAssertNil(coordinator.portScanError)

        // Uncertain ownership must fail closed to nil even when a port snapshot exists.
        engine.ownedProcessIDs = nil
        XCTAssertNil(coordinator.listenerBindings(for: config.id))
        XCTAssertEqual(coordinator.listeningPorts(for: config.id), [])

        // Restoring ownership restores mapped ports; a subsequent scan timeout keeps the last good snapshot.
        engine.ownedProcessIDs = [555]
        coordinator.refreshListeningPorts()
        try await waitUntil { !coordinator.isRefreshingListeningPorts && coordinator.portScanError != nil }
        XCTAssertEqual(coordinator.listeningPorts(for: config.id), [3000, 5173])
        XCTAssertEqual(coordinator.portScanError, PortScanError.timedOut.errorDescription)

        // Next successful scan clears the error and updates listeners.
        coordinator.refreshListeningPorts()
        try await waitUntil { !coordinator.isRefreshingListeningPorts && coordinator.portScanError == nil }
        XCTAssertEqual(coordinator.listeningPorts(for: config.id), [])
        XCTAssertEqual(coordinator.listenerBindings(for: config.id), [])
    }

    @MainActor
    func testProjectRunCoordinatorAutoRefreshesPortsOnLifecycleChangesAndCoalescesForcedRefresh() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("devenv-ports-lifecycle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectRecordStore(fileURL: tempDir.appendingPathComponent("project-records.json"))
        let projectsModel = ProjectsViewModel(store: store)
        let engine = PortTestEngine()
        engine.ownedProcessIDs = [777]

        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)

        let sequence = ScanSequenceBox(
            results: [
                .success([
                    PortListenerProcess(
                        processName: "node",
                        pid: 777,
                        bindings: [ListenerBinding(address: "127.0.0.1", port: 4000, family: .ipv4)]
                    ),
                ]),
                .success([
                    PortListenerProcess(
                        processName: "node",
                        pid: 777,
                        bindings: [ListenerBinding(address: "127.0.0.1", port: 4001, family: .ipv4)]
                    ),
                ]),
                .success([]),
            ],
            onScan: { index in
                if index == 1 {
                    firstStarted.signal()
                    _ = releaseFirst.wait(timeout: .now() + 2)
                }
            }
        )

        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: { engine },
            shellProvider: StaticShellProvider(),
            scheduler: ImmediateScheduler(),
            scanListeningPorts: { sequence.next() },
            autoRefreshPortsOnLifecycleChanges: true
        )

        // Idle coordinator does not scan on init.
        XCTAssertEqual(sequence.count, 0)

        let config = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "API",
            command: "node api.js",
            workingDirectory: tempDir.path
        ))
        // Starting triggers immediate port scan #1.
        XCTAssertEqual(coordinator.run(config, projectRoot: nil), .started)
        try await waitUntil { sequence.count == 1 }
        XCTAssertEqual(firstStarted.wait(timeout: .now() + 1), .success)

        // Overlapping forced refresh while #1 is in flight must coalesce into one follow-up scan without parallel runs.
        coordinator.refreshListeningPorts(force: true)
        coordinator.refreshListeningPorts(force: true)
        releaseFirst.signal()

        try await waitUntil { !coordinator.isRefreshingListeningPorts && sequence.count == 2 }
        XCTAssertEqual(sequence.peakConcurrency, 1)
        XCTAssertEqual(sequence.count, 2)
        XCTAssertEqual(coordinator.listeningPorts(for: config.id), [4001])

        // Stopping triggers an immediate port scan #3.
        coordinator.stop(configurationID: config.id)
        try await waitUntil { !coordinator.isRefreshingListeningPorts && sequence.count == 3 }
        XCTAssertEqual(sequence.count, 3)
        XCTAssertEqual(coordinator.listeningPorts(for: config.id), [])
    }

    func testAppAppearanceMapsAndDefaultsToSystem() throws {
        XCTAssertEqual(AppAppearance.light.nsAppearance?.name, .aqua)
        XCTAssertEqual(AppAppearance.dark.nsAppearance?.name, .darkAqua)
        XCTAssertNil(AppAppearance.system.nsAppearance)

        let suiteName = "AppAppearanceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AppAppearance.load(from: defaults), .system)
        defaults.set("invalid", forKey: AppAppearance.storageKey)
        XCTAssertEqual(AppAppearance.load(from: defaults), .system)
        defaults.set(AppAppearance.dark.rawValue, forKey: AppAppearance.storageKey)
        XCTAssertEqual(AppAppearance.load(from: defaults), .dark)
    }

    @MainActor
    func testAppAppearanceAppliesToNativeAppearanceTarget() {
        let window = NSWindow()

        AppAppearance.dark.apply(to: window)
        XCTAssertEqual(window.appearance?.name, .darkAqua)

        AppAppearance.light.apply(to: window)
        XCTAssertEqual(window.appearance?.name, .aqua)

        AppAppearance.system.apply(to: window)
        XCTAssertNil(window.appearance)
    }

    func testAutoRefreshSettingsDefaultsAndNormalizesIntervals() {
        let defaults = AutoRefreshSettings()
        XCTAssertTrue(defaults.isEnabled)
        XCTAssertEqual(defaults.foregroundSeconds, 10)
        XCTAssertEqual(defaults.backgroundSeconds, 60)
        XCTAssertEqual(defaults.interval(isActive: true), 10)
        XCTAssertEqual(defaults.interval(isActive: false), 60)

        let normalized = AutoRefreshSettings(
            isEnabled: false,
            foregroundSeconds: 900,
            backgroundSeconds: 20
        )
        XCTAssertFalse(normalized.isEnabled)
        XCTAssertEqual(normalized.foregroundSeconds, 300)
        XCTAssertEqual(normalized.backgroundSeconds, 300)

        let upperBackground = AutoRefreshSettings(foregroundSeconds: 5, backgroundSeconds: 5_000)
        XCTAssertEqual(upperBackground.foregroundSeconds, 5)
        XCTAssertEqual(upperBackground.backgroundSeconds, 3_600)
    }

    func testAutoRefreshSettingsPersistAcrossLoads() throws {
        let suiteName = "AutoRefreshSettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AutoRefreshSettings(
            isEnabled: false,
            foregroundSeconds: 25,
            backgroundSeconds: 90
        ).save(to: defaults)

        XCTAssertEqual(
            AutoRefreshSettings.load(from: defaults),
            AutoRefreshSettings(isEnabled: false, foregroundSeconds: 25, backgroundSeconds: 90)
        )
    }

    func testLiveCommandRunnerKillsProcessIgnoringSIGTERMAndHandlesMissingExecutable() {
        let runner = LivePortCommandRunner()

        let missing = runner.run(
            executable: "/nonexistent/devenv-missing-port-scanner-binary",
            arguments: [],
            timeout: 1
        )
        XCTAssertFalse(missing.timedOut)
        XCTAssertEqual(missing.status, -1)
        XCTAssertEqual(missing.output, "")

        let start = Date()
        let sigkillResult = runner.run(
            executable: "/bin/sh",
            arguments: ["-c", "trap '' TERM; exec /bin/sleep 10"],
            timeout: 0.2
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertTrue(sigkillResult.timedOut)
        XCTAssertLessThan(elapsed, 2.5)
    }

    func testParsesProcessNamesWithSpacesAndEscapedCharacters() throws {
        let output = """
        p101
        cMy App Helper
        f5
        tIPv4
        n127.0.0.1:4100
        p102
        cMy\\x20Server
        f6
        tIPv4
        n127.0.0.1:4101
        p103
        c企业微信
        f7
        tIPv6
        n[::1]:4102 (LISTEN)
        """
        let runner = StubPortCommandRunner(result: PortCommandResult(output: output, status: 0, timedOut: false))
        let processes = try PortScanner(runner: runner).scan().get()

        XCTAssertEqual(processes.map(\.pid), [101, 102, 103])
        XCTAssertEqual(processes.map(\.processName), ["My App Helper", "My\\x20Server", "企业微信"])
        XCTAssertEqual(processes.map { $0.bindings.map(\.port) }, [[4100], [4101], [4102]])
    }

    @MainActor
    func testTerminateAllForApplicationExitCancelsInFlightPortRefreshAndAllowsSubsequentRefresh() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("devenv-ports-exit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectRecordStore(fileURL: tempDir.appendingPathComponent("project-records.json"))
        let projectsModel = ProjectsViewModel(store: store)
        let engine = PortTestEngine()
        engine.ownedProcessIDs = [888]

        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)

        let sequence = ScanSequenceBox(
            results: [
                .success([
                    PortListenerProcess(
                        processName: "stale",
                        pid: 888,
                        bindings: [ListenerBinding(address: "127.0.0.1", port: 9999, family: .ipv4)]
                    ),
                ]),
                .success([
                    PortListenerProcess(
                        processName: "fresh",
                        pid: 888,
                        bindings: [ListenerBinding(address: "127.0.0.1", port: 4321, family: .ipv4)]
                    ),
                ]),
            ],
            onScan: { index in
                if index == 1 {
                    firstStarted.signal()
                    _ = releaseFirst.wait(timeout: .now() + 2)
                }
            }
        )

        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: { engine },
            shellProvider: StaticShellProvider(),
            scheduler: ImmediateScheduler(),
            scanListeningPorts: { sequence.next() },
            autoRefreshPortsOnLifecycleChanges: false
        )

        coordinator.refreshListeningPorts(force: true)
        try await waitUntil { sequence.count == 1 }
        XCTAssertEqual(firstStarted.wait(timeout: .now() + 1), .success)
        XCTAssertTrue(coordinator.isRefreshingListeningPorts)

        // Exiting cancels the in-flight port refresh and resets state cleanly.
        XCTAssertTrue(coordinator.terminateAllForApplicationExit())
        XCTAssertFalse(coordinator.isRefreshingListeningPorts)
        XCTAssertNil(coordinator.liveListeners)

        // Release the cancelled first scan; its stale result must NOT overwrite liveListeners.
        releaseFirst.signal()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(coordinator.liveListeners)

        // A subsequent refresh must work cleanly without being stuck or polluted.
        coordinator.refreshListeningPorts()
        try await waitUntil { !coordinator.isRefreshingListeningPorts && sequence.count == 2 }
        XCTAssertEqual(coordinator.liveListeners?.map(\.processName), ["fresh"])
        XCTAssertEqual(coordinator.liveListeners?.first?.bindings.map(\.port), [4321])
    }

    func testPortAutoRefreshPolicyPollsOnlyWithActiveSessionsOrPortOccupancyPage() {
        // Idle on workspace / settings / activeRuns -> zero lsof polling.
        XCTAssertFalse(PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: false,
            isPortOccupancyPageVisible: false
        ))
        // Viewing port occupancy page while idle -> polls ports.
        XCTAssertTrue(PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: false,
            isPortOccupancyPageVisible: true
        ))
        // Active run sessions on any page -> polls ports.
        XCTAssertTrue(PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: true,
            isPortOccupancyPageVisible: false
        ))
        XCTAssertTrue(PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: true,
            isPortOccupancyPageVisible: true
        ))
    }

    func testPortOccupancyProjectionSortsManagedBeforeExternalThenByLowestPortAndGroupsIdenticalBindings() {
        let workspaceA = Workspace(id: "ws-a", name: "后端")
        let workspaceB = Workspace(id: "ws-b", name: "前端")
        let configAPI = ProjectRunConfiguration(
            id: "cfg-api",
            projectID: nil,
            name: "API Server",
            command: "go run .",
            workingDirectory: "/tmp/api",
            workspaceID: workspaceA.id
        )
        let configWeb = ProjectRunConfiguration(
            id: "cfg-web",
            projectID: nil,
            name: "Web Vite",
            command: "pnpm dev",
            workingDirectory: "/tmp/web",
            workspaceID: workspaceB.id
        )

        let listeners = [
            PortListenerProcess(
                processName: "postgres",
                pid: 200,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 5432, family: .ipv4)]
            ),
            PortListenerProcess(
                processName: "nginx",
                pid: 102,
                bindings: [ListenerBinding(address: "*", port: 80, family: .ipv4)]
            ),
            PortListenerProcess(
                processName: "nginx",
                pid: 101,
                bindings: [ListenerBinding(address: "*", port: 80, family: .ipv4)]
            ),
            PortListenerProcess(
                processName: "node",
                pid: 300,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 5173, family: .ipv4)]
            ),
            PortListenerProcess(
                processName: "api-bin",
                pid: 400,
                bindings: [ListenerBinding(address: "0.0.0.0", port: 8080, family: .ipv4)]
            ),
        ]

        let rows = PortOccupancyProjection.rows(
            from: listeners,
            ownedByPID: [300: configWeb, 400: configAPI],
            workspaces: [workspaceA, workspaceB]
        )

        // DevEnv-managed rows always come first (sorted by lowest port: 5173 before 8080),
        // followed by external processes (sorted by lowest port: 80 before 5432).
        XCTAssertEqual(rows.map(\.displayName), ["Web Vite", "API Server", "nginx", "postgres"])
        XCTAssertEqual(rows.map(\.isManaged), [true, true, false, false])
        XCTAssertEqual(rows[0].workspaceName, "前端")
        XCTAssertEqual(rows[1].workspaceName, "后端")
        XCTAssertEqual(rows[2].pids, [101, 102])
        XCTAssertTrue(rows[2].hasExposedBinding)
        XCTAssertFalse(rows[3].hasExposedBinding)
    }

    func testPortOccupancyProjectionFiltersByScopeAndMultiTermSearchQuery() {
        let workspace = Workspace(id: "ws-1", name: "核心服务")
        let config = ProjectRunConfiguration(
            id: "cfg-1",
            projectID: nil,
            name: "Gateway",
            command: "python3 -m uvicorn app:app",
            workingDirectory: "/tmp/gw",
            workspaceID: workspace.id
        )
        let listeners = [
            PortListenerProcess(
                processName: "python3",
                pid: 501,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 8000, family: .ipv4)]
            ),
            PortListenerProcess(
                processName: "redis-server",
                pid: 601,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 6379, family: .ipv4)]
            ),
        ]

        let managedOnly = PortOccupancyProjection.rows(
            from: listeners,
            ownedByPID: [501: config],
            workspaces: [workspace],
            filter: .managed
        )
        XCTAssertEqual(managedOnly.map(\.displayName), ["Gateway"])

        let externalOnly = PortOccupancyProjection.rows(
            from: listeners,
            ownedByPID: [501: config],
            workspaces: [workspace],
            filter: .external
        )
        XCTAssertEqual(externalOnly.map(\.displayName), ["redis-server"])

        let searchedByPortAndWorkspace = PortOccupancyProjection.rows(
            from: listeners,
            ownedByPID: [501: config],
            workspaces: [workspace],
            filter: .all,
            query: "核心 :8000"
        )
        XCTAssertEqual(searchedByPortAndWorkspace.map(\.displayName), ["Gateway"])

        let searchedByPID = PortOccupancyProjection.rows(
            from: listeners,
            ownedByPID: [501: config],
            workspaces: [workspace],
            filter: .all,
            query: "601"
        )
        XCTAssertEqual(searchedByPID.map(\.displayName), ["redis-server"])
    }

    func testExternalProcessBrandReusesExistingRuntimeAssets() {
        XCTAssertEqual(devEnvRuntimeBrandForProcessName("node")?.assetName, "RuntimeNodeLogo")
        XCTAssertEqual(devEnvRuntimeBrandForProcessName("python3.12")?.assetName, "RuntimePythonLogo")
        XCTAssertEqual(devEnvRuntimeBrandForProcessName("java")?.assetName, "RuntimeJavaLogo")
        XCTAssertEqual(devEnvRuntimeBrandForProcessName("ruby")?.assetName, "RuntimeRubyLogo")
        XCTAssertEqual(devEnvRuntimeBrandForProcessName("lua")?.assetName, "RuntimeLuaLogo")
        XCTAssertEqual(devEnvRuntimeBrandForProcessName("go")?.assetName, "RuntimeGoLogo")
        XCTAssertEqual(devEnvRuntimeBrandForProcessName("cargo")?.assetName, "RuntimeRustLogo")
        XCTAssertNil(devEnvRuntimeBrandForProcessName(""))
        XCTAssertNil(devEnvRuntimeBrandForProcessName("   "))
        XCTAssertNil(devEnvRuntimeBrandForProcessName("mongodb"))
        XCTAssertNil(devEnvRuntimeBrandForProcessName("google"))
        XCTAssertNil(devEnvRuntimeBrandForProcessName("rustdesk"))
        XCTAssertNil(devEnvRuntimeBrandForProcessName("nodemcu"))
        XCTAssertNil(devEnvRuntimeBrandForProcessName("postgres"))
        XCTAssertNil(devEnvRuntimeBrandForProcessName("redis-server"))
    }

    @MainActor
    func testOwnedConfigurationByPIDExcludesNonLiveSessionsAndPrioritizesLiveSessionsDeterministically() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("devenv-owned-pid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectRecordStore(fileURL: tempDir.appendingPathComponent("project-records.json"))
        let projectsModel = ProjectsViewModel(store: store)

        let exitedEngine = PortTestEngine()
        exitedEngine.ownedProcessIDs = [7001, 7002]
        let stoppedEngine = PortTestEngine()
        stoppedEngine.interruptCompletesImmediately = false
        stoppedEngine.ownedProcessIDs = [7003]
        let runningEngine = PortTestEngine()
        runningEngine.ownedProcessIDs = [7002, 7004]
        let readyEngine = PortTestEngine()
        readyEngine.ownedProcessIDs = [7004]

        let engines = [exitedEngine, stoppedEngine, runningEngine, readyEngine]
        var engineIndex = 0
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: {
                defer { engineIndex += 1 }
                return engines[engineIndex]
            },
            shellProvider: StaticShellProvider(),
            scheduler: ImmediateScheduler(),
            scanListeningPorts: { .success([]) },
            autoRefreshPortsOnLifecycleChanges: false
        )

        let exitedConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Exited",
            command: "node exited.js",
            workingDirectory: tempDir.path
        ))
        let stoppedConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Stopped",
            command: "node stopped.js",
            workingDirectory: tempDir.path
        ))
        let runningConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Running",
            command: "node running.js",
            workingDirectory: tempDir.path
        ))
        let readyConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Ready",
            command: "node ready.js",
            workingDirectory: tempDir.path
        ))

        // Start & exit exitedConfig while leaving stale ownedProcessIDs behind.
        XCTAssertEqual(coordinator.run(exitedConfig, projectRoot: nil), .started)
        exitedEngine.onExit?(1)
        exitedEngine.ownedProcessIDs = [7001, 7002]
        XCTAssertEqual(coordinator.session(for: exitedConfig.id)?.state, .exited(1))

        // Start & stop stoppedConfig while simulating a stale residual PID on the engine.
        XCTAssertEqual(coordinator.run(stoppedConfig, projectRoot: nil), .started)
        coordinator.stop(configurationID: stoppedConfig.id)
        stoppedEngine.onExit?(0)
        stoppedEngine.ownedProcessIDs = [7003]
        XCTAssertEqual(coordinator.session(for: stoppedConfig.id)?.state, .stopped(0))

        // Start runningConfig (active .running) and open readyConfig (active .ready).
        XCTAssertEqual(coordinator.run(runningConfig, projectRoot: nil), .started)
        coordinator.openTerminal(readyConfig)
        XCTAssertEqual(coordinator.session(for: runningConfig.id)?.state, .running)
        XCTAssertEqual(coordinator.session(for: readyConfig.id)?.state, .ready)

        let owners = coordinator.ownedConfigurationByPID()

        // Stale PIDs from .exited / .stopped sessions must NOT be attributed as DevEnv-managed.
        XCTAssertNil(owners[7001])
        XCTAssertNil(owners[7003])
        // Recycled PID 7002 must map to the live .running session, never overwritten by .exited.
        XCTAssertEqual(owners[7002]?.id, runningConfig.id)
        // Shared PID 7004 between .running and .ready must deterministically prefer .running.
        XCTAssertEqual(owners[7004]?.id, runningConfig.id)
    }

    @MainActor
    func testActiveRunMonitorProjectionIncludesLiveAndFailedSessionsAndSurfacesFailuresFirst() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("devenv-active-monitor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectRecordStore(fileURL: tempDir.appendingPathComponent("project-records.json"))
        let projectsModel = ProjectsViewModel(store: store)
        let runningEngine = PortTestEngine()
        runningEngine.ownedProcessIDs = [901]
        let failingEngine = PortTestEngine()
        var engineIndex = 0

        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: {
                defer { engineIndex += 1 }
                return engineIndex == 0 ? runningEngine : failingEngine
            },
            shellProvider: StaticShellProvider(),
            scheduler: ImmediateScheduler(),
            scanListeningPorts: {
                .success([
                    PortListenerProcess(
                        processName: "node",
                        pid: 901,
                        bindings: [ListenerBinding(address: "127.0.0.1", port: 3000, family: .ipv4)]
                    ),
                ])
            },
            autoRefreshPortsOnLifecycleChanges: false
        )

        let runningConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Web",
            command: "npm run dev",
            workingDirectory: tempDir.path
        ))
        let failedConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Broken",
            command: "exit 1",
            workingDirectory: tempDir.path
        ))
        let idleConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Idle",
            command: "echo idle",
            workingDirectory: tempDir.path
        ))

        XCTAssertEqual(coordinator.run(runningConfig, projectRoot: nil), .started)
        XCTAssertEqual(coordinator.run(failedConfig, projectRoot: nil), .started)
        failingEngine.onExit?(1)

        let items = ActiveRunMonitorProjection.items(
            configurations: [idleConfig, runningConfig, failedConfig],
            sessionForID: { coordinator.session(for: $0) },
            projectForConfig: { _ in nil },
            workspaceNameForID: { _ in "默认" },
            bindingsForConfig: { coordinator.listenerBindings(for: $0) },
            repositoryStateForProject: { _ in .nonGit }
        )

        // Idle config is excluded; failed session appears before live session and in failedItems.
        XCTAssertEqual(items.map(\.configuration.name), ["Broken", "Web"])
        let failedItems = ActiveRunMonitorProjection.failedItems(from: items)
        XCTAssertEqual(failedItems.map(\.configuration.name), ["Broken"])
        XCTAssertNotNil(failedItems.first?.session.failureMessage)
    }

    @MainActor
    func testActiveRunMonitorSummaryAlignsRunningReadyAndFailedCountsWithWorkspaceTreeProjection() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("devenv-summary-align-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectRecordStore(fileURL: tempDir.appendingPathComponent("project-records.json"))
        let projectsModel = ProjectsViewModel(store: store)
        let runningEngine = PortTestEngine()
        let readyEngine = PortTestEngine()
        let failingEngine = PortTestEngine()
        let engines = [runningEngine, readyEngine, failingEngine]
        var engineIndex = 0

        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: {
                defer { engineIndex += 1 }
                return engines[min(engineIndex, engines.count - 1)]
            },
            shellProvider: StaticShellProvider(),
            scheduler: ImmediateScheduler(),
            scanListeningPorts: { .success([]) },
            autoRefreshPortsOnLifecycleChanges: false
        )

        let runningConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Web",
            command: "npm run dev",
            workingDirectory: tempDir.path
        ))
        let readyConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Shell",
            command: "zsh",
            workingDirectory: tempDir.path
        ))
        let failedConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Broken",
            command: "exit 1",
            workingDirectory: tempDir.path
        ))
        let idleConfig = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "Idle",
            command: "echo idle",
            workingDirectory: tempDir.path
        ))

        XCTAssertEqual(coordinator.run(runningConfig, projectRoot: nil), .started)
        XCTAssertEqual(coordinator.openTerminal(readyConfig), .started)
        XCTAssertEqual(coordinator.run(failedConfig, projectRoot: nil), .started)
        failingEngine.onExit?(1)

        let allConfigs = [runningConfig, readyConfig, failedConfig, idleConfig]
        let items = ActiveRunMonitorProjection.items(
            configurations: allConfigs,
            sessionForID: { coordinator.session(for: $0) },
            projectForConfig: { _ in nil },
            workspaceNameForID: { _ in "默认" },
            bindingsForConfig: { coordinator.listenerBindings(for: $0) },
            repositoryStateForProject: { _ in .nonGit }
        )
        let monitorSummary = ActiveRunMonitorProjection.summary(from: items)
        let treeSnapshot = WorkspaceTreeProjection.build(
            workspaces: projectsModel.document.workspaces,
            configurations: allConfigs,
            projectsByID: [:],
            stateForConfig: { coordinator.session(for: $0)?.state ?? .inactive },
            hasFailureForConfig: { coordinator.session(for: $0)?.failureMessage != nil },
            portsForConfig: { _ in [] },
            filter: .all,
            query: ""
        )

        // 空闲 .ready 终端不得被误计入「运行中」，全部运行中顶栏与侧栏口径严格一致（DEC-006）
        XCTAssertEqual(monitorSummary.runningCount, 1)
        XCTAssertEqual(monitorSummary.readyCount, 1)
        XCTAssertEqual(monitorSummary.failedCount, 1)
        XCTAssertEqual(monitorSummary.runningCount, treeSnapshot.totalRunningCount)
        XCTAssertEqual(monitorSummary.readyCount, treeSnapshot.totalReadyCount)
        XCTAssertEqual(monitorSummary.failedCount, treeSnapshot.totalFailedCount)
    }

    // MARK: - Task-PortFormat-007（DEC-019: A）：端口与 PID 无千分位展示及无前导冒号回归单测

    func testPortAndPIDFormattingOmitsGroupingCommasAndLeadingColonWhilePreservingHostPortAddresses() {
        // 1. 纯端口简写：无千分位逗号、无前导冒号
        XCTAssertEqual(formattedPort(80), "80")
        XCTAssertEqual(formattedPort(3062), "3062")
        XCTAssertEqual(formattedPort(UInt16(5173)), "5173")
        XCTAssertEqual(formattedPort(UInt16(65535)), "65535")
        XCTAssertFalse(formattedPort(3062).contains(","))
        XCTAssertFalse(formattedPort(3062).hasPrefix(":"))

        // 2. 多端口列表：无逗号、无前导冒号
        XCTAssertEqual(formattedPortList([3062]), "3062")
        XCTAssertEqual(formattedPortList([3062, 5173, 24678]), "3062 · 5173 · 24678")
        XCTAssertEqual(formattedPortList([UInt16]()), "")

        // 3. 完整监听地址：保留 host:port 冒号且端口无千分位逗号
        XCTAssertEqual(
            listenerBindingText(ListenerBinding(address: "127.0.0.1", port: 3062, family: .ipv4)),
            "127.0.0.1:3062"
        )
        XCTAssertEqual(
            listenerBindingText(ListenerBinding(address: "*", port: 3062, family: .ipv4)),
            "0.0.0.0:3062"
        )
        XCTAssertEqual(
            listenerBindingText(ListenerBinding(address: "*", port: 1883, family: .ipv6)),
            "[::]:1883"
        )
        XCTAssertEqual(
            listenerBindingText(ListenerBinding(address: "::1", port: 5432, family: .ipv6)),
            "[::1]:5432"
        )

        // 4. PID 展示：单进程与多进程均无千分位逗号
        XCTAssertEqual(formattedPID(Int32(1091)), "1091")
        XCTAssertEqual(formattedPID(Int32(29708)), "29708")
        XCTAssertEqual(formattedPIDSummary([]), "")
        XCTAssertEqual(formattedPIDSummary([1091]), "PID 1091")
        XCTAssertEqual(formattedPIDSummary([29708]), "PID 29708")
        XCTAssertEqual(formattedPIDSummary([1091, 29708]), "2 个进程 · PID 1091、29708")
        XCTAssertEqual(formattedOwnedPIDsText([Int32(29708), Int32(1091)]), "PID 1091, 29708")
        XCTAssertEqual(
            formattedOwnedPIDsText([Int32(1001), Int32(2002), Int32(3003), Int32(4004), Int32(5005)]),
            "PID 1001, 2002, 3003, 4004 等 5 个进程"
        )
        XCTAssertEqual(formattedOwnedPIDsText([Int32]()), "")
    }

    func testPortSearchRemainsCompatibleWithBothPlainPortAndLeadingColonQueries() {
        let config = ProjectRunConfiguration(
            id: "cfg-port-search",
            projectID: nil,
            name: "Web Frontend",
            command: "pnpm dev",
            workingDirectory: "/tmp"
        )
        let ports = [3062, 24678]

        XCTAssertTrue(RunSearchMatcher.matches(config, searchText: "3062", projectTitle: "", ports: ports))
        XCTAssertTrue(RunSearchMatcher.matches(config, searchText: ":3062", projectTitle: "", ports: ports))
        XCTAssertTrue(RunSearchMatcher.matches(config, searchText: ":24678", projectTitle: "", ports: ports))
        XCTAssertFalse(RunSearchMatcher.matches(config, searchText: ":9999", projectTitle: "", ports: ports))

        let hint = RunSearchMatcher.hiddenMatchHint(
            for: config,
            searchText: ":24678",
            projectTitle: "",
            ports: ports,
            detailColumnCount: 2
        )
        XCTAssertEqual(hint?.field, .ports)
        XCTAssertEqual(hint?.snippet, "3062 · 24678")
    }

    @MainActor
    private func waitUntil(
        timeoutSeconds: TimeInterval = 3.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for async port refresh condition")
    }
}
