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
        let runDir = tempDir.appendingPathComponent("run", isDirectory: true)
        let socketURL = runDir.appendingPathComponent("c.sock")
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            socketPathProvider: { socketURL.path },
            appVersion: "0.2.10",
            appBuild: "16"
        )
        let server = LocalControlUnixSocketServer(socketURL: socketURL) { request in
            await handler.handle(request)
        }
        try server.start()
        defer { server.stop() }

        var dirStat = stat()
        XCTAssertEqual(lstat(runDir.path, &dirStat), 0)
        XCTAssertEqual(dirStat.st_mode & 0o777, 0o700, "Unix Socket 父目录权限必须严格限定为 0700")

        var st = stat()
        XCTAssertEqual(lstat(socketURL.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600, "Unix Socket 权限必须严格限定为 0600")
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFSOCK)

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
        XCTAssertEqual(response.data?.ping?.schemaVersion, 11)

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))
    }

    @MainActor
    func testSocketStartCleansStaleSocketAndRefusesToDeleteRegularFile() throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Pre-existing regular file at socket path must NOT be deleted.
        let runDir = tempDir.appendingPathComponent("run", isDirectory: true)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let regularFile = runDir.appendingPathComponent("not-a-sock")
        try Data("precious".utf8).write(to: regularFile)

        let serverOverFile = LocalControlUnixSocketServer(socketURL: regularFile) { request in
            .failure(id: request.id, code: "unused", message: "unused")
        }
        XCTAssertThrowsError(try serverOverFile.start()) { error in
            guard case LocalControlTransportError.unsafeSocketPath = error else {
                return XCTFail("期望 unsafeSocketPath，实际为 \(error)")
            }
        }
        XCTAssertEqual(try String(contentsOf: regularFile, encoding: .utf8), "precious")

        // 2. Stale AF_UNIX socket left behind by dead process is safely cleaned and rebound.
        let staleSocketURL = runDir.appendingPathComponent("stale.sock")
        var addr = try LocalControlSocketIO.makeUnixAddress(path: staleSocketURL.path)
        let deadFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(deadFD, 0)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(deadFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        Darwin.close(deadFD) // leaves stale S_IFSOCK on disk

        let server = LocalControlUnixSocketServer(socketURL: staleSocketURL) { request in
            .success(id: request.id, data: LocalControlResponsePayload())
        }
        XCTAssertNoThrow(try server.start())
        server.stop()
    }

    @MainActor
    func testSocketHandlesMalformedJSONOversizedPayloadAndConcurrentBurst() async throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let socketURL = tempDir.appendingPathComponent("run/burst.sock")
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            socketPathProvider: { socketURL.path }
        )
        let server = LocalControlUnixSocketServer(
            socketURL: socketURL,
            maxMessageBytes: 1024,
            maxConcurrentConnections: 16
        ) { request in
            await handler.handle(request)
        }
        try server.start()
        defer { server.stop() }

        let socketPath = socketURL.path

        func sendRawLine(_ raw: String) async throws -> LocalControlResponse {
            try await Task.detached {
                var address = try LocalControlSocketIO.makeUnixAddress(path: socketPath)
                let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
                guard fd >= 0 else { throw LocalControlTransportError.connectionFailed(errno, "socket") }
                defer { Darwin.close(fd) }
                LocalControlSocketIO.configureSocketTimeouts(fd: fd, timeoutSeconds: 5.0)
                let rc = withUnsafePointer(to: &address) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                guard rc == 0 else { throw LocalControlTransportError.connectionFailed(errno, "connect") }
                try LocalControlSocketIO.writeLine(Data(raw.utf8), to: fd)
                let respData = try LocalControlSocketIO.readLine(from: fd, timeoutSeconds: 5.0)
                return try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: respData)
            }.value
        }

        // 1. Malformed JSON
        let malformed = try await sendRawLine("{not valid json")
        XCTAssertFalse(malformed.ok)
        XCTAssertEqual(malformed.error?.code, "invalid_request")

        // 2. Oversized payload (> 1024 bytes)
        let oversized = try await sendRawLine("{\"id\":\"1\",\"action\":\"ping\",\"name\":\"" + String(repeating: "a", count: 1500) + "\"}")
        XCTAssertFalse(oversized.ok)
        XCTAssertEqual(oversized.error?.code, "payload_too_large")

        // 3. Concurrent burst of 12 simultaneous pings (run blocking client calls on GCD so Swift cooperative pool is not starved)
        let results = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    try await withCheckedThrowingContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            do {
                                let resp = try LocalControlSocketIO.send(
                                    LocalControlRequest(action: LocalControlAction.ping.rawValue),
                                    to: socketPath,
                                    timeoutSeconds: 5.0
                                )
                                continuation.resume(returning: resp.ok)
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                }
            }
            var okCount = 0
            for try await ok in group where ok {
                okCount += 1
            }
            return okCount
        }
        XCTAssertEqual(results, 12)
    }

    @MainActor
    func testLargeResponseOver32KBTransfersCompletelyOverUnixSocket() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-big")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (projectsModel, coordinator, engineBox) = makeModels(in: tempDir)
        let socketURL = tempDir.appendingPathComponent("run/big.sock")
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            socketPathProvider: { socketURL.path }
        )
        let server = LocalControlUnixSocketServer(socketURL: socketURL) { request in
            await handler.handle(request)
        }
        try server.start()
        defer { server.stop() }

        let cfgResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "Big Logs Service",
            command: "echo big",
            workingDirectory: tempDir.path
        ))
        let cfgID = try XCTUnwrap(cfgResp.data?.configurationMutation?.configuration.id)
        _ = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runStart.rawValue,
            configurationID: cfgID,
            waitSeconds: 0.2
        ))

        // Build >64KB of multi-line log output (8x macOS AF_UNIX 8KB default SO_SNDBUF).
        let lineCount = 800
        let expectedLines = (1...lineCount).map { idx in
            String(format: "[%04d] payload-%@-end", idx, String(repeating: "x", count: 72))
        }
        let expectedOutput = expectedLines.joined(separator: "\n")
        XCTAssertGreaterThan(expectedOutput.utf8.count, 64 * 1024)
        try XCTUnwrap(engineBox.engines.first).outputText = expectedOutput

        let socketPath = socketURL.path
        let logsResp: LocalControlResponse = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let resp = try LocalControlSocketIO.send(
                        LocalControlRequest(
                            action: LocalControlAction.runLogs.rawValue,
                            configurationID: cfgID,
                            tailLines: lineCount + 10
                        ),
                        to: socketPath,
                        timeoutSeconds: 10.0
                    )
                    continuation.resume(returning: resp)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        XCTAssertTrue(logsResp.ok)
        XCTAssertEqual(logsResp.data?.logs?.totalLines, lineCount)
        XCTAssertEqual(logsResp.data?.logs?.output, expectedOutput)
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
            scanListeningPorts: { [] }
        )

        for action in [
            "workspace.delete",
            "project.delete",
            "config.delete",
            "store.reset",
            "process.kill",
            "config.accounts",
            "config.accounts.create",
            "workspace.accounts.create",
            "workspace.accounts.update",
            "workspace.accounts.delete",
            "account.add",
        ] {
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
            scanListeningPorts: { [] }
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

        // project.setEnvInjection set & clear
        let envSet = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectSetEnvInjection.rawValue,
            projectID: projID,
            environmentInjectionCommand: "export APP_ENV=dev"
        ))
        XCTAssertTrue(envSet.ok)
        XCTAssertEqual(envSet.data?.projectMutation?.project.environmentInjectionCommand, "export APP_ENV=dev")

        let envClear = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectSetEnvInjection.rawValue,
            projectID: projID,
            clearEnvironmentInjection: true
        ))
        XCTAssertTrue(envClear.ok)
        XCTAssertNil(envClear.data?.projectMutation?.project.environmentInjectionCommand)
    }

    @MainActor
    func testSameNameConfigsAcrossDifferentProjectsInSameWorkspaceDoNotCollide() async throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let webDir = tempDir.appendingPathComponent("web", isDirectory: true)
        let apiDir = tempDir.appendingPathComponent("api", isDirectory: true)
        try FileManager.default.createDirectory(at: webDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: apiDir, withIntermediateDirectories: true)

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] }
        )

        let wsResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceCreate.rawValue,
            name: "Monorepo"
        ))
        let wsID = try XCTUnwrap(wsResp.data?.workspaceMutation?.workspace.id)

        let webProjResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectAdd.rawValue,
            workspaceID: wsID,
            projectPath: webDir.path
        ))
        let webProjID = try XCTUnwrap(webProjResp.data?.projectMutation?.project.id)

        let apiProjResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectAdd.rawValue,
            workspaceID: wsID,
            projectPath: apiDir.path
        ))
        let apiProjID = try XCTUnwrap(apiProjResp.data?.projectMutation?.project.id)

        let webCfg = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            workspaceID: wsID,
            projectID: webProjID,
            name: "dev",
            command: "npm run dev -- --port 5173",
            workingDirectory: "."
        ))
        XCTAssertEqual(webCfg.data?.configurationMutation?.created, true)

        let apiCfg = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            workspaceID: wsID,
            projectID: apiProjID,
            name: "dev",
            command: "npm run dev -- --port 8080",
            workingDirectory: "."
        ))
        XCTAssertEqual(apiCfg.data?.configurationMutation?.created, true, "同工作区不同项目创建同名配置不得跨项目误复用")
        XCTAssertNotEqual(
            webCfg.data?.configurationMutation?.configuration.id,
            apiCfg.data?.configurationMutation?.configuration.id
        )

        let webCfgReuse = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            workspaceID: wsID,
            projectID: webProjID,
            name: "dev",
            command: "npm run dev -- --port 5173",
            workingDirectory: "."
        ))
        XCTAssertEqual(webCfgReuse.data?.configurationMutation?.created, false)
        XCTAssertEqual(
            webCfgReuse.data?.configurationMutation?.configuration.id,
            webCfg.data?.configurationMutation?.configuration.id
        )
    }

    // MARK: - Run Lifecycle & Logs

    @MainActor
    func testRunStartStatusLogsStopAndRestartThroughControlHandler() async throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let projectDir = tempDir.appendingPathComponent("api-app", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let (projectsModel, coordinator, engineBox) = makeModels(in: tempDir)
        let fakeListener = PortListenerProcess(
            processName: "node",
            pid: 42420,
            bindings: [ListenerBinding(address: "127.0.0.1", port: 8081, family: .ipv4)]
        )
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [fakeListener] }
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
        XCTAssertEqual(item.webURL, "http://localhost:8081")
        XCTAssertEqual(item.listeners.map(\.port), [8081])

        let listResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.list.rawValue,
            projectPath: projectDir.path
        ))
        XCTAssertTrue(listResp.ok)
        XCTAssertEqual(listResp.data?.status?.configurations.first(where: { $0.id == cfgID })?.webURL, "http://localhost:8081")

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

        // Verify run.restart re-executes the configuration cleanly.
        engine.executeCount = 0
        let restartResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runRestart.rawValue,
            configurationID: cfgID,
            waitSeconds: 0.2
        ))
        XCTAssertTrue(restartResp.ok)
        XCTAssertEqual(restartResp.data?.runAction?.action, "restart")
        XCTAssertGreaterThanOrEqual(engine.executeCount, 1)
    }

    @MainActor
    func testPortRecommendProbeRunsOffMainThreadAndTimeoutHasHeadroom() async throws {
        XCTAssertGreaterThanOrEqual(
            LocalControlConfiguration.defaultClientTimeoutSeconds,
            30.0,
            "客户端超时应大于服务端最大 waitSeconds(15s) 并留有余量"
        )
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, _) = makeModels(in: tempDir)

        final class Flag: @unchecked Sendable {
            let lock = NSLock()
            var sawBackgroundThread = false
        }
        let flag = Flag()
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            canBindPort: { _ in
                flag.lock.lock()
                flag.sawBackgroundThread = !Thread.isMainThread
                flag.lock.unlock()
                return true
            }
        )
        let resp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.portsRecommend.rawValue,
            preferredPort: 14567
        ))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.data?.portRecommendation?.recommendedPort, 14567)
        XCTAssertTrue(flag.sawBackgroundThread, "端口 bind 探测必须在后台线程执行，不得阻塞主线程")
    }

    @MainActor
    func testBackgroundLaunchSuppressesAutoUpdateWindow() async throws {
        let tempDir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let delegate = DevEnvAppDelegate(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            launchedInBackground: true
        )
        XCTAssertTrue(delegate.launchedInBackground)
        await delegate.autoCheckForUpdatesOnLaunch()
        XCTAssertTrue(delegate.suppressedAutoUpdateOnLaunch, "--background 启动必须抑制自动更新弹窗")
    }

    func testBundledSkillMarkdownMatchesControlProtocolFields() throws {
        let testBundleURL = Bundle(for: Self.self).bundleURL
        let appBundleURL = testBundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let skillURL = appBundleURL.appendingPathComponent("Contents/Resources/skills/devenv/SKILL.md")
        let content = try String(contentsOf: skillURL, encoding: .utf8)
        XCTAssertFalse(content.contains("preferredPortConflict.ownedByConfigurationID"))
        XCTAssertTrue(content.contains("preferredPortConflict.hasExternalProcess"))
        XCTAssertTrue(content.contains("liveListeners[].ownedByConfigurationID"))
        XCTAssertTrue(content.contains("recommendedPort"))
        XCTAssertTrue(content.contains("data.status.configurations[].webURL"))
        XCTAssertTrue(content.contains("data.status.workspaces[].accounts"))
        XCTAssertFalse(content.contains("data.status.configurations[].accounts"))
        XCTAssertTrue(content.contains("devenv accounts --workspace"))
        XCTAssertTrue(content.contains("devenv accounts --project"))
        XCTAssertTrue(content.contains("devenv accounts --config"))
        XCTAssertTrue(content.contains("--reveal"))
        XCTAssertTrue(content.contains("credentials_disabled"))
        XCTAssertTrue(content.contains("/Applications/DevEnv.app/Contents/Helpers/devenv"))
    }

    // MARK: - Workspace Accounts Redaction, Explicit Locators, Reveal & Policy Toggle

    @MainActor
    func testControlHandlerRedactsWorkspaceAccountsEnforcesExplicitLocatorsAndToggle() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-acc")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let sharedProjectDir = tempDir.appendingPathComponent("shared-repo", isDirectory: true)
        let uniqueProjectDir = tempDir.appendingPathComponent("juhang-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedProjectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: uniqueProjectDir, withIntermediateDirectories: true)

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let juhangWS = try XCTUnwrap(projectsModel.createWorkspace(name: "巨航", select: false))
        let otherWS = try XCTUnwrap(projectsModel.createWorkspace(name: "其他项目", select: true))

        let uniqueProject = try XCTUnwrap(projectsModel.addProject(path: uniqueProjectDir.path, workspaceID: juhangWS.id))
        _ = try XCTUnwrap(projectsModel.addProject(path: sharedProjectDir.path, workspaceID: juhangWS.id))
        _ = try XCTUnwrap(projectsModel.addProject(path: sharedProjectDir.path, workspaceID: otherWS.id))

        let secretAdminPassword = "SuperSecretAdmin#2026"
        XCTAssertTrue(projectsModel.updateWorkspaceAccounts(juhangWS.id, accounts: [
            WorkspaceAccount(
                id: "acc-user",
                label: "普通用户",
                username: "user@demo.test",
                password: nil,
                note: "免密验证码 000000",
                isDefault: false
            ),
            WorkspaceAccount(
                id: "acc-admin",
                label: "管理员",
                username: "admin@demo.test",
                password: secretAdminPassword,
                loginURL: "http://localhost:5178/admin/login",
                note: "租户码 dev",
                isDefault: true
            ),
        ]))

        let config = try XCTUnwrap(projectsModel.createRunConfiguration(
            projectID: uniqueProject.id,
            workspaceID: juhangWS.id,
            name: "SaaS Web",
            command: "npm run dev -- --port 5178",
            workingDirectory: uniqueProjectDir.path,
            webURL: "http://localhost:5178"
        ))
        let otherConfig = try XCTUnwrap(projectsModel.createRunConfiguration(
            workspaceID: otherWS.id,
            name: "Other Web",
            command: "npm run dev -- --port 5179",
            workingDirectory: ""
        ))

        var allowCredentials = true
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            allowAccountCredentialsProvider: { allowCredentials }
        )

        // 1. status returns sanitized summaries on workspaces[] (NOT configurations[]) and MUST NEVER contain plaintext password.
        let statusResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.status.rawValue,
            workspaceID: juhangWS.id
        ))
        XCTAssertTrue(statusResp.ok)
        let statusData = try LocalControlSocketIO.makeEncoder().encode(statusResp)
        let statusJSON = String(data: statusData, encoding: .utf8) ?? ""
        XCTAssertFalse(statusJSON.contains(secretAdminPassword), "status 响应绝不可包含明文密码")
        let statusObj = try XCTUnwrap(JSONSerialization.jsonObject(with: statusData) as? [String: Any])
        let statusConfigsJSON = try XCTUnwrap(((statusObj["data"] as? [String: Any])?["status"] as? [String: Any])?["configurations"] as? [[String: Any]])
        XCTAssertTrue(statusConfigsJSON.allSatisfy { $0["accounts"] == nil }, "configurations[] 不得再包含 accounts 字段")

        let statusAccounts = try XCTUnwrap(statusResp.data?.status?.workspaces.first?.accounts)
        XCTAssertEqual(statusAccounts.count, 2)
        XCTAssertEqual(statusAccounts[0].hasPassword, false)
        XCTAssertEqual(statusAccounts[1].hasPassword, true)
        XCTAssertEqual(statusAccounts[1].isDefault, true)

        // 2. Missing explicit locator MUST fail closed (never implicitly read selected workspace).
        let missingLocator = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            revealCredentials: true
        ))
        XCTAssertFalse(missingLocator.ok)
        XCTAssertEqual(missingLocator.error?.code, "invalid_argument")

        // 2b. Blank/whitespace locators MUST fail closed.
        for blankRequest in [
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, workspaceID: "   "),
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, workspaceName: ""),
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, projectPath: " \t "),
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, configurationID: "  "),
        ] {
            let resp = await handler.handle(blankRequest)
            XCTAssertFalse(resp.ok)
            XCTAssertEqual(resp.error?.code, "invalid_argument")
        }

        // 2c. Conflicting locators (workspaceID vs configurationID in another workspace) MUST fail closed.
        let conflictResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            workspaceID: juhangWS.id,
            configurationID: otherConfig.id,
            revealCredentials: true
        ))
        XCTAssertFalse(conflictResp.ok)
        XCTAssertEqual(conflictResp.error?.code, "invalid_argument")

        // 2d. Project path shared across multiple workspaces MUST fail closed with ambiguous_workspace, unless disambiguated.
        let ambiguousResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            projectPath: sharedProjectDir.path,
            revealCredentials: true
        ))
        XCTAssertFalse(ambiguousResp.ok)
        XCTAssertEqual(ambiguousResp.error?.code, "ambiguous_workspace")
        let ambiguousJSON = String(data: try LocalControlSocketIO.makeEncoder().encode(ambiguousResp), encoding: .utf8) ?? ""
        XCTAssertFalse(ambiguousJSON.contains(secretAdminPassword))

        let disambiguatedResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            workspaceID: juhangWS.id,
            projectPath: sharedProjectDir.path
        ))
        XCTAssertTrue(disambiguatedResp.ok)
        XCTAssertEqual(disambiguatedResp.data?.accounts?.workspaceID, juhangWS.id)

        // 3. workspace.accounts via --config and --project without revealCredentials returns masked items.
        for req in [
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, configurationID: config.id),
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, projectPath: uniqueProjectDir.path),
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, workspaceName: "巨航"),
        ] {
            let maskedResp = await handler.handle(req)
            XCTAssertTrue(maskedResp.ok)
            let maskedPayload = try XCTUnwrap(maskedResp.data?.accounts)
            XCTAssertEqual(maskedPayload.workspaceID, juhangWS.id)
            XCTAssertEqual(maskedPayload.workspaceName, "巨航")
            XCTAssertFalse(maskedPayload.revealed)
            XCTAssertEqual(maskedPayload.defaultAccountID, "acc-admin")
            XCTAssertNil(maskedPayload.accounts.first(where: { $0.id == "acc-admin" })?.password)
            XCTAssertEqual(maskedPayload.accounts.first(where: { $0.id == "acc-admin" })?.hasPassword, true)
        }

        // 4. workspace.accounts with revealCredentials == true returns plaintext password & supports filtering.
        let revealedResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            configurationID: config.id,
            accountQuery: "管理员",
            revealCredentials: true
        ))
        XCTAssertTrue(revealedResp.ok)
        let revealedPayload = try XCTUnwrap(revealedResp.data?.accounts)
        XCTAssertTrue(revealedPayload.revealed)
        XCTAssertEqual(revealedPayload.accounts.count, 1)
        XCTAssertEqual(revealedPayload.accounts.first?.id, "acc-admin")
        XCTAssertEqual(revealedPayload.accounts.first?.password, secretAdminPassword)

        // Empty or whitespace-only accountQuery MUST fail closed with invalid_argument (never leak all accounts).
        for emptyQuery in ["", "   ", "\t\n"] {
            let blankResp = await handler.handle(LocalControlRequest(
                action: LocalControlAction.workspaceAccounts.rawValue,
                workspaceID: juhangWS.id,
                accountQuery: emptyQuery,
                revealCredentials: true
            ))
            XCTAssertFalse(blankResp.ok)
            XCTAssertEqual(blankResp.error?.code, "invalid_argument")
            XCTAssertNil(blankResp.data)
            let blankJSON = String(data: try LocalControlSocketIO.makeEncoder().encode(blankResp), encoding: .utf8) ?? ""
            XCTAssertFalse(blankJSON.contains(secretAdminPassword), "空白 accountQuery 绝不可泄露任何明文密码")
        }

        // Unknown accountQuery returns account_not_found.
        let missingResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            workspaceID: juhangWS.id,
            accountQuery: "nonexistent"
        ))
        XCTAssertFalse(missingResp.ok)
        XCTAssertEqual(missingResp.error?.code, "account_not_found")

        // 5. Turning off allowAccountCredentials blocks revealCredentials == true while allowing masked queries.
        allowCredentials = false
        let deniedResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            workspaceID: juhangWS.id,
            revealCredentials: true
        ))
        XCTAssertFalse(deniedResp.ok)
        XCTAssertEqual(deniedResp.error?.code, "credentials_disabled")
        let deniedJSON = String(data: try LocalControlSocketIO.makeEncoder().encode(deniedResp), encoding: .utf8) ?? ""
        XCTAssertFalse(deniedJSON.contains(secretAdminPassword))

        let maskedWhileDisabled = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            workspaceID: juhangWS.id,
            revealCredentials: false
        ))
        XCTAssertTrue(maskedWhileDisabled.ok)
        XCTAssertEqual(maskedWhileDisabled.data?.accounts?.accounts.count, 2)
        XCTAssertNil(maskedWhileDisabled.data?.accounts?.accounts[1].password)
    }

    @MainActor
    func testWorkspaceAccountsFailsClosedOnDuplicateWorkspaceNamesAndDisambiguatesWithConfig() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-dupws")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, _) = makeModels(in: tempDir)

        let ws1 = try XCTUnwrap(projectsModel.createWorkspace(name: "同名工作区", select: true))
        let ws2 = try XCTUnwrap(projectsModel.createWorkspace(name: "同名工作区", select: false))
        let secret1 = "DupWorkspaceSecret#1"
        let secret2 = "DupWorkspaceSecret#2"
        XCTAssertTrue(projectsModel.updateWorkspaceAccounts(ws1.id, accounts: [
            WorkspaceAccount(id: "acc-ws1", label: "一区管理", username: "ws1@test.local", password: secret1, isDefault: true),
        ]))
        XCTAssertTrue(projectsModel.updateWorkspaceAccounts(ws2.id, accounts: [
            WorkspaceAccount(id: "acc-ws2", label: "二区管理", username: "ws2@test.local", password: secret2, isDefault: true),
        ]))
        let cfg2 = try XCTUnwrap(projectsModel.createRunConfiguration(
            workspaceID: ws2.id,
            name: "WS2 Backend",
            command: "npm run dev",
            workingDirectory: tempDir.path
        ))

        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            allowAccountCredentialsProvider: { true }
        )

        // Passing duplicate workspace name via --workspace or --workspace-name MUST fail closed without leaking passwords.
        for ambiguousReq in [
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, workspaceID: "同名工作区", revealCredentials: true),
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, workspaceName: "同名工作区", revealCredentials: true),
        ] {
            let resp = await handler.handle(ambiguousReq)
            XCTAssertFalse(resp.ok)
            XCTAssertEqual(resp.error?.code, "ambiguous_workspace")
            let raw = String(data: try LocalControlSocketIO.makeEncoder().encode(resp), encoding: .utf8) ?? ""
            XCTAssertFalse(raw.contains(secret1))
            XCTAssertFalse(raw.contains(secret2))
        }

        // Combining duplicate workspace name with --config belonging to ws2 MUST disambiguate cleanly.
        for disambiguatedReq in [
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, workspaceID: "同名工作区", configurationID: cfg2.id, revealCredentials: true),
            LocalControlRequest(action: LocalControlAction.workspaceAccounts.rawValue, workspaceName: "同名工作区", configurationID: cfg2.id, revealCredentials: true),
        ] {
            let resp = await handler.handle(disambiguatedReq)
            XCTAssertTrue(resp.ok)
            let payload = try XCTUnwrap(resp.data?.accounts)
            XCTAssertEqual(payload.workspaceID, ws2.id)
            XCTAssertEqual(payload.accounts.count, 1)
            XCTAssertEqual(payload.accounts.first?.password, secret2)
            let raw = String(data: try LocalControlSocketIO.makeEncoder().encode(resp), encoding: .utf8) ?? ""
            XCTAssertFalse(raw.contains(secret1))
        }
    }

    @MainActor
    func testWorkspaceAccountsProjectPathCanonicalizesSymlinksAndDetectsCrossWorkspaceConfigAmbiguity() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-sym")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let realDir = tempDir.appendingPathComponent("real-app", isDirectory: true)
        let symlinkDir = tempDir.appendingPathComponent("link-app", isDirectory: false)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: realDir)

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let wsConfigOnly = try XCTUnwrap(projectsModel.createWorkspace(name: "独立配置工作区", select: false))
        let secretA = "SymlinkConfigSecret#A"
        XCTAssertTrue(projectsModel.updateWorkspaceAccounts(wsConfigOnly.id, accounts: [
            WorkspaceAccount(id: "acc-a", label: "A", username: "a@local.test", password: secretA, isDefault: true),
        ]))
        _ = try XCTUnwrap(projectsModel.createRunConfiguration(
            workspaceID: wsConfigOnly.id,
            name: "Standalone via Symlink",
            command: "npm run dev",
            workingDirectory: symlinkDir.path
        ))

        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            allowAccountCredentialsProvider: { true }
        )

        // 1. Standalone config whose workingDirectory is a symlink MUST match --project using the real path.
        let matchedViaReal = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            projectPath: realDir.path,
            revealCredentials: true
        ))
        XCTAssertTrue(matchedViaReal.ok)
        XCTAssertEqual(matchedViaReal.data?.accounts?.workspaceID, wsConfigOnly.id)
        XCTAssertEqual(matchedViaReal.data?.accounts?.accounts.first?.password, secretA)

        // 2. Adding a ProjectRecord for the same path in workspace B MUST make --project ambiguous (fail-closed).
        let wsProject = try XCTUnwrap(projectsModel.createWorkspace(name: "项目记录工作区", select: false))
        let secretB = "ProjectRecordSecret#B"
        XCTAssertTrue(projectsModel.updateWorkspaceAccounts(wsProject.id, accounts: [
            WorkspaceAccount(id: "acc-b", label: "B", username: "b@local.test", password: secretB, isDefault: true),
        ]))
        _ = try XCTUnwrap(projectsModel.addProject(path: realDir.path, workspaceID: wsProject.id))

        let ambiguousResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            projectPath: realDir.path,
            revealCredentials: true
        ))
        XCTAssertFalse(ambiguousResp.ok)
        XCTAssertEqual(ambiguousResp.error?.code, "ambiguous_workspace")
        let ambiguousRaw = String(data: try LocalControlSocketIO.makeEncoder().encode(ambiguousResp), encoding: .utf8) ?? ""
        XCTAssertFalse(ambiguousRaw.contains(secretA))
        XCTAssertFalse(ambiguousRaw.contains(secretB))

        // Disambiguating with explicit workspaceID succeeds for workspace B.
        let disambiguated = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceAccounts.rawValue,
            workspaceID: wsProject.id,
            projectPath: realDir.path,
            revealCredentials: true
        ))
        XCTAssertTrue(disambiguated.ok)
        XCTAssertEqual(disambiguated.data?.accounts?.workspaceID, wsProject.id)
        XCTAssertEqual(disambiguated.data?.accounts?.accounts.first?.password, secretB)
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
        let liveListeners = [
            PortListenerProcess(
                processName: "python3",
                pid: 9001,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 3002, family: .ipv4)]
            ),
            PortListenerProcess(
                processName: "node",
                pid: 9002,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 3000, family: .ipv4)]
            ),
        ]

        let ports = DevEnvPortInspector.inspectPorts(
            liveListeners: liveListeners,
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
            scanListeningPorts: { [] }
        )
        XCTAssertTrue(controller.isEnabled)
        XCTAssertTrue(controller.allowAccountCredentials, "允许 AI 读取账号凭证开关应默认开启")
        controller.startIfEnabled()
        XCTAssertTrue(controller.isListening)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketURL.path))

        controller.setAllowAccountCredentials(false)
        XCTAssertFalse(controller.allowAccountCredentials)
        XCTAssertEqual(
            defaults.object(forKey: LocalControlConfiguration.allowAccountCredentialsDefaultsKey) as? Bool,
            false
        )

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
            scanListeningPorts: { [] },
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
        XCTAssertEqual(pingResp.data?.ping?.schemaVersion, 11)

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
        let cfgResp = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(cfg.stdout.utf8))
        let webCfgID = try XCTUnwrap(cfgResp.data?.configurationMutation?.configuration.id)
        XCTAssertEqual(cfgResp.data?.configurationMutation?.configuration.webURL, "http://localhost:14321")

        let workerCfg = try await runCLI([
            "config", "create",
            "--workspace", wsID,
            "--name", "Background Worker",
            "--command", "node worker.js",
            "--cwd", tempDir.path,
            "--json",
        ])
        XCTAssertEqual(workerCfg.status, 0, workerCfg.stderr)
        let workerCfgResp = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(workerCfg.stdout.utf8))
        let workerCfgID = try XCTUnwrap(workerCfgResp.data?.configurationMutation?.configuration.id)
        XCTAssertNil(workerCfgResp.data?.configurationMutation?.configuration.webURL)

        // 2b. Verify status/list JSON returns webURL (and omits it when absent, without adding resolvedWebURL)
        let statusJSON = try await runCLI(["status", "--workspace", wsID, "--json"])
        XCTAssertEqual(statusJSON.status, 0, statusJSON.stderr)
        let statusResp = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(statusJSON.stdout.utf8))
        let statusConfigs = try XCTUnwrap(statusResp.data?.status?.configurations)
        XCTAssertEqual(statusConfigs.first(where: { $0.id == webCfgID })?.webURL, "http://localhost:14321")
        XCTAssertNil(statusConfigs.first(where: { $0.id == workerCfgID })?.webURL)
        let statusRootObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(statusJSON.stdout.utf8)) as? [String: Any])
        let statusDataObj = try XCTUnwrap(statusRootObj["data"] as? [String: Any])
        let statusPayloadObj = try XCTUnwrap(statusDataObj["status"] as? [String: Any])
        let rawConfigs = try XCTUnwrap(statusPayloadObj["configurations"] as? [[String: Any]])
        let rawWebCfg = try XCTUnwrap(rawConfigs.first(where: { ($0["id"] as? String) == webCfgID }))
        let rawWorkerCfg = try XCTUnwrap(rawConfigs.first(where: { ($0["id"] as? String) == workerCfgID }))
        XCTAssertEqual(rawWebCfg["webURL"] as? String, "http://localhost:14321")
        XCTAssertNil(rawWebCfg["resolvedWebURL"])
        XCTAssertFalse(rawWorkerCfg.keys.contains("webURL"), "未配置关联网页时 JSON 应省略 webURL 键")

        let listJSON = try await runCLI(["list", "--workspace", wsID, "--json"])
        XCTAssertEqual(listJSON.status, 0, listJSON.stderr)
        let listResp = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(listJSON.stdout.utf8))
        let listConfigs = try XCTUnwrap(listResp.data?.status?.configurations)
        XCTAssertEqual(listConfigs.first(where: { $0.id == webCfgID })?.webURL, "http://localhost:14321")
        XCTAssertNil(listConfigs.first(where: { $0.id == workerCfgID })?.webURL)

        // 2c. Verify plain-text status/list/start/restart/stop/config output shows webURL only when present
        let createWebReuseText = try await runCLI([
            "config", "create",
            "--workspace", wsID,
            "--name", "Web Dev",
            "--command", "npm run dev -- --port 14321",
            "--cwd", tempDir.path,
            "--web-url", "http://localhost:14321",
        ])
        XCTAssertEqual(createWebReuseText.status, 0, createWebReuseText.stderr)
        XCTAssertTrue(createWebReuseText.stdout.contains("| 网页: http://localhost:14321"), "config create 纯文本应展示关联网页：\(createWebReuseText.stdout)")

        let createWorkerReuseText = try await runCLI([
            "config", "create",
            "--workspace", wsID,
            "--name", "Background Worker",
            "--command", "node worker.js",
            "--cwd", tempDir.path,
        ])
        XCTAssertEqual(createWorkerReuseText.status, 0, createWorkerReuseText.stderr)
        XCTAssertFalse(createWorkerReuseText.stdout.contains("网页:"), "未配置 webURL 时 config create 纯文本不得输出冗余字段：\(createWorkerReuseText.stdout)")
        let statusText = try await runCLI(["status", "--workspace", wsID])
        XCTAssertEqual(statusText.status, 0, statusText.stderr)
        let statusLines = statusText.stdout.components(separatedBy: "\n")
        let webStatusLine = try XCTUnwrap(statusLines.first(where: { $0.contains(webCfgID) }))
        let workerStatusLine = try XCTUnwrap(statusLines.first(where: { $0.contains(workerCfgID) }))
        XCTAssertTrue(webStatusLine.contains("| 网页: http://localhost:14321"), "status 纯文本应展示关联网页：\(webStatusLine)")
        XCTAssertFalse(workerStatusLine.contains("网页:"), "未配置 webURL 时 status 纯文本不得输出冗余字段：\(workerStatusLine)")

        let listText = try await runCLI(["list", "--workspace", wsID])
        XCTAssertEqual(listText.status, 0, listText.stderr)
        let listLines = listText.stdout.components(separatedBy: "\n")
        let webListLine = try XCTUnwrap(listLines.first(where: { $0.contains(webCfgID) }))
        let workerListLine = try XCTUnwrap(listLines.first(where: { $0.contains(workerCfgID) }))
        XCTAssertTrue(webListLine.contains("| 网页: http://localhost:14321"), "list 纯文本应展示关联网页：\(webListLine)")
        XCTAssertFalse(workerListLine.contains("网页:"), "未配置 webURL 时 list 纯文本不得输出冗余字段：\(workerListLine)")

        let startWebText = try await runCLI(["start", webCfgID, "--wait", "0.2"])
        XCTAssertEqual(startWebText.status, 0, startWebText.stderr)
        XCTAssertTrue(startWebText.stdout.contains("| 网页: http://localhost:14321"), "start 纯文本应展示关联网页：\(startWebText.stdout)")

        let restartWebText = try await runCLI(["restart", webCfgID, "--wait", "0.2"])
        XCTAssertEqual(restartWebText.status, 0, restartWebText.stderr)
        XCTAssertTrue(restartWebText.stdout.contains("| 网页: http://localhost:14321"), "restart 纯文本应展示关联网页：\(restartWebText.stdout)")

        let stopWebText = try await runCLI(["stop", webCfgID])
        XCTAssertEqual(stopWebText.status, 0, stopWebText.stderr)
        XCTAssertTrue(stopWebText.stdout.contains("| 网页: http://localhost:14321"), "stop 纯文本应展示关联网页：\(stopWebText.stdout)")

        let startWorkerText = try await runCLI(["start", workerCfgID, "--wait", "0.2"])
        XCTAssertEqual(startWorkerText.status, 0, startWorkerText.stderr)
        XCTAssertFalse(startWorkerText.stdout.contains("网页:"), "未配置 webURL 时 start 纯文本不得输出冗余字段：\(startWorkerText.stdout)")
        _ = try await runCLI(["stop", workerCfgID])

        let updateWebText = try await runCLI(["config", "update", "--id", webCfgID, "--web-url", "http://localhost:14321"])
        XCTAssertEqual(updateWebText.status, 0, updateWebText.stderr)
        XCTAssertTrue(updateWebText.stdout.contains("| 网页: http://localhost:14321"), "config update 纯文本应展示关联网页：\(updateWebText.stdout)")

        let updateWorkerText = try await runCLI(["config", "update", "--id", workerCfgID, "--name", "Background Worker"])
        XCTAssertEqual(updateWorkerText.status, 0, updateWorkerText.stderr)
        XCTAssertFalse(updateWorkerText.stdout.contains("网页:"), "未配置 webURL 时 config update 纯文本不得输出冗余字段：\(updateWorkerText.stdout)")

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

        // 4. Bare-name invocation through a PATH symlink (REV-001 regression)
        let pathBinDir = tempDir.appendingPathComponent("path-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: pathBinDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: pathBinDir.appendingPathComponent("devenv").path,
            withDestinationPath: cliBinaryURL.path
        )

        func runBareCLI(_ arguments: [String]) async throws -> (status: Int32, stdout: String, stderr: String) {
            try await Task.detached {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = ["devenv"] + arguments
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = "\(pathBinDir.path):/usr/bin:/bin"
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

        let bareVersion = try await runBareCLI(["--version", "--json"])
        XCTAssertEqual(bareVersion.status, 0, bareVersion.stderr)
        XCTAssertFalse(bareVersion.stdout.contains("\"0.0.0\""), "通过 PATH 裸名调用必须正确解析 .app 版本：\(bareVersion.stdout)")

        let bareStatus = try await runBareCLI(["skill", "status", "--json"])
        XCTAssertEqual(bareStatus.status, 0, bareStatus.stderr)
        let bareStatusReport = try LocalControlSocketIO.makeDecoder().decode(SkillInstallationReport.self, from: Data(bareStatus.stdout.utf8))
        XCTAssertEqual(bareStatusReport.primaryState, .notInstalled)
        XCTAssertNotEqual(bareStatusReport.bundledVersion, "0.0.0")

        let bareInstall = try await runBareCLI(["skill", "install", "--json"])
        XCTAssertEqual(bareInstall.status, 0, bareInstall.stderr)
        let bareInstallReport = try LocalControlSocketIO.makeDecoder().decode(SkillInstallationReport.self, from: Data(bareInstall.stdout.utf8))
        XCTAssertEqual(bareInstallReport.primaryState, .upToDate)
    }

    @MainActor
    func testBundledCLIAccountsSubcommandRespectsRedactionRevealAndControllerToggle() async throws {
        let testBundleURL = Bundle(for: Self.self).bundleURL
        let appBundleURL = testBundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let cliBinaryURL = appBundleURL.appendingPathComponent("Contents/Helpers/devenv")
        guard FileManager.default.isExecutableFile(atPath: cliBinaryURL.path) else {
            return XCTFail("未找到打包进 DevEnv.app 的 CLI 可执行文件：\(cliBinaryURL.path)")
        }

        let tempDir = try makeShortTempDir(prefix: "devenv-cli-acc")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DevEnvTests.CLIAccounts.\(UUID().uuidString)"))
        let socketURL = tempDir.appendingPathComponent("acc.sock")

        let secretPassword = "CliSecretPassword!998"
        let projectDir = tempDir.appendingPathComponent("console-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let ws = try XCTUnwrap(projectsModel.createWorkspace(name: "巨航测试", select: true))
        let otherWS = try XCTUnwrap(projectsModel.createWorkspace(name: "隔离工作区", select: false))
        let project = try XCTUnwrap(projectsModel.addProject(path: projectDir.path, workspaceID: ws.id))
        XCTAssertTrue(projectsModel.updateWorkspaceAccounts(ws.id, accounts: [
            WorkspaceAccount(
                id: "acc-1",
                label: "超级管理员",
                username: "root@local.test",
                password: secretPassword,
                loginURL: "http://localhost:14555/login",
                note: "短信验证码 666666",
                isDefault: true
            ),
            WorkspaceAccount(
                id: "acc-2",
                label: "只读成员",
                username: "viewer@local.test",
                password: nil,
                isDefault: false
            ),
        ]))
        let config = try XCTUnwrap(projectsModel.createRunConfiguration(
            projectID: project.id,
            workspaceID: ws.id,
            name: "Admin Console",
            command: "npm run dev -- --port 14555",
            workingDirectory: projectDir.path,
            webURL: "http://localhost:14555"
        ))
        let otherConfig = try XCTUnwrap(projectsModel.createRunConfiguration(
            workspaceID: otherWS.id,
            name: "Other Console",
            command: "npm run dev -- --port 14556",
            workingDirectory: tempDir.path
        ))

        let controller = LocalControlController(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            socketURL: socketURL,
            defaults: defaults,
            scanListeningPorts: { [] }
        )
        controller.startIfEnabled()
        defer { controller.stop() }

        let socketPath = socketURL.path
        func runCLI(_ arguments: [String]) async throws -> (status: Int32, stdout: String, stderr: String) {
            try await Task.detached {
                let process = Process()
                process.executableURL = cliBinaryURL
                process.arguments = arguments
                var env = ProcessInfo.processInfo.environment
                env["DEVENV_SOCKET"] = socketPath
                env["DEVENV_NO_LAUNCH"] = "1"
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

        // 1. status (plain text & JSON) shows sanitized summary on workspace line (not config line) and NEVER prints plaintext password.
        let statusText = try await runCLI(["status", "--workspace", ws.id])
        XCTAssertEqual(statusText.status, 0, statusText.stderr)
        XCTAssertTrue(statusText.stdout.contains("巨航测试 [\(ws.id)] | 账号: 2 个（优先: 超级管理员*）"), statusText.stdout)
        XCTAssertTrue(statusText.stdout.contains("| 网页: http://localhost:14555"), statusText.stdout)
        XCTAssertFalse(statusText.stdout.contains(secretPassword))

        let statusJSON = try await runCLI(["status", "--workspace", ws.id, "--json"])
        XCTAssertEqual(statusJSON.status, 0, statusJSON.stderr)
        XCTAssertFalse(statusJSON.stdout.contains(secretPassword))

        // 1b. accounts without any explicit locator MUST fail closed.
        let missingLocatorCLI = try await runCLI(["accounts", "--reveal", "--json"])
        XCTAssertNotEqual(missingLocatorCLI.status, 0)
        XCTAssertFalse(missingLocatorCLI.stdout.contains(secretPassword))
        XCTAssertFalse(missingLocatorCLI.stderr.contains(secretPassword))

        // 1c. Conflicting locators MUST fail closed.
        let conflictCLI = try await runCLI(["accounts", "--workspace", ws.id, "--config", otherConfig.id, "--reveal", "--json"])
        XCTAssertNotEqual(conflictCLI.status, 0)
        XCTAssertFalse(conflictCLI.stdout.contains(secretPassword))

        // 2. accounts without --reveal (via --workspace, --project, --config, positional name) masks password.
        let accountsMaskedText = try await runCLI(["accounts", "--workspace", ws.id])
        XCTAssertEqual(accountsMaskedText.status, 0, accountsMaskedText.stderr)
        XCTAssertTrue(accountsMaskedText.stdout.contains("[工作区: 巨航测试] 关联账号（2）"), accountsMaskedText.stdout)
        XCTAssertTrue(accountsMaskedText.stdout.contains("[默认] 超级管理员 (root@local.test)"), accountsMaskedText.stdout)
        XCTAssertTrue(accountsMaskedText.stdout.contains("已配置（使用 --reveal 查看）"), accountsMaskedText.stdout)
        XCTAssertFalse(accountsMaskedText.stdout.contains(secretPassword))

        for maskedArgs in [
            ["accounts", "--workspace", ws.id, "--json"],
            ["accounts", "巨航测试", "--json"],
            ["accounts", "--project", projectDir.path, "--json"],
            ["accounts", "--config", config.id, "--json"],
        ] {
            let accountsMaskedJSON = try await runCLI(maskedArgs)
            XCTAssertEqual(accountsMaskedJSON.status, 0, accountsMaskedJSON.stderr)
            XCTAssertFalse(accountsMaskedJSON.stdout.contains(secretPassword))
            let maskedDecoded = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(accountsMaskedJSON.stdout.utf8))
            XCTAssertEqual(maskedDecoded.data?.accounts?.workspaceID, ws.id)
            XCTAssertEqual(maskedDecoded.data?.accounts?.revealed, false)
            XCTAssertEqual(maskedDecoded.data?.accounts?.defaultAccountID, "acc-1")
            XCTAssertNil(maskedDecoded.data?.accounts?.accounts.first?.password)
        }

        // 3. accounts with --reveal and --account returns plaintext password when setting is ON.
        let accountsRevealedJSON = try await runCLI(["accounts", "--config", config.id, "--account", "超级管理员", "--reveal", "--json"])
        XCTAssertEqual(accountsRevealedJSON.status, 0, accountsRevealedJSON.stderr)
        let revealedDecoded = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(accountsRevealedJSON.stdout.utf8))
        XCTAssertEqual(revealedDecoded.data?.accounts?.revealed, true)
        XCTAssertEqual(revealedDecoded.data?.accounts?.accounts.count, 1)
        XCTAssertEqual(revealedDecoded.data?.accounts?.accounts.first?.password, secretPassword)

        let accountsRevealedText = try await runCLI(["accounts", "--workspace", ws.id, "--account", "acc-1", "--reveal"])
        XCTAssertEqual(accountsRevealedText.status, 0, accountsRevealedText.stderr)
        XCTAssertTrue(accountsRevealedText.stdout.contains("密码: \(secretPassword)"), accountsRevealedText.stdout)

        // 3b. Empty or whitespace-only --account or locator MUST fail closed and never leak passwords.
        for badArgs in [
            ["accounts", "--workspace", ws.id, "--account", "", "--reveal", "--json"],
            ["accounts", "--workspace", ws.id, "--account", "   ", "--reveal", "--json"],
            ["accounts", "--workspace", "   ", "--reveal", "--json"],
            ["accounts", "   ", "--reveal", "--json"],
        ] {
            let blankCLI = try await runCLI(badArgs)
            XCTAssertNotEqual(blankCLI.status, 0)
            XCTAssertFalse(blankCLI.stdout.contains(secretPassword))
            XCTAssertFalse(blankCLI.stderr.contains(secretPassword))
            let blankDecoded = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(blankCLI.stdout.utf8))
            XCTAssertFalse(blankDecoded.ok)
            XCTAssertNil(blankDecoded.data)
        }

        // 4. Turning off the settings toggle rejects --reveal while keeping non-reveal working.
        controller.setAllowAccountCredentials(false)

        let deniedJSON = try await runCLI(["accounts", "--workspace", ws.id, "--reveal", "--json"])
        XCTAssertNotEqual(deniedJSON.status, 0)
        XCTAssertFalse(deniedJSON.stdout.contains(secretPassword))
        let deniedDecoded = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(deniedJSON.stdout.utf8))
        XCTAssertFalse(deniedDecoded.ok)
        XCTAssertEqual(deniedDecoded.error?.code, "credentials_disabled")

        let stillMaskedJSON = try await runCLI(["accounts", "--workspace", ws.id, "--json"])
        XCTAssertEqual(stillMaskedJSON.status, 0, stillMaskedJSON.stderr)
        XCTAssertFalse(stillMaskedJSON.stdout.contains(secretPassword))
    }

    // MARK: - Anti-Spam Guardrails & Scope Boundary Contracts (DEC-019 ~ DEC-021)

    @MainActor
    func testConfigCreationRejectsRandomEphemeralSuffixesAndAllowsValidSemanticNames() async throws {
        // 纯规则单元测试：覆盖截图样本、空格分隔后缀与边界词
        XCTAssertTrue(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("biot-realm-health-0e17fa2274"))
        XCTAssertTrue(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("biot-platform-probe-43406fff0e"))
        XCTAssertTrue(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("probe-a1b2c3"))
        XCTAssertTrue(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("probe fe253f2038"))
        XCTAssertTrue(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("job-550e8400-e29b-41d4-a716-446655440000"))
        XCTAssertTrue(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("check-1733708000"))
        XCTAssertTrue(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("check_1733708000123"))
        XCTAssertTrue(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("check 1733708000"))

        XCTAssertFalse(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("Web Dev"))
        XCTAssertFalse(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("api-v2"))
        XCTAssertFalse(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("service-3000"))
        XCTAssertFalse(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("auth-facade"))
        XCTAssertFalse(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("auth facade"))
        XCTAssertFalse(DevEnvConfigCreationGuard.hasRandomEphemeralSuffix("release-20260401"))

        let dir = try makeShortTempDir(prefix: "devenv-guard")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (projectsModel, coordinator, _) = makeModels(in: dir)
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] }
        )

        let rejected = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "biot-realm-health-0e17fa2274",
            command: "/opt/homebrew/bin/docker run --rm --pull=never -i --name biot-realm-health-0e17fa2274 busybox"
        ))
        XCTAssertFalse(rejected.ok)
        XCTAssertEqual(rejected.error?.code, "ephemeral_configuration_rejected")
        XCTAssertTrue(rejected.error?.message.contains("前台终端") == true)
        XCTAssertTrue(projectsModel.document.runConfigurations.isEmpty)

        // 合法语义名称放行
        let allowed = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "biot-api-dev",
            command: "npm run dev -- --port 3000"
        ))
        XCTAssertTrue(allowed.ok)
        XCTAssertEqual(allowed.data?.configurationMutation?.created, true)
        XCTAssertNil(allowed.data?.configurationMutation?.warnings)
    }

    @MainActor
    func testConfigCreationEnforcesPerWorkspaceLimitWhileAllowingReuseAndManualUI() async throws {
        let dir = try makeShortTempDir(prefix: "devenv-limit")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (projectsModel, coordinator, _) = makeModels(in: dir)
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] }
        )
        let limit = DevEnvConfigCreationGuard.maxConfigurationsPerWorkspaceViaCLI

        for index in 1 ... limit {
            let response = await handler.handle(LocalControlRequest(
                action: LocalControlAction.configCreate.rawValue,
                name: "Service \(index)",
                command: "npm run dev -- --port \(3000 + index)"
            ))
            XCTAssertTrue(response.ok, "第 \(index) 个配置应允许创建")
            XCTAssertEqual(response.data?.configurationMutation?.created, true)
        }

        // 达到 30 个上限后，新建被拒绝
        let overLimit = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "Service \(limit + 1)",
            command: "npm run dev -- --port \(3000 + limit + 1)"
        ))
        XCTAssertFalse(overLimit.ok)
        XCTAssertEqual(overLimit.error?.code, "config_limit_exceeded")
        XCTAssertEqual(projectsModel.document.runConfigurations.count, limit)

        // 命中已有配置复用时豁免上限
        let reused = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "Service 1",
            command: "npm run dev -- --port 3001"
        ))
        XCTAssertTrue(reused.ok)
        XCTAssertEqual(reused.data?.configurationMutation?.created, false)

        // GUI 手动创建不受 CLI 上限限制
        let manual = projectsModel.createRunConfiguration(
            name: "Manual Service",
            command: "npm run dev",
            workingDirectory: ""
        )
        XCTAssertNotNil(manual)
        XCTAssertEqual(projectsModel.document.runConfigurations.count, limit + 1)
    }

    @MainActor
    func testConfigCreationAttachesNonBlockingWarningsForEphemeralCommands() async throws {
        let dir = try makeShortTempDir(prefix: "devenv-warn")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (projectsModel, coordinator, _) = makeModels(in: dir)
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] }
        )

        let dockerRM = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "Biot Local Container",
            command: "/opt/homebrew/bin/docker run --rm -p 8080:8080 my-dev-image"
        ))
        XCTAssertTrue(dockerRM.ok, "docker run --rm 不应硬拦截，避免误伤合法本地开发容器")
        XCTAssertEqual(dockerRM.data?.configurationMutation?.created, true)
        XCTAssertEqual(dockerRM.data?.configurationMutation?.warnings?.isEmpty, false)

        // REV-003: 绝对路径一次性命令与仅 command 含 health-probe 同样应触发非阻断提醒
        let absoluteCurl = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "Local Endpoint Check",
            command: "/usr/bin/curl -sf http://127.0.0.1:8080/ping"
        ))
        XCTAssertTrue(absoluteCurl.ok)
        XCTAssertEqual(absoluteCurl.data?.configurationMutation?.warnings?.isEmpty, false)

        let absolutePytest = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "Suite Runner",
            command: "/opt/homebrew/bin/pytest tests/smoke_test.py"
        ))
        XCTAssertTrue(absolutePytest.ok)
        XCTAssertEqual(absolutePytest.data?.configurationMutation?.warnings?.isEmpty, false)

        let commandOnlyProbe = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "Biot Worker",
            command: "python3 scripts/health-probe.py --once"
        ))
        XCTAssertTrue(commandOnlyProbe.ok)
        XCTAssertEqual(commandOnlyProbe.data?.configurationMutation?.warnings?.isEmpty, false)

        // 常规长驻开发服务不带 warnings，且 JSON 中应省略该字段保持向后兼容
        let normal = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            name: "Web Dev",
            command: "pnpm run dev -- --port 5173"
        ))
        XCTAssertTrue(normal.ok)
        XCTAssertNil(normal.data?.configurationMutation?.warnings)
        let encoded = try LocalControlSocketIO.makeEncoder().encode(normal)
        let jsonText = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(jsonText.contains("\"warnings\""))

        // ADR-0018 护栏：仍拒绝任何删除类破坏性 action
        let deleteAttempt = await handler.handle(LocalControlRequest(action: "config.delete"))
        XCTAssertFalse(deleteAttempt.ok)
        XCTAssertEqual(deleteAttempt.error?.code, "unsupported_action")
    }

    func testBundledSkillExplicitlyDocumentsLongRunningScopeAndAntiSpamGuardrails() throws {
        let skillURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("DevEnv/Resources/skills/devenv/SKILL.md")
        let content = try String(contentsOf: skillURL, encoding: .utf8)
        XCTAssertTrue(content.contains("Do NOT use DevEnv for one-shot commands"))
        XCTAssertTrue(content.contains("长期常驻"))
        XCTAssertTrue(content.contains("docker run --rm"))
        XCTAssertTrue(content.contains("ephemeral_configuration_rejected"))
        XCTAssertTrue(content.contains("config_limit_exceeded"))
        XCTAssertTrue(content.contains("devenv config update"))
        // Task-CLISkill-003 additions
        XCTAssertTrue(content.contains("~/Applications/DevEnv.app/Contents/Helpers/devenv"))
        XCTAssertTrue(content.contains("devenv focus"))
        XCTAssertTrue(content.contains("devenv open"))
        XCTAssertTrue(content.contains("devenv wait"))
        XCTAssertTrue(content.contains("devenv close"))
        XCTAssertTrue(content.contains("devenv clear"))
        XCTAssertTrue(content.contains("devenv config disable"))
        XCTAssertTrue(content.contains("--since-current-run"))
        XCTAssertTrue(content.contains("--grep"))
        XCTAssertTrue(content.contains("--compact"))
        XCTAssertTrue(content.contains("--wait-port"))
        XCTAssertTrue(content.contains("--wait-log"))
        XCTAssertTrue(content.contains("ambiguous_configuration"))
        XCTAssertTrue(content.contains("configuration_session_live"))
        XCTAssertTrue(content.contains("四态终端舞台"))
        XCTAssertTrue(content.contains("Menu Bar"))
    }

    // MARK: - Task-CLISkill-003 Defect Fixes & DEC-001 / DEC-013 ~ DEC-018 Tests

    @MainActor
    func testPortOwnershipIgnoresNonLiveSessionsAndUsesDeterministicOrdering() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-livepid")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, engineBox) = makeModels(in: tempDir)

        let cfg = try XCTUnwrap(projectsModel.createRunConfiguration(
            name: "Reused PID Service",
            command: "node server.js",
            workingDirectory: tempDir.path
        ))

        let listener = PortListenerProcess(
            processName: "external-postgres",
            pid: 55123,
            bindings: [ListenerBinding(address: "127.0.0.1", port: 15432, family: .ipv4)]
        )
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [listener] }
        )

        _ = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runStart.rawValue,
            configurationID: cfg.id,
            waitSeconds: 0.2
        ))
        let engine = try XCTUnwrap(engineBox.engines.first)
        engine.ownedProcessIDs = [55123]

        // Live session owns PID 55123
        let livePorts = await handler.handle(LocalControlRequest(action: LocalControlAction.portsList.rawValue))
        XCTAssertTrue(livePorts.ok)
        XCTAssertEqual(livePorts.data?.ports?.liveListeners.first?.ownedByConfigurationID, cfg.id)

        // Simulate shell exit (transitioning to non-live .exited) while stale PID remains cached in engine.ownedProcessIDs
        engine.ownedProcessIDs = []
        engine.onExit?(0)
        engine.ownedProcessIDs = [55123]
        let exitedSession = try XCTUnwrap(coordinator.session(for: cfg.id))
        XCTAssertFalse(exitedSession.state.isLive)

        let afterExitPorts = await handler.handle(LocalControlRequest(action: LocalControlAction.portsList.rawValue))
        XCTAssertTrue(afterExitPorts.ok)
        XCTAssertNil(
            afterExitPorts.data?.ports?.liveListeners.first?.ownedByConfigurationID,
            "已退出会话的残留 PID 绝不可误标为 DevEnv 托管端口"
        )

        let afterExitStatus = await handler.handle(LocalControlRequest(
            action: LocalControlAction.status.rawValue,
            configurationID: cfg.id
        ))
        let item = try XCTUnwrap(afterExitStatus.data?.status?.configurations.first)
        XCTAssertEqual(item.listeners, [])
        XCTAssertNil(item.ownedProcessIDs)
    }

    @MainActor
    func testStopWaitReadinessWaitPortLogEarlyExitAndLogsGrepSinceCurrentRun() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-wait")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, engineBox) = makeModels(in: tempDir)

        final class PortHolder: @unchecked Sendable {
            let lock = NSLock()
            var listeners: [PortListenerProcess] = []
            func set(_ items: [PortListenerProcess]) {
                lock.lock(); listeners = items; lock.unlock()
            }
            func get() -> [PortListenerProcess] {
                lock.lock(); defer { lock.unlock() }; return listeners
            }
        }
        let portHolder = PortHolder()

        let cfg = try XCTUnwrap(projectsModel.createRunConfiguration(
            name: "Wait Target",
            command: "node app.js --port 18080",
            workingDirectory: tempDir.path,
            webURL: "http://localhost:18080"
        ))
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { portHolder.get() }
        )

        // 1. Start with --wait-port 18080 and --wait-log "ready" satisfied asynchronously
        let startTask = Task { @MainActor in
            await handler.handle(LocalControlRequest(
                action: LocalControlAction.runStart.rawValue,
                configurationID: cfg.id,
                waitSeconds: 3.0,
                waitPort: 18080,
                waitLogPattern: "Server ready on :18080"
            ))
        }
        try await Task.sleep(for: .milliseconds(150))
        let engine = try XCTUnwrap(engineBox.engines.first)
        engine.ownedProcessIDs = [61001]
        engine.outputText = "booting run 1\nServer ready on :18080\nINFO ok"
        portHolder.set([
            PortListenerProcess(
                processName: "node",
                pid: 61001,
                bindings: [ListenerBinding(address: "127.0.0.1", port: 18080, family: .ipv4)]
            ),
        ])
        let startResp = await startTask.value
        XCTAssertTrue(startResp.ok)
        XCTAssertEqual(startResp.data?.runAction?.waitSatisfied, true)
        XCTAssertEqual(startResp.data?.runAction?.waitTimedOut, false)
        XCTAssertEqual(startResp.data?.runAction?.matchedPort, 18080)

        // 2. stop --wait actually waits for delayed interrupt completion
        engine.deferInterruptCompletion = true
        let stopStart = Date()
        let stopTask = Task { @MainActor in
            await handler.handle(LocalControlRequest(
                action: LocalControlAction.runStop.rawValue,
                configurationID: cfg.id,
                waitSeconds: 3.0
            ))
        }
        try await Task.sleep(for: .milliseconds(300))
        engine.isShellReady = true
        engine.onShellState?(true, 130)
        let stopResp = await stopTask.value
        XCTAssertTrue(stopResp.ok)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(stopStart), 0.25, "stop --wait 必须真实等待进程结束，而非硬编码 150ms 返回")
        XCTAssertEqual(stopResp.data?.runAction?.waitSatisfied, true)
        XCTAssertEqual(stopResp.data?.runAction?.configuration.sessionState, "ready")

        // 3. Second run isolates --since-current-run logs and supports --grep regex
        engine.deferInterruptCompletion = false
        portHolder.set([])
        _ = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runStart.rawValue,
            configurationID: cfg.id,
            waitSeconds: 0.1
        ))
        engine.outputText += "\nrun 2 booting\nERROR db failed\nWARN retry\nERROR timeout"

        let fullLogs = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runLogs.rawValue,
            configurationID: cfg.id
        ))
        XCTAssertTrue(fullLogs.data?.logs?.output.contains("booting run 1") == true)

        let currentRunLogs = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runLogs.rawValue,
            configurationID: cfg.id,
            sinceCurrentRun: true
        ))
        XCTAssertTrue(currentRunLogs.ok)
        XCTAssertEqual(currentRunLogs.data?.logs?.sinceCurrentRun, true)
        XCTAssertFalse(currentRunLogs.data?.logs?.output.contains("booting run 1") == true)
        XCTAssertTrue(currentRunLogs.data?.logs?.output.contains("run 2 booting") == true)

        let grepLogs = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runLogs.rawValue,
            configurationID: cfg.id,
            tailLines: 10,
            grepPattern: "^ERROR ",
            sinceCurrentRun: true
        ))
        XCTAssertTrue(grepLogs.ok)
        XCTAssertEqual(grepLogs.data?.logs?.matchedLines, 2)
        XCTAssertEqual(grepLogs.data?.logs?.output, "ERROR db failed\nERROR timeout")

        let badRegex = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runLogs.rawValue,
            configurationID: cfg.id,
            grepPattern: "[unclosed"
        ))
        XCTAssertFalse(badRegex.ok)
        XCTAssertEqual(badRegex.error?.code, "invalid_argument")

        // 4. devenv wait early-exits immediately when process crashes (does not burn 10s timeout)
        let waitBegin = Date()
        let waitTask = Task { @MainActor in
            await handler.handle(LocalControlRequest(
                action: LocalControlAction.runWait.rawValue,
                configurationID: cfg.id,
                waitSeconds: 10.0,
                waitPort: 18080
            ))
        }
        try await Task.sleep(for: .milliseconds(150))
        engine.isShellReady = true
        engine.onShellState?(true, 1) // non-zero exit
        let waitResp = await waitTask.value
        XCTAssertLessThan(Date().timeIntervalSince(waitBegin), 3.0, "进程提前退出必须立即早退，不应空等 10 秒")
        XCTAssertFalse(waitResp.ok)
        XCTAssertEqual(waitResp.error?.code, "wait_failed")
        XCTAssertEqual(waitResp.data?.runAction?.waitSatisfied, false)
        XCTAssertEqual(waitResp.data?.runAction?.waitTimedOut, false)
        XCTAssertEqual(waitResp.data?.runAction?.configuration.lastExitCode, 1)
    }

    @MainActor
    func testConfigUpdateCompletenessRandomSuffixGuardAndDisableEnable() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-cfgupd")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let projDir = tempDir.appendingPathComponent("svc", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)

        let (projectsModel, coordinator, engineBox) = makeModels(in: tempDir)
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] }
        )

        let proj = try XCTUnwrap(projectsModel.addProject(path: projDir.path, workspaceID: projectsModel.document.selectedWorkspaceID))
        let cfg = try XCTUnwrap(projectsModel.createRunConfiguration(
            projectID: proj.id,
            name: "API Service",
            command: "npm run dev",
            workingDirectory: ".",
            webURL: "http://localhost:3000",
            autoOpenWeb: true,
            autoOpenWebDelaySeconds: 2
        ))

        // 1. config update rejects random ephemeral suffix on new name
        let badRename = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configUpdate.rawValue,
            configurationID: cfg.id,
            name: "api-probe-fe253f2038"
        ))
        XCTAssertFalse(badRename.ok)
        XCTAssertEqual(badRename.error?.code, "ephemeral_configuration_rejected")

        // 2. config update supports --no-auto-open, --auto-open-delay, --clear-web-url, --clear-project, and rebind
        let cleared = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configUpdate.rawValue,
            configurationID: cfg.id,
            clearWebURL: true,
            clearProject: true,
            autoOpenWeb: false,
            autoOpenWebDelaySeconds: 7
        ))
        XCTAssertTrue(cleared.ok)
        let clearedCfg = try XCTUnwrap(cleared.data?.configurationMutation?.configuration)
        XCTAssertNil(clearedCfg.webURL)
        XCTAssertNil(clearedCfg.projectID)
        XCTAssertFalse(clearedCfg.autoOpenWeb)
        XCTAssertEqual(clearedCfg.autoOpenWebDelaySeconds, 7)

        let rebound = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configUpdate.rawValue,
            projectPath: projDir.path,
            configurationID: cfg.id
        ))
        XCTAssertTrue(rebound.ok)
        XCTAssertEqual(rebound.data?.configurationMutation?.configuration.projectID, proj.id)
        XCTAssertEqual(rebound.data?.configurationMutation?.configuration.hasInvalidProjectAssociation, false)

        // 3. config disable blocks live session, succeeds once closed, blocks run.start with detailed reason, enable restores
        _ = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runStart.rawValue,
            configurationID: cfg.id,
            waitSeconds: 0.2
        ))
        let disableWhileLive = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configDisable.rawValue,
            configurationID: cfg.id
        ))
        XCTAssertFalse(disableWhileLive.ok)
        XCTAssertEqual(disableWhileLive.error?.code, "configuration_session_live")

        let engine = try XCTUnwrap(engineBox.engines.first)
        engine.autoExitOnSighup = true
        _ = await handler.handle(LocalControlRequest(action: LocalControlAction.runStop.rawValue, configurationID: cfg.id, waitSeconds: 1.0))
        _ = await handler.handle(LocalControlRequest(action: LocalControlAction.runClose.rawValue, configurationID: cfg.id, waitSeconds: 1.0))

        let disabled = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configDisable.rawValue,
            configurationID: cfg.id
        ))
        XCTAssertTrue(disabled.ok)
        XCTAssertEqual(disabled.data?.configurationMutation?.configuration.isEnabled, false)

        let rejectedStart = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runStart.rawValue,
            configurationID: cfg.id
        ))
        XCTAssertFalse(rejectedStart.ok)
        XCTAssertEqual(rejectedStart.error?.code, "run_rejected")
        XCTAssertEqual(rejectedStart.error?.reason, "configuration_disabled")

        let enabled = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configEnable.rawValue,
            configurationID: cfg.id
        ))
        XCTAssertTrue(enabled.ok)
        XCTAssertEqual(enabled.data?.configurationMutation?.configuration.isEnabled, true)
    }

    @MainActor
    func testRunFocusOpenCloseClearAndSilentStartContract() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-focus")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, engineBox) = makeModels(in: tempDir)

        var focusedCalls: [(String, Bool)] = []
        var openedURLs: [URL] = []

        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            onFocusTerminal: { configID, inspector in
                focusedCalls.append((configID, inspector))
                return true
            },
            openURL: { url in
                openedURLs.append(url)
                return true
            }
        )

        let webCfg = try XCTUnwrap(projectsModel.createRunConfiguration(
            name: "Web App",
            command: "npm run dev",
            workingDirectory: tempDir.path,
            webURL: "http://localhost:5173"
        ))
        let workerCfg = try XCTUnwrap(projectsModel.createRunConfiguration(
            name: "Worker",
            command: "node worker.js",
            workingDirectory: tempDir.path
        ))

        // start/restart MUST remain silent (never invoke onFocusTerminal)
        _ = await handler.handle(LocalControlRequest(action: LocalControlAction.runStart.rawValue, configurationID: webCfg.id, waitSeconds: 0.1))
        _ = await handler.handle(LocalControlRequest(action: LocalControlAction.runRestart.rawValue, configurationID: webCfg.id, waitSeconds: 0.1))
        XCTAssertTrue(focusedCalls.isEmpty, "start/restart 必须保持后台静默不抢焦点")

        // Explicit focus calls callback with exact configurationID and openInspector
        let focusResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runFocus.rawValue,
            name: "Web App",
            openInspector: true
        ))
        XCTAssertTrue(focusResp.ok)
        XCTAssertEqual(focusedCalls.count, 1)
        XCTAssertEqual(focusedCalls.first?.0, webCfg.id)
        XCTAssertEqual(focusedCalls.first?.1, true)

        // open opens configured URL and rejects config without webURL
        let openResp = await handler.handle(LocalControlRequest(action: LocalControlAction.runOpen.rawValue, configurationID: webCfg.id))
        XCTAssertTrue(openResp.ok)
        XCTAssertEqual(openResp.data?.runAction?.openedURL, "http://localhost:5173")
        XCTAssertEqual(openedURLs.map(\.absoluteString), ["http://localhost:5173"])

        let openMissing = await handler.handle(LocalControlRequest(action: LocalControlAction.runOpen.rawValue, configurationID: workerCfg.id))
        XCTAssertFalse(openMissing.ok)
        XCTAssertEqual(openMissing.error?.code, "web_url_not_configured")

        // clear resets terminal output
        let engine = try XCTUnwrap(engineBox.engines.first)
        engine.outputText = "line 1\nline 2"
        let clearResp = await handler.handle(LocalControlRequest(action: LocalControlAction.runClear.rawValue, configurationID: webCfg.id))
        XCTAssertTrue(clearResp.ok)
        XCTAssertEqual(engine.outputText, "")

        // close rejects running session without --force, allows after stop or with --force
        let closeRunning = await handler.handle(LocalControlRequest(action: LocalControlAction.runClose.rawValue, configurationID: webCfg.id))
        XCTAssertFalse(closeRunning.ok)
        XCTAssertEqual(closeRunning.error?.code, "session_running")

        engine.autoExitOnSighup = true
        let closeForced = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runClose.rawValue,
            configurationID: webCfg.id,
            waitSeconds: 1.0,
            force: true
        ))
        XCTAssertTrue(closeForced.ok)
        XCTAssertNil(coordinator.session(for: webCfg.id))
    }

    @MainActor
    func testAmbiguityFailClosedReuseWarningsMovesCompactStatusAndBatchGuardrail() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-dec16")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let repoDir = tempDir.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("ref: refs/heads/feat/cli-v2\n".utf8).write(to: repoDir.appendingPathComponent(".git/HEAD"))

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] }
        )

        // 1. Duplicate workspace names fail closed on status / workspace.create / project.add
        let dup1 = try XCTUnwrap(projectsModel.createWorkspace(name: "SharedName", select: false))
        let dup2 = try XCTUnwrap(projectsModel.createWorkspace(name: "SharedName", select: false))
        let ambigStatus = await handler.handle(LocalControlRequest(action: LocalControlAction.status.rawValue, workspaceName: "SharedName"))
        XCTAssertFalse(ambigStatus.ok)
        XCTAssertEqual(ambigStatus.error?.code, "ambiguous_workspace")

        // workspace rename resolves ambiguity
        let renamedWS = await handler.handle(LocalControlRequest(
            action: LocalControlAction.workspaceRename.rawValue,
            workspaceID: dup2.id,
            name: "TargetWS"
        ))
        XCTAssertTrue(renamedWS.ok)
        XCTAssertEqual(renamedWS.data?.workspaceMutation?.workspace.name, "TargetWS")

        // 2. project add + reuse divergence warning + gitBranch + project rename + project move
        let projAdd1 = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectAdd.rawValue,
            workspaceID: dup1.id,
            projectPath: repoDir.path,
            title: "Original Title",
            environmentInjectionCommand: "export A=1"
        ))
        XCTAssertTrue(projAdd1.ok)
        let projID = try XCTUnwrap(projAdd1.data?.projectMutation?.project.id)
        XCTAssertEqual(projAdd1.data?.projectMutation?.project.gitBranch, "feat/cli-v2")

        let projReuseDiff = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectAdd.rawValue,
            workspaceID: dup1.id,
            projectPath: repoDir.path,
            title: "Different Title",
            environmentInjectionCommand: "export A=2"
        ))
        XCTAssertTrue(projReuseDiff.ok)
        XCTAssertEqual(projReuseDiff.data?.projectMutation?.created, false)
        XCTAssertEqual(projReuseDiff.data?.projectMutation?.warnings?.count, 2)
        XCTAssertFalse(projReuseDiff.data?.projectMutation?.hints?.isEmpty ?? true)

        let projRename = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectRename.rawValue,
            projectID: projID,
            title: "Renamed Repo"
        ))
        XCTAssertTrue(projRename.ok)
        XCTAssertEqual(projRename.data?.projectMutation?.project.title, "Renamed Repo")

        // 3. config create --start + reuse divergence warning + ambiguous_configuration
        let cfgA = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            workspaceID: dup1.id,
            projectID: projID,
            name: "Dev",
            command: "npm run dev -- --port 3100",
            workingDirectory: ".",
            webURL: "http://localhost:3100",
            startAfterCreate: true,
            waitSeconds: 0.2
        ))
        XCTAssertTrue(cfgA.ok)
        XCTAssertEqual(cfgA.data?.configurationMutation?.created, true)
        XCTAssertEqual(cfgA.data?.configurationMutation?.configuration.effectiveEnvironmentInjection, "export A=1")
        XCTAssertEqual(cfgA.data?.runAction?.action, "start")
        let cfgAID = try XCTUnwrap(cfgA.data?.configurationMutation?.configuration.id)

        let cfgAReuseDiff = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            workspaceID: dup1.id,
            projectID: projID,
            name: "Dev",
            command: "npm run dev -- --port 3999",
            workingDirectory: "."
        ))
        XCTAssertTrue(cfgAReuseDiff.ok)
        XCTAssertEqual(cfgAReuseDiff.data?.configurationMutation?.created, false)
        XCTAssertFalse(cfgAReuseDiff.data?.configurationMutation?.warnings?.isEmpty ?? true)
        XCTAssertFalse(cfgAReuseDiff.data?.configurationMutation?.hints?.isEmpty ?? true)

        let cfgB = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configCreate.rawValue,
            workspaceID: dup2.id,
            name: "Dev",
            command: "npm run dev -- --port 3200",
            workingDirectory: tempDir.path
        ))
        XCTAssertTrue(cfgB.ok)

        // Ambiguous config name across workspaces fails closed; disambiguates with --workspace
        let ambigCfg = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runLogs.rawValue,
            name: "Dev"
        ))
        XCTAssertFalse(ambigCfg.ok)
        XCTAssertEqual(ambigCfg.error?.code, "ambiguous_configuration")

        let disambigCfg = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runLogs.rawValue,
            workspaceID: dup1.id,
            name: "Dev"
        ))
        XCTAssertTrue(disambigCfg.ok)
        XCTAssertEqual(disambigCfg.data?.logs?.configurationID, cfgAID)

        // 4. status --compact + --state filtering
        let compactRunning = await handler.handle(LocalControlRequest(
            action: LocalControlAction.status.rawValue,
            stateFilter: ["running"],
            compact: true
        ))
        XCTAssertTrue(compactRunning.ok)
        XCTAssertEqual(compactRunning.data?.status?.configurations.map(\.id), [cfgAID])
        XCTAssertEqual(compactRunning.data?.status?.workspaces.map(\.id), [dup1.id])

        // 5. config move without related project invalidates association & reports warning
        let moveCfg = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configMove.rawValue,
            targetWorkspaceID: dup2.id,
            configurationID: cfgAID,
            includeRelated: false
        ))
        XCTAssertTrue(moveCfg.ok)
        XCTAssertEqual(moveCfg.data?.configurationMutation?.configuration.workspaceID, dup2.id)
        XCTAssertEqual(moveCfg.data?.configurationMutation?.configuration.hasInvalidProjectAssociation, true)
        XCTAssertFalse(moveCfg.data?.configurationMutation?.warnings?.isEmpty ?? true)

        // 6. project move moves project to TargetWS
        let moveProj = await handler.handle(LocalControlRequest(
            action: LocalControlAction.projectMove.rawValue,
            targetWorkspaceID: dup2.id,
            projectID: projID
        ))
        XCTAssertTrue(moveProj.ok)
        XCTAssertEqual(moveProj.data?.projectMutation?.workspace.id, dup2.id)

        // 7. Workspace batch start/stop >5 guardrail + per-item results
        let batchWS = try XCTUnwrap(projectsModel.createWorkspace(name: "BatchWS", select: false))
        for i in 1...6 {
            _ = try XCTUnwrap(projectsModel.createRunConfiguration(
                workspaceID: batchWS.id,
                name: "Service \(i)",
                command: "node svc\(i).js",
                workingDirectory: tempDir.path
            ))
        }
        let batchBlocked = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runBatchStart.rawValue,
            workspaceID: batchWS.id
        ))
        XCTAssertFalse(batchBlocked.ok)
        XCTAssertEqual(batchBlocked.error?.code, "confirmation_required")

        let batchConfirmed = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runBatchStart.rawValue,
            workspaceID: batchWS.id,
            waitSeconds: 0.2,
            confirmed: true
        ))
        XCTAssertTrue(batchConfirmed.ok)
        XCTAssertEqual(batchConfirmed.data?.batchRun?.totalCount, 6)
        XCTAssertEqual(batchConfirmed.data?.batchRun?.succeededCount, 6)
        XCTAssertEqual(batchConfirmed.data?.batchRun?.results.count, 6)

        let batchStopBlocked = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runBatchStop.rawValue,
            workspaceID: batchWS.id
        ))
        XCTAssertFalse(batchStopBlocked.ok)
        XCTAssertEqual(batchStopBlocked.error?.code, "confirmation_required")

        let batchStopConfirmed = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runBatchStop.rawValue,
            workspaceID: batchWS.id,
            waitSeconds: 0.3,
            confirmed: true
        ))
        XCTAssertTrue(batchStopConfirmed.ok)
        XCTAssertEqual(batchStopConfirmed.data?.batchRun?.succeededCount, 6)
    }

    @MainActor
    func testBundledCLIComprehensiveParsingHelpAndNewSubcommandsEndToEnd() async throws {
        let testBundleURL = Bundle(for: Self.self).bundleURL
        let appBundleURL = testBundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let cliBinaryURL = appBundleURL.appendingPathComponent("Contents/Helpers/devenv")
        guard FileManager.default.isExecutableFile(atPath: cliBinaryURL.path) else {
            return XCTFail("未找到打包进 DevEnv.app 的 CLI 可执行文件：\(cliBinaryURL.path)")
        }

        let tempDir = try makeShortTempDir(prefix: "devenv-e2e2")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, engineBox) = makeModels(in: tempDir)
        let socketURL = tempDir.appendingPathComponent("e2e2.sock")

        var focusedID: String?
        var openedURL: String?
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            canBindPort: { _ in true },
            socketPathProvider: { socketURL.path },
            onFocusTerminal: { id, _ in focusedID = id; return true },
            openURL: { url in openedURL = url.absoluteString; return true }
        )
        let server = LocalControlUnixSocketServer(socketURL: socketURL) { request in
            await handler.handle(request)
        }
        try server.start()
        defer { server.stop() }

        let socketPath = socketURL.path
        func runCLI(_ arguments: [String]) async throws -> (status: Int32, stdout: String, stderr: String) {
            try await Task.detached {
                let process = Process()
                process.executableURL = cliBinaryURL
                process.arguments = arguments
                var env = ProcessInfo.processInfo.environment
                env["DEVENV_SOCKET"] = socketPath
                env["DEVENV_NO_LAUNCH"] = "1"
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

        // 1. Subcommand --help prints specific help & exits 0
        let startHelp = try await runCLI(["start", "--help"])
        XCTAssertEqual(startHelp.status, 0)
        XCTAssertTrue(startHelp.stdout.contains("--wait-port"))
        XCTAssertTrue(startHelp.stdout.contains("--wait-log"))

        // 2. Invalid numeric arguments MUST fail with exit code 2 (never silently nil)
        for badArgs in [
            ["logs", "cfg-x", "--tail", "abc"],
            ["start", "cfg-x", "--wait", "-1"],
            ["start", "cfg-x", "--wait-port", "abc"],
            ["start", "cfg-x", "--wait-port=abc"],
            ["port", "find", "--prefer", "99999"],
            ["port", "find", "--exclude", "3000,nope"],
            ["config", "update", "--id", "cfg-x", "--auto-open-delay=99"],
        ] {
            let res = try await runCLI(badArgs)
            XCTAssertEqual(res.status, 2, "非法数值参数必须报错退出 2：\(badArgs) -> \(res.stdout) \(res.stderr)")
        }

        // 3. --flag=value AND --command containing "--help" does NOT trigger CLI help
        let wsCreate = try await runCLI(["workspace", "create", "--name=CLI Suite", "--json"])
        XCTAssertEqual(wsCreate.status, 0, wsCreate.stderr)
        let wsID = try XCTUnwrap(LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(wsCreate.stdout.utf8)).data?.workspaceMutation?.workspace.id)

        let cfgCreate = try await runCLI([
            "config", "create",
            "--workspace=\(wsID)",
            "--name=Help Value Test",
            "--command=vite --help",
            "--cwd=\(tempDir.path)",
            "--web-url=http://localhost:5179",
            "--auto-open",
            "--auto-open-delay=4",
            "--start",
            "--wait=0.2",
            "--json",
        ])
        XCTAssertEqual(cfgCreate.status, 0, cfgCreate.stderr)
        let cfgDecoded = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(cfgCreate.stdout.utf8))
        let cfgID = try XCTUnwrap(cfgDecoded.data?.configurationMutation?.configuration.id)
        XCTAssertEqual(cfgDecoded.data?.configurationMutation?.configuration.command, "vite --help")
        XCTAssertEqual(cfgDecoded.data?.configurationMutation?.configuration.autoOpenWebDelaySeconds, 4)
        XCTAssertEqual(cfgDecoded.data?.runAction?.action, "start")

        // 4. focus / open / logs --grep --since-current-run / clear / stop --wait / close / disable / enable
        let focusCLI = try await runCLI(["focus", "--workspace=\(wsID)", "--name=Help Value Test", "--json"])
        XCTAssertEqual(focusCLI.status, 0, focusCLI.stderr)
        XCTAssertEqual(focusedID, cfgID)

        let openCLI = try await runCLI(["open", cfgID, "--json"])
        XCTAssertEqual(openCLI.status, 0, openCLI.stderr)
        XCTAssertEqual(openedURL, "http://localhost:5179")

        let engine = try XCTUnwrap(engineBox.engines.first)
        engine.outputText = "alpha\nMATCH_ME 123\nbeta"
        let grepCLI = try await runCLI(["logs", cfgID, "--grep=MATCH_ME", "--since-current-run", "--tail=5", "--json"])
        XCTAssertEqual(grepCLI.status, 0, grepCLI.stderr)
        let grepDecoded = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(grepCLI.stdout.utf8))
        XCTAssertEqual(grepDecoded.data?.logs?.output, "MATCH_ME 123")
        XCTAssertEqual(grepDecoded.data?.logs?.matchedLines, 1)

        let clearCLI = try await runCLI(["clear", cfgID, "--json"])
        XCTAssertEqual(clearCLI.status, 0, clearCLI.stderr)
        XCTAssertEqual(engine.outputText, "")

        engine.autoExitOnSighup = true
        let stopCLI = try await runCLI(["stop", cfgID, "--wait=1", "--json"])
        XCTAssertEqual(stopCLI.status, 0, stopCLI.stderr)
        let closeCLI = try await runCLI(["close", cfgID, "--json"])
        XCTAssertEqual(closeCLI.status, 0, closeCLI.stderr)

        let disableCLI = try await runCLI(["config", "disable", cfgID, "--json"])
        XCTAssertEqual(disableCLI.status, 0, disableCLI.stderr)
        let enableCLI = try await runCLI(["config", "enable", cfgID, "--json"])
        XCTAssertEqual(enableCLI.status, 0, enableCLI.stderr)

        let updateCLI = try await runCLI(["config", "update", "--id=\(cfgID)", "--clear-web-url", "--no-auto-open", "--json"])
        XCTAssertEqual(updateCLI.status, 0, updateCLI.stderr)
        let updatedDecoded = try LocalControlSocketIO.makeDecoder().decode(LocalControlResponse.self, from: Data(updateCLI.stdout.utf8))
        XCTAssertNil(updatedDecoded.data?.configurationMutation?.configuration.webURL)
        XCTAssertEqual(updatedDecoded.data?.configurationMutation?.configuration.autoOpenWeb, false)

        // 5. status --compact --json & project list
        let compactCLI = try await runCLI(["status", "--workspace=\(wsID)", "--compact", "--json"])
        XCTAssertEqual(compactCLI.status, 0, compactCLI.stderr)
        let projListCLI = try await runCLI(["project", "list", "--workspace=\(wsID)", "--json"])
        XCTAssertEqual(projListCLI.status, 0, projListCLI.stderr)
    }

    // MARK: - Rework Regression Tests (REV-001 ~ REV-005)

    @MainActor
    func testConfigUpdateRebindsUnboundAndInvalidatedProjectAssociations() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-rev001")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let projDirA = tempDir.appendingPathComponent("proj-a", isDirectory: true)
        let projDirB = tempDir.appendingPathComponent("proj-b", isDirectory: true)
        try FileManager.default.createDirectory(at: projDirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projDirB, withIntermediateDirectories: true)

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let wsID = projectsModel.document.selectedWorkspaceID
        let projA = try XCTUnwrap(projectsModel.addProject(path: projDirA.path, workspaceID: wsID))
        let projB = try XCTUnwrap(projectsModel.addProject(path: projDirB.path, workspaceID: wsID))
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] }
        )

        // 1. Unbound config (projectID == nil, workingDirectory == "/tmp") rebinds by projectID and projectPath
        let unboundCfg = try XCTUnwrap(projectsModel.createRunConfiguration(
            projectID: nil,
            workspaceID: wsID,
            name: "Standalone Service",
            command: "node index.js",
            workingDirectory: "/tmp"
        ))
        let rebindByID = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configUpdate.rawValue,
            projectID: projA.id,
            configurationID: unboundCfg.id
        ))
        XCTAssertTrue(rebindByID.ok, "projectID == nil 且 cwd == /tmp 的配置按 projectID 重绑应成功：\(String(describing: rebindByID.error))")
        XCTAssertEqual(rebindByID.data?.configurationMutation?.configuration.projectID, projA.id)

        // Reset to unbound and rebind by projectPath
        _ = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configUpdate.rawValue,
            configurationID: unboundCfg.id,
            clearProject: true
        ))
        let rebindByPath = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configUpdate.rawValue,
            projectPath: projDirB.path,
            configurationID: unboundCfg.id
        ))
        XCTAssertTrue(rebindByPath.ok, "projectID == nil 且 cwd == /tmp 的配置按 projectPath 重绑应成功：\(String(describing: rebindByPath.error))")
        XCTAssertEqual(rebindByPath.data?.configurationMutation?.configuration.projectID, projB.id)

        // 2. Config with hasInvalidProjectAssociation == true rebinds and clears invalid flag
        let otherWS = try XCTUnwrap(projectsModel.createWorkspace(name: "OtherWS", select: false))
        let movedProj = try XCTUnwrap(projectsModel.addProject(path: projDirA.path, workspaceID: otherWS.id))
        let invalidCfg = try XCTUnwrap(projectsModel.createRunConfiguration(
            projectID: projA.id,
            workspaceID: wsID,
            name: "Invalid Assoc Service",
            command: "npm run dev",
            workingDirectory: "."
        ))
        XCTAssertTrue(coordinator.move(.configuration(invalidCfg.id), to: otherWS.id, includingRelated: false))
        let beforeRebindStatus = await handler.handle(LocalControlRequest(
            action: LocalControlAction.status.rawValue,
            configurationID: invalidCfg.id
        ))
        XCTAssertEqual(beforeRebindStatus.data?.status?.configurations.first?.hasInvalidProjectAssociation, true)

        let rebindInvalid = await handler.handle(LocalControlRequest(
            action: LocalControlAction.configUpdate.rawValue,
            projectID: movedProj.id,
            configurationID: invalidCfg.id
        ))
        XCTAssertTrue(rebindInvalid.ok, "hasInvalidProjectAssociation == true 的配置重绑应成功：\(String(describing: rebindInvalid.error))")
        XCTAssertEqual(rebindInvalid.data?.configurationMutation?.configuration.projectID, movedProj.id)
        XCTAssertEqual(rebindInvalid.data?.configurationMutation?.configuration.hasInvalidProjectAssociation, false)
    }

    @MainActor
    func testRunOpenEnforcesHttpHttpsSchemeAndHostWhitelist() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-rev002")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, _) = makeModels(in: tempDir)

        var openCount = 0
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] },
            openURL: { _ in
                openCount += 1
                return true
            }
        )

        let dangerousURLs = [
            "file:///System/Applications/Calculator.app",
            "javascript://alert(1)",
            "ssh://127.0.0.1",
            "http://",
        ]
        for (idx, rawURL) in dangerousURLs.enumerated() {
            let cfg = try XCTUnwrap(projectsModel.createRunConfiguration(
                name: "Bad URL \(idx)",
                command: "node app.js",
                workingDirectory: tempDir.path,
                webURL: rawURL
            ))
            let resp = await handler.handle(LocalControlRequest(
                action: LocalControlAction.runOpen.rawValue,
                configurationID: cfg.id
            ))
            XCTAssertFalse(resp.ok, "非法协议/空主机 URL 必须拒绝：\(rawURL)")
            XCTAssertEqual(resp.error?.code, "invalid_web_url", "URL=\(rawURL)")
        }
        XCTAssertEqual(openCount, 0, "被拒绝的 URL 绝不可触发 openURL 调用")
    }

    @MainActor
    func testWaitReadinessDoesNotMatchStaleRestartOrExitedSessionState() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-rev003")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (projectsModel, coordinator, engineBox) = makeModels(in: tempDir)

        let staleListener = PortListenerProcess(
            processName: "node",
            pid: 62001,
            bindings: [ListenerBinding(address: "127.0.0.1", port: 18080, family: .ipv4)]
        )
        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [staleListener] }
        )

        let cfg = try XCTUnwrap(projectsModel.createRunConfiguration(
            name: "Restart Readiness",
            command: "node server.js",
            workingDirectory: tempDir.path
        ))
        _ = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runStart.rawValue,
            configurationID: cfg.id,
            waitSeconds: 0.1
        ))
        let engine = try XCTUnwrap(engineBox.engines.first)
        engine.ownedProcessIDs = [62001]
        engine.outputText = "Server ready on :18080"

        // 1. Restart with deferInterruptCompletion = true: old process never finishes interrupting during wait -> MUST NOT falsely succeed
        engine.deferInterruptCompletion = true
        let restartResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runRestart.rawValue,
            configurationID: cfg.id,
            waitSeconds: 0.3,
            waitPort: 18080,
            waitLogPattern: "Server ready on :18080"
        ))
        XCTAssertTrue(restartResp.ok)
        XCTAssertEqual(restartResp.data?.runAction?.waitSatisfied, false, "旧进程尚未中断且新执行未启动前绝不可误判就绪")
        XCTAssertEqual(restartResp.data?.runAction?.waitTimedOut, true)

        // Complete the pending restart interrupt and then simulate a non-zero exit into .ready
        engine.deferInterruptCompletion = false
        engine.isShellReady = true
        engine.onShellState?(true, 130) // dispatches pending restart -> .running
        engine.outputText += "\nServer ready on :18080\nFATAL crash"
        engine.isShellReady = true
        engine.onShellState?(true, 1) // exits with code 1 -> .ready

        // 2. Calling run.wait on exited .ready session whose log matches waitLogPattern MUST return wait_failed immediately
        let waitAfterCrash = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runWait.rawValue,
            configurationID: cfg.id,
            waitSeconds: 5.0,
            waitLogPattern: "Server ready on :18080"
        ))
        XCTAssertFalse(waitAfterCrash.ok)
        XCTAssertEqual(waitAfterCrash.error?.code, "wait_failed", "已非零退出的 .ready 会话调 wait 必须立即返回 wait_failed")
        XCTAssertEqual(waitAfterCrash.data?.runAction?.waitSatisfied, false)
        XCTAssertEqual(waitAfterCrash.data?.runAction?.waitTimedOut, false)
    }

    @MainActor
    func testBatchStartThresholdExcludesDisabledAndInvalidProjectConfigurations() async throws {
        let tempDir = try makeShortTempDir(prefix: "devenv-rev005")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let projDir = tempDir.appendingPathComponent("svc", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)

        let (projectsModel, coordinator, _) = makeModels(in: tempDir)
        let ws = try XCTUnwrap(projectsModel.createWorkspace(name: "ThresholdWS", select: false))
        let srcWS = try XCTUnwrap(projectsModel.createWorkspace(name: "SourceWS", select: false))
        let srcProj = try XCTUnwrap(projectsModel.addProject(path: projDir.path, workspaceID: srcWS.id))

        // 4 startable configs
        for i in 1...4 {
            _ = try XCTUnwrap(projectsModel.createRunConfiguration(
                workspaceID: ws.id,
                name: "Startable \(i)",
                command: "node s\(i).js",
                workingDirectory: tempDir.path
            ))
        }
        // 2 disabled configs
        for i in 1...2 {
            let disabled = try XCTUnwrap(projectsModel.createRunConfiguration(
                workspaceID: ws.id,
                name: "Disabled \(i)",
                command: "node d\(i).js",
                workingDirectory: tempDir.path
            ))
            XCTAssertTrue(coordinator.setRunConfigurationEnabled(disabled, isEnabled: false))
        }
        // 2 invalid-project-association configs moved without their project
        for i in 1...2 {
            let invalid = try XCTUnwrap(projectsModel.createRunConfiguration(
                projectID: srcProj.id,
                workspaceID: srcWS.id,
                name: "Invalid \(i)",
                command: "node inv\(i).js",
                workingDirectory: "."
            ))
            XCTAssertTrue(coordinator.move(.configuration(invalid.id), to: ws.id, includingRelated: false))
        }

        let handler = LocalControlRequestHandler(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            scanListeningPorts: { [] }
        )
        // Total 8 configs, but only 4 actionable (<= 5) -> MUST execute without confirmed and NOT fail with confirmation_required
        let batchResp = await handler.handle(LocalControlRequest(
            action: LocalControlAction.runBatchStart.rawValue,
            workspaceID: ws.id,
            waitSeconds: 0.2
        ))
        XCTAssertTrue(batchResp.ok, "仅 4 个实际可启动配置不应触发 >5 确认护栏：\(String(describing: batchResp.error))")
        XCTAssertEqual(batchResp.data?.batchRun?.totalCount, 8)
        XCTAssertEqual(batchResp.data?.batchRun?.succeededCount, 4)
        XCTAssertEqual(batchResp.data?.batchRun?.skippedCount, 2)
        XCTAssertEqual(batchResp.data?.batchRun?.failedCount, 2)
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
    var executeCount = 0
    var deferInterruptCompletion = false
    var autoExitOnSighup = false

    func startShell(executable _: String, workingDirectory _: String) throws {
        isShellReady = true
        onShellState?(true, 0)
    }

    func execute(command _: String, workingDirectory _: String) throws {
        executeCount += 1
        isShellReady = false
        onShellState?(false, nil)
    }

    func interrupt() -> Bool {
        interruptCalled = true
        if !deferInterruptCompletion {
            isShellReady = true
            onShellState?(true, 130)
        }
        return true
    }

    func start(executable _: String, arguments _: [String], loginName _: String, workingDirectory _: String) throws {}
    func clearTerminal() { outputText = "" }
    func signalProcessGroups(_ signal: Int32) -> Bool {
        if autoExitOnSighup && signal == SIGHUP {
            ownedProcessIDs = []
            onExit?(0)
        }
        return true
    }
    func recentOutputText() -> String { outputText }
}

private struct FakeControlShellProvider: ProjectRunShellProviding {
    func defaultLoginShell() throws -> String { "/bin/zsh" }
}

@MainActor
private struct FakeControlScheduler: ProjectRunScheduling {
    func schedule(after _: Duration, _: @escaping () -> Void) {}
}
