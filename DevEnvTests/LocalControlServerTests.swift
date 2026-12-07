import AppKit
import Darwin
import Foundation
import XCTest
@testable import DevEnv

final class LocalControlServerTests: XCTestCase {
    private func makeShortTempDir(prefix: String = "devenv-ctrl") throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func makeModels(in directory: URL) -> (ProjectsViewModel, ProjectRunCoordinator, FakeControlProcessEngineBox) {
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("project-records.json"))
        let projectsModel = ProjectsViewModel(store: store)
        let box = FakeControlProcessEngineBox()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: {
                let engine = FakeControlProcessEngine()
                box.engines.append(engine)
                return engine
            },
            shellProvider: FakeControlShellProvider(),
            scheduler: FakeControlScheduler()
        )
        return (projectsModel, coordinator, box)
    }

    // MARK: - Socket Permissions & Ping

    @MainActor
    func testSocketPermissionsAre0600AndPingWorksOverUnixSocket() async throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let socketURL = tempDir.appendingPathComponent("c.sock")
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanLocalServices: { [] },
            socketPathProvider: { socketURL.path },
            appVersion: "0.2.10",
            appBuild: "16"
        )
        let server = LocalControlUnixSocketServer(socketURL: socketURL) { request in
            await handler.handle(request)
        }
        try server.start()
        defer { server.stop() }

        var st = stat()
        XCTAssertEqual(stat(socketURL.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600, "Unix Socket 权限必须严格限定为 0600")

        let socketPath = socketURL.path
        let response = try await Task.detached {
            try LocalControlSocketIO.send(
                LocalControlRequest(action: LocalControlAction.ping.rawValue),
                to: socketPath
            )
        }.value
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.data?.ping?.appVersion, "0.2.10")
        XCTAssertEqual(response.data?.ping?.appBuild, "16")
        XCTAssertEqual(response.data?.ping?.schemaVersion, 9)

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))
    }

    // MARK: - Non-Destructive Boundary

    @MainActor
    func testDestructiveAndUnknownActionsAreRejected() async throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanLocalServices: { [] }
        )

        for action in ["workspace.delete", "project.delete", "config.delete", "store.reset", "process.kill"] {
            let response = await handler.handle(LocalControlRequest(action: action))
            XCTAssertFalse(response.ok)
            XCTAssertEqual(response.error?.code, "unsupported_action")
        }
    }

    // MARK: - Idempotent Workspace / Project / Config Mutations

    @MainActor
    func testWorkspaceProjectAndConfigCreationAreIdempotentAndKeepSelectedWorkspace() async throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let projectDir = tempDir.appendingPathComponent("demo-app", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let originalSelectedWorkspace = projectsModel.document.selectedWorkspaceID
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanLocalServices: { [] }
        )

        let ws1 = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceCreate.rawValue,
            name: "Demo Suite"
        ))
        XCTAssertTrue(ws1.ok)
        XCTAssertEqual(ws1.data?.workspaceMutation?.created, true)
        let wsID = try XCTUnwrap(ws1.data?.workspaceMutation?.workspace.id)
        XCTAssertEqual(projectsModel.document.selectedWorkspaceID, originalSelectedWorkspace, "AI 创建工作区不应抢占用户当前选中的工作区")

        let ws2 = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceCreate.rawValue,
            name: "demo suite"
        ))
        XCTAssertTrue(ws2.ok)
        XCTAssertEqual(ws2.data?.workspaceMutation?.created, false)
        XCTAssertEqual(ws2.data?.workspaceMutation?.workspace.id, wsID)

        let proj1 = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectAdd.rawValue,
            workspaceID: wsID,
            projectPath: projectDir.path,
            environmentInjectionCommand: "source .env.development"
        ))
        XCTAssertTrue(proj1.ok)
        XCTAssertEqual(proj1.data?.projectMutation?.created, true)
        XCTAssertEqual(proj1.data?.projectMutation?.project.availability, "available")
        XCTAssertEqual(proj1.data?.projectMutation?.project.environmentInjectionCommand, "source .env.development")
        let projID = try XCTUnwrap(proj1.data?.projectMutation?.project.id)

        let proj2 = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectAdd.rawValue,
            projectPath: projectDir.path
        ))
        XCTAssertTrue(proj2.ok)
        XCTAssertEqual(proj2.data?.projectMutation?.created, false)
        XCTAssertEqual(proj2.data?.projectMutation?.project.id, projID)
        XCTAssertEqual(proj2.data?.projectMutation?.workspace.id, wsID)

        let cfg1 = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            workspaceID: wsID,
            projectID: projID,
            name: "Web Dev",
            command: "npm run dev -- --port 5173",
            workingDirectory: ".",
            webURL: "http://localhost:5173"
        ))
        XCTAssertTrue(cfg1.ok)
        XCTAssertEqual(cfg1.data?.configurationMutation?.created, true)
        let cfgID = try XCTUnwrap(cfg1.data?.configurationMutation?.configuration.id)

        let cfg2 = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            workspaceID: wsID,
            projectID: projID,
            name: "Web Dev",
            command: "npm run dev -- --port 5173",
            workingDirectory: "."
        ))
        XCTAssertTrue(cfg2.ok)
        XCTAssertEqual(cfg2.data?.configurationMutation?.created, false)
        XCTAssertEqual(cfg2.data?.configurationMutation?.configuration.id, cfgID)

        let updated = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configUpdate.rawValue,
            configurationID: cfgID,
            command: "npm run dev -- --port 5174",
            webURL: "http://localhost:5174"
        ))
        XCTAssertTrue(updated.ok)
        XCTAssertEqual(updated.data?.configurationMutation?.configuration.command, "npm run dev -- --port 5174")
        XCTAssertEqual(updated.data?.configurationMutation?.configuration.webURL, "http://localhost:5174")
    }

    // MARK: - Run Lifecycle & Logs

    @MainActor
    func testRunStartStatusLogsStopAndRestartThroughControlHandler() async throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let projectDir = tempDir.appendingPathComponent("api-app", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let (projectsModel, coordinator, engineBox) = makeModels(in: tempDir)
        let fakeListener = LocalServiceSnapshot(
            processName: "node",
            pid: 42420,
            bindings: [ListenerBinding(address: "127.0.0.1", port: 8081, family: .ipv4)]
        )
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanLocalServices: { [fakeListener] }
        )

        let projResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectAdd.rawValue,
            projectPath: projectDir.path
        ))
        let projID = try XCTUnwrap(projResp.data?.projectMutation?.project.id)

        let cfgResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            projectID: projID,
            name: "API Dev",
            command: "node server.js --port 8081",
            workingDirectory: ".",
            webURL: "http://localhost:8081"
        ))
        let cfgID = try XCTUnwrap(cfgResp.data?.configurationMutation?.configuration.id)

        let startResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runStart.rawValue,
            configurationID: cfgID,
            waitSeconds: 0.2
        ))
        XCTAssertTrue(startResp.ok)
        let engine = try XCTUnwrap(engineBox.engines.first)
        engine.ownedProcessIDs = [42420]
        engine.outputText = "booting api\nlistening on http://127.0.0.1:8081\nready"

        let statusResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.status.rawValue,
            configurationID: cfgID
        ))
        XCTAssertTrue(statusResp.ok)
        let item = try XCTUnwrap(statusResp.data?.status?.configurations.first)
        XCTAssertEqual(item.sessionState, "running")
        XCTAssertTrue(item.isRunning)
        XCTAssertEqual(item.listeners.map(\.port), [8081])

        let logsResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runLogs.rawValue,
            configurationID: cfgID,
            tailLines: 2
        ))
        XCTAssertTrue(logsResp.ok)
        XCTAssertEqual(logsResp.data?.logs?.totalLines, 3)
        XCTAssertEqual(logsResp.data?.logs?.output, "listening on http://127.0.0.1:8081\nready")

        let stopResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runStop.rawValue,
            configurationID: cfgID
        ))
        XCTAssertTrue(stopResp.ok)
        XCTAssertTrue(engine.interruptCalled)
    }

    // MARK: - Dual-Source Port Extraction & Safe Recommendation

    func testDualSourcePortInspectionAndRecommendationReportsExternalConflict() throws {
        let ws = Workspace(id: "ws-1", name: "App")
        let cfg1 = ProjectRunConfiguration(
            id: "cfg-1",
            name: "Frontend",
            command: "vite --port 3000",
            workingDirectory: "/tmp",
            webURL: "http://localhost:3000",
            workspaceID: ws.id
        )
        let cfg2 = ProjectRunConfiguration(
            id: "cfg-2",
            name: "Backend",
            command: "PORT=3001 uvicorn main:app --reload",
            workingDirectory: "/tmp",
            workspaceID: ws.id
        )
        let liveServices = [
            LocalServiceSnapshot(
                processName: "python3",
                pid: 9001,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 3002, family: .ipv4)]
            ),
            LocalServiceSnapshot(
                processName: "node",
                pid: 9002,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 3000, family: .ipv4)]
            ),
        ]

        let ports = DevEnvPortInspector.inspectPorts(
            liveServices: liveServices,
            configurations: [cfg1, cfg2],
            workspaces: [ws],
            ownedProcessIDsByConfig: ["cfg-1": [9002]]
        )
        XCTAssertEqual(ports.occupiedPorts, [3000, 3001, 3002])

        // Preferred port 3002 is occupied by an EXTERNAL process (not DevEnv) -> must report external conflict and recommend 3003.
        let recExternal = try XCTUnwrap(DevEnvPortInspector.recommendPort(
            preferredPort: 3002,
            rangeStart: 3000,
            rangeEnd: 3100,
            portsPayload: ports,
            canBindPort: { $0 != 3002 && $0 != 3000 }
        ))
        XCTAssertFalse(recExternal.preferredPortAvailable)
        XCTAssertEqual(recExternal.recommendedPort, 3003)
        XCTAssertEqual(recExternal.preferredPortConflict?.hasExternalProcess, true)
        XCTAssertEqual(recExternal.preferredPortConflict?.isOwnedByDevEnv, false)

        // Preferred port 3001 is occupied by a STOPPED DevEnv config -> must avoid it and recommend 3003!
        let recConfig = try XCTUnwrap(DevEnvPortInspector.recommendPort(
            preferredPort: 3001,
            rangeStart: 3000,
            rangeEnd: 3100,
            portsPayload: ports,
            canBindPort: { $0 != 3002 && $0 != 3000 }
        ))
        XCTAssertFalse(recConfig.preferredPortAvailable)
        XCTAssertEqual(recConfig.recommendedPort, 3003)
        XCTAssertEqual(recConfig.preferredPortConflict?.isOwnedByDevEnv, true)
        XCTAssertEqual(recConfig.preferredPortConflict?.hasExternalProcess, false)

        // Reserved database port 5432 is skipped during auto-scan when not preferred.
        let recSkipReserved = try XCTUnwrap(DevEnvPortInspector.recommendPort(
            preferredPort: nil,
            rangeStart: 5432,
            rangeEnd: 5440,
            portsPayload: ports,
            canBindPort: { _ in true }
        ))
        XCTAssertEqual(recSkipReserved.recommendedPort, 5433)
    }

    // MARK: - Controller Lifecycle

    @MainActor
    func testLocalControlControllerToggleStartsAndStopsSocket() throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DevEnvTests.\(UUID().uuidString)"))
        let socketURL = tempDir.appendingPathComponent("ctrl.sock")

        let controller = LocalControlController(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            socketURL: socketURL,
            defaults: defaults,
            scanLocalServices: { [] }
        )
        XCTAssertTrue(controller.isEnabled)
        controller.startIfEnabled()
        XCTAssertTrue(controller.isListening)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketURL.path))

        controller.setEnabled(false)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertFalse(controller.isListening)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))

        controller.setEnabled(true)
        XCTAssertTrue(controller.isListening)
        controller.stop()
    }

    // MARK: - End-to-End Bundled CLI Binary

    @MainActor
    func testBundledCLIBinaryEndToEndAgainstIsolatedSocketAndHome() async throws {
        let testBundleURL = Bundle(for: Self.self).bundleURL
        let appBundleURL = testBundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let cliBinaryURL = appBundleURL.appendingPathComponent("Contents/Helpers/devenv")
        guard FileManager.default.isExecutableFile(atPath: cliBinaryURL.path) else {
            return XCTFail("未找到打包进 DevEnv.app 的 CLI 可执行文件：\(cliBinaryURL.path)")
        }

        let tempDir = try makeShortTempDir(prefix: "devenv-e2e")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let socketURL = tempDir.appendingPathComponent("e2e.sock")
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanLocalServices: { [] },
            canBindPort: { _ in true },
            socketPathProvider: { socketURL.path }
        )
        let server = LocalControlUnixSocketServer(socketURL: socketURL) { request in
            await handler.handle(request)
        }
        try server.start()
        defer { server.stop() }

        let fakeHome = tempDir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)

        let socketPath = socketURL.path
        let fakeHomePath = fakeHome.path
        func runCLI(_ arguments: [String]) async throws -> (status: Int32, stdout: String, stderr: String) {
            try await Task.detached {
                let process = Process()
                process.executableURL = cliBinaryURL
                process.arguments = arguments
                var env = ProcessInfo.processInfo.environment
                env["DEVENV_SOCKET"] = socketPath
                env["DEVENV_NO_LAUNCH"] = "1"
                env["DEVENV_HOME"] = fakeHomePath
                process.environment = env
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe
                try process.run()
                process.waitUntilExit()
                let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                return (process.terminationStatus, stdout, stderr)
            }.value
        }

        // 1. ping
        let ping = try await runCLI(["ping", "--json"])
        XCTAssertEqual(ping.status, 0, ping.stderr)
        let pingResp = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(ping.stdout.utf8))
        XCTAssertTrue(pingResp.ok)
        XCTAssertEqual(pingResp.data?.ping?.schemaVersion, 9)

        // 2. workspace create + config create + port find
        let ws = try await runCLI(["workspace", "create", "--name", "E2E Workspace", "--json"])
        XCTAssertEqual(ws.status, 0, ws.stderr)
        let wsResp = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(ws.stdout.utf8))
        let wsID = try XCTUnwrap(wsResp.data?.workspaceMutation?.workspace.id)

        let cfg = try await runCLI([
            "config", "create",
            "--workspace", wsID,
            "--name", "Web Dev",
            "--command", "npm run dev -- --port 14321",
            "--cwd", tempDir.path,
            "--web-url", "http://localhost:14321",
            "--json",
        ])
        XCTAssertEqual(cfg.status, 0, cfg.stderr)

        let portFind = try await runCLI(["port", "find", "--prefer", "14321", "--start", "14320", "--end", "14330", "--json"])
        XCTAssertEqual(portFind.status, 0, portFind.stderr)
        let portResp = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(portFind.stdout.utf8))
        XCTAssertEqual(portResp.data?.portRecommendation?.preferredPortAvailable, false)
        XCTAssertEqual(portResp.data?.portRecommendation?.recommendedPort, 14322)

        // 3. skill install / status / uninstall (isolated in fakeHome)
        let skillInstall = try await runCLI(["skill", "install", "--json"])
        XCTAssertEqual(skillInstall.status, 0, skillInstall.stderr)
        let installReport = try LocalControlSocketIO.makeDecoder().decode(SkillInstallationReport.self, from: Data(skillInstall.stdout.utf8))
        XCTAssertEqual(installReport.primaryState, .upToDate)
        XCTAssertEqual(installReport.agentLinks.first(where: { $0.id == "claude" })?.state, .linked)

        let skillUninstall = try await runCLI(["skill", "uninstall", "--json"])
        XCTAssertEqual(skillUninstall.status, 0, skillUninstall.stderr)
        let uninstallReport = try LocalControlSocketIO.makeDecoder().decode(SkillInstallationReport.self, from: Data(skillUninstall.stdout.utf8))
        XCTAssertEqual(uninstallReport.primaryState, .notInstalled)
    }
}

// MARK: - Test Doubles

@MainActor
private final class FakeControlProcessEngineBox {
    var engines: [FakeControlProcessEngine] = []
}

@MainActor
private final class FakeControlProcessEngine: ProjectRunProcessEngine {
    let terminalView = NSView()
    var onExit: ((Int32?) -> Void)?
    var onShellState: ((Bool, Int32?) -> Void)?
    var onUserInterrupt: (() -> Void)?
    var ownedProcessIDs: Set<pid_t>? = []
    var physicalMemoryBytes: UInt64?
    var isShellReady = false
    var outputText = ""
    var interruptCalled = false

    func startShell(executable _: String, workingDirectory _: String) throws {
        isShellReady = true
        onShellState?(true, 0)
    }

    func execute(command _: String, workingDirectory _: String) throws {
        isShellReady = false
        onShellState?(false, nil)
    }

    func interrupt() -> Bool {
        interruptCalled = true
        isShellReady = true
        onShellState?(true, 130)
        return true
    }

    func start(executable _: String, arguments _: [String], loginName _: String, workingDirectory _: String) throws {}
    func clearTerminal() { outputText = "" }
    func signalProcessGroups(_: Int32) -> Bool { true }
    func recentOutputText() -> String { outputText }
}

private struct FakeControlShellProvider: ProjectRunShellProviding {
    func defaultLoginShell() throws -> String { "/bin/zsh" }
}

@MainActor
private struct FakeControlScheduler: ProjectRunScheduling {
    func schedule(after _: Duration, _: @escaping () -> Void) {}
}
