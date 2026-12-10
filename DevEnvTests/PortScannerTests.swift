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
        private(set) var isShellReady = false

        func startShell(executable _: String, workingDirectory _: String) throws {
            isShellReady = true
            onShellState?(true, nil)
        }

        func execute(command _: String, workingDirectory _: String) throws {
            isShellReady = false
        }

        func interrupt() -> Bool {
            isShellReady = true
            onShellState?(true, 0)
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

    @MainActor
    func testEnvironmentViewModelDoesNotTriggerScanOnInit() {
        let model = EnvironmentViewModel()
        XCTAssertFalse(model.isScanning)
        XCTAssertFalse(model.isBusy)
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

    func testPortAutoRefreshPolicySkipsPollingOnIdlePagesWithoutSnapshot() {
        // Idle on legacy overview / localServices without snapshot -> zero lsof polling.
        XCTAssertFalse(PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: false,
            hasMachineSnapshot: false,
            isLegacyPortOrOverviewPage: true
        ))
        // Idle on runs / settings even with a cached snapshot -> zero lsof polling.
        XCTAssertFalse(PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: false,
            hasMachineSnapshot: true,
            isLegacyPortOrOverviewPage: false
        ))
        // Active run sessions -> poll regardless of page or snapshot.
        XCTAssertTrue(PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: true,
            hasMachineSnapshot: false,
            isLegacyPortOrOverviewPage: false
        ))
        // Legacy overview / localServices with a cached snapshot -> allow legacy dynamic refresh.
        XCTAssertTrue(PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: false,
            hasMachineSnapshot: true,
            isLegacyPortOrOverviewPage: true
        ))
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
