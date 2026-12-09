import AppKit
import Combine
import Darwin
import SwiftTerm
import SwiftUI
import XCTest
@testable import DevEnv

@MainActor
final class ProjectRunSessionsTests: XCTestCase {

    func testAssociatedWebAddressCanUseBareHostAndExplicitScheme() {
        XCTAssertEqual(projectRunBrowserURL("localhost:3000")?.absoluteString, "https://localhost:3000")
        XCTAssertEqual(projectRunBrowserURL("http://localhost:3000")?.scheme, "http")
        XCTAssertNil(projectRunBrowserURL("   "))
    }

    func testTerminalUsesInstalledNerdFontForPromptIcons() throws {
        let promptIcons = ""
        guard NSFontManager.shared.availableFontFamilies.contains(where: { family in
            guard family.hasSuffix("Nerd Font Mono"), let font = NSFont(name: family, size: NSFont.systemFontSize) else { return false }
            return promptIcons.unicodeScalars.allSatisfy { font.coveredCharacterSet.contains($0) }
        }) else { throw XCTSkip("Requires an installed Nerd Font Mono with prompt icons") }

        let terminal = SwiftTermProjectRunEngine().terminal
        for scalar in promptIcons.unicodeScalars {
            XCTAssertTrue(terminal.font.coveredCharacterSet.contains(scalar), "Missing prompt icon: \(scalar)")
        }
    }

    func testPersistentTerminalSeparatesManualCommandsConfigurationRunsAndClosure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(id: "interactive", projectID: directory.path, name: "终端", command: "false", workingDirectory: ".")
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [configuration], projectRoots: [directory])
        let coordinator = fixture.coordinator
        XCTAssertEqual(coordinator.openTerminal(configuration), .started)
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        let engine = try XCTUnwrap(fixture.factory.engines.first)
        XCTAssertEqual(session.state, .ready)
        XCTAssertTrue(session.hasTerminal)
        XCTAssertNil(session.activeExecution)
        XCTAssertEqual(coordinator.sessionSummary.ready, 1)
        XCTAssertTrue(coordinator.canStopBatch(in: [configuration]))

        engine.onShellState?(false, nil)
        XCTAssertEqual(session.state, .running)
        XCTAssertFalse(coordinator.canStartBatch(in: [configuration]))
        engine.prompt(exitCode: 9)
        XCTAssertNil(session.failureMessage)
        XCTAssertNil(session.lastExitCode)

        engine.returnsToPromptOnInterrupt = true
        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)
        XCTAssertEqual(engine.commands.count, 1)
        engine.prompt(exitCode: 7)
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(session.lastExitCode, 7)
        XCTAssertEqual(session.failureMessage, "命令以状态码 7 退出")
        XCTAssertNil(session.activeExecution)

        coordinator.restart(configuration, projectRoot: directory.path)
        XCTAssertEqual(engine.launches.count, 1, "重启必须复用原 Shell")
        XCTAssertEqual(engine.commands.count, 2)
        XCTAssertEqual(session.state.stopActionTitle, "停止")
        XCTAssertEqual(session.state.stopActionSymbol, "stop.fill")
        coordinator.stopOrCloseTerminal(configurationID: configuration.id)
        XCTAssertEqual(session.state, .ready)
        XCTAssertFalse(session.isClosing)
        XCTAssertNotNil(coordinator.session(for: configuration.id))
        XCTAssertNil(session.failureMessage)
        XCTAssertFalse(engine.signals.contains(SIGTERM))
        XCTAssertFalse(engine.signals.contains(SIGKILL))

        XCTAssertEqual(session.state.stopActionTitle, "关闭")
        XCTAssertEqual(session.state.stopActionSymbol, "xmark")
        coordinator.stopOrCloseTerminal(configurationID: configuration.id)
        XCTAssertTrue(session.isClosing)
        while !fixture.scheduler.actions.isEmpty { fixture.scheduler.runNext() }
        XCTAssertTrue(engine.signals.contains(SIGKILL))
        XCTAssertNil(coordinator.session(for: configuration.id))
    }

    func testRestartTimeoutNeverInjectsIntoAnUnresponsiveCommand() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(id: "unresponsive", projectID: directory.path, name: "终端", command: "read value", workingDirectory: ".")
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [configuration], projectRoots: [directory])
        XCTAssertEqual(fixture.coordinator.run(configuration, projectRoot: directory.path), .started)
        let engine = try XCTUnwrap(fixture.factory.engines.first)
        let session = try XCTUnwrap(fixture.coordinator.session(for: configuration.id))
        fixture.coordinator.restart(configuration, projectRoot: directory.path)
        while !fixture.scheduler.actions.isEmpty { fixture.scheduler.runNext() }
        XCTAssertEqual(engine.commands.count, 1)
        XCTAssertEqual(engine.signals, [SIGINT])
        XCTAssertEqual(session.state, .restartFailed("中断未完成，未发送配置命令"))
        engine.prompt(exitCode: 130)
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(engine.commands.count, 1, "超时后收到提示符也不得恢复已取消的重启")
    }

    func testBatchStopPreservesStartingExecutionIdentityAndDoesNotInterruptLaterManualCommands() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(id: "starting", projectID: directory.path, name: "终端", command: "sleep 30", workingDirectory: ".")
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [configuration], projectRoots: [directory])
        fixture.factory.becomesReadyOnStart = false
        XCTAssertEqual(fixture.coordinator.run(configuration, projectRoot: directory.path), .started)
        let session = try XCTUnwrap(fixture.coordinator.session(for: configuration.id))
        let engine = try XCTUnwrap(fixture.factory.engines.first)
        let executionID = try XCTUnwrap(session.activeExecution?.id)
        var intent = fixture.coordinator.makeBatchStopIntent(in: [configuration])
        engine.prompt(exitCode: 0)
        XCTAssertEqual(session.activeExecution?.id, executionID)
        fixture.coordinator.submitBatchStop(try XCTUnwrap(intent))
        XCTAssertEqual(engine.signals, [SIGINT])

        engine.prompt(exitCode: 130)
        intent = fixture.coordinator.makeBatchStopIntent(in: [configuration])
        engine.isShellReady = false
        engine.onShellState?(false, nil)
        fixture.coordinator.submitBatchStop(try XCTUnwrap(intent))
        XCTAssertEqual(engine.signals, [SIGINT], "冻结的就绪会话不能中断后来输入的新命令")
        XCTAssertEqual(session.state, .running)
    }

    func testBatchCloseRequiresOnlyReadyTargetsAndSkipsLaterActivity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configurations = ["first", "second", "outside", "inactive"].map {
            ProjectRunConfiguration(id: $0, projectID: directory.path, name: $0, command: "sleep 30", workingDirectory: ".")
        }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: configurations, projectRoots: [directory])
        let coordinator = fixture.coordinator
        let scope = [configurations[0], configurations[1], configurations[1], configurations[3]]
        XCTAssertFalse(coordinator.canCloseBatch(in: []))
        XCTAssertFalse(coordinator.canCloseBatch(in: scope))
        XCTAssertEqual(coordinator.openTerminal(configurations[0]), .started)
        XCTAssertEqual(coordinator.run(configurations[1]), .started)
        XCTAssertEqual(coordinator.run(configurations[2]), .started)
        XCTAssertFalse(coordinator.canCloseBatch(in: scope))
        var intent = coordinator.makeBatchStopIntent(in: scope, closeReadyTerminals: true)
        XCTAssertEqual(intent?.closesTerminals, false)

        fixture.factory.engines[1].prompt(exitCode: 0)
        XCTAssertTrue(coordinator.canCloseBatch(in: scope), "未启动配置和筛选范围外的运行不影响全部关闭")
        intent = coordinator.makeBatchStopIntent(in: scope, closeReadyTerminals: true)
        XCTAssertEqual(intent?.closesTerminals, true)
        XCTAssertEqual(intent?.executionIDs.count, 2)
        XCTAssertTrue(fixture.factory.engines.allSatisfy { $0.signals.isEmpty })

        intent = coordinator.makeBatchStopIntent(in: scope, closeReadyTerminals: true)
        let firstEngine = fixture.factory.engines[0]
        firstEngine.isShellReady = false
        firstEngine.onShellState?(false, nil)
        firstEngine.prompt(exitCode: 0)
        coordinator.submitBatchStop(try XCTUnwrap(intent))
        while !fixture.scheduler.actions.isEmpty { fixture.scheduler.runNext() }
        XCTAssertNil(coordinator.session(for: configurations[1].id))
        XCTAssertTrue(fixture.factory.engines[1].signals.contains(SIGKILL))
        XCTAssertEqual(coordinator.session(for: configurations[0].id)?.state, .ready)
        XCTAssertTrue(firstEngine.signals.isEmpty, "提交前出现过新命令的终端不能被旧关闭请求关闭")
        XCTAssertEqual(coordinator.session(for: configurations[2].id)?.state, .running)
        XCTAssertTrue(fixture.factory.engines[2].signals.isEmpty)

        coordinator.stopBatch(in: scope, closeReadyTerminals: true)
        while !fixture.scheduler.actions.isEmpty { fixture.scheduler.runNext() }
        XCTAssertNil(coordinator.session(for: configurations[0].id))
        XCTAssertFalse(coordinator.canStopBatch(in: scope))
        XCTAssertFalse(coordinator.canCloseBatch(in: scope))
    }

    func testUnsupportedShellFailsExplicitlyInsteadOfGuessingPromptReadiness() {
        XCTAssertThrowsError(try ProjectRunShellIntegration(executable: "/bin/ksh")) {
            XCTAssertEqual($0 as? ProjectRunLaunchError, .unsupportedInteractiveShell("ksh"))
        }
    }

    func testCommandScriptPrependsProjectEnvironmentInjection() {
        XCTAssertEqual(ProjectRunCommandScript.compose(command: "npm run dev", environmentInjection: nil), "npm run dev")
        XCTAssertEqual(ProjectRunCommandScript.compose(command: "npm run dev", environmentInjection: "   "), "npm run dev")
        XCTAssertEqual(
            ProjectRunCommandScript.compose(command: "npm run dev", environmentInjection: "  source .env\n"),
            "source .env\nnpm run dev"
        )
    }

    func testProjectEnvironmentInjectionRunsBeforeConfigurationCommand() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(
            id: "injected",
            projectID: directory.path,
            name: "服务",
            command: "npm run dev",
            workingDirectory: "."
        )
        let fixture = try ProjectRunTestFixture(
            directory: directory,
            configurations: [configuration],
            projectRoots: [directory],
            projectEnvironmentInjections: [directory: "source .env"]
        )
        XCTAssertEqual(fixture.coordinator.run(configuration), .started)
        let engine = try XCTUnwrap(fixture.factory.engines.first)
        XCTAssertEqual(engine.commands.count, 1)
        XCTAssertEqual(engine.commands.first?.command, "source .env\nnpm run dev")
        XCTAssertEqual(engine.commands.first?.workingDirectory, directory.path)
    }

    func testKeyboardInterruptCancelsRestartAndIsNotReportedAsCommandFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(id: "keyboard", projectID: directory.path, name: "终端", command: "sleep 30", workingDirectory: ".")
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [configuration], projectRoots: [directory])
        XCTAssertEqual(fixture.coordinator.run(configuration), .started)
        let engine = try XCTUnwrap(fixture.factory.engines.first)
        fixture.coordinator.restart(configuration)
        engine.onUserInterrupt?()
        engine.prompt(exitCode: 130)
        while !fixture.scheduler.actions.isEmpty { fixture.scheduler.runNext() }
        XCTAssertEqual(engine.commands.count, 1)
        XCTAssertEqual(engine.signals, [SIGINT], "键盘已经发送 Ctrl+C，协调器不能再次发送")
        XCTAssertEqual(fixture.coordinator.session(for: configuration.id)?.state, .ready)
        XCTAssertNil(fixture.coordinator.session(for: configuration.id)?.failureMessage)
    }

    func testRealInteractiveShellsPreserveEnvironmentAndWaitForPromptAfterInterrupt() async throws {
        for shell in ["/bin/zsh", "/bin/bash", "/bin/sh"] {
            let engine = SwiftTermProjectRunEngine()
            defer { _ = engine.signalProcessGroups(SIGKILL) }
            var codes: [Int32] = []
            var keyboardInterrupts = 0
            engine.onUserInterrupt = { keyboardInterrupts += 1 }
            engine.onShellState = { ready, code in if ready, let code { codes.append(code) } }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shell-'\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try engine.startShell(executable: shell, workingDirectory: directory.path)
            try await waitForTerminal("\(shell) startup", engine: engine) { engine.isShellReady }

            let input = "export DEVENV_TEST_VALUE=retained; cd /tmp\n"
            engine.terminal.send(source: engine.terminal, data: Array(input.utf8)[...])
            try await waitForTerminal("\(shell) prompt \(codes.count)", engine: engine) { engine.isShellReady && codes.count >= 2 }
            try engine.execute(command: "printf 'ENV:%s\\nDIR:%s\\n' \"$DEVENV_TEST_VALUE\" \"$PWD\"; false", workingDirectory: directory.path)
            try await waitForTerminal("\(shell) prompt \(codes.count)", engine: engine) { engine.isShellReady && codes.count >= 3 }
            XCTAssertEqual(codes.last, 1, shell)
            let output = String(decoding: engine.terminal.terminal.getBufferAsData(), as: UTF8.self)
            XCTAssertTrue(output.contains("ENV:retained"), "\(shell): \(output)")
            XCTAssertTrue(output.contains("DIR:\(directory.path)"), "\(shell): \(output)")

            try engine.execute(command: "read value", workingDirectory: directory.path)
            XCTAssertFalse(engine.isShellReady)
            XCTAssertThrowsError(try engine.execute(command: "echo MUST_NOT_RUN", workingDirectory: directory.path))
            try await Task.sleep(for: .milliseconds(150))
            engine.terminal.send(source: engine.terminal, data: [3][...])
            try await waitForTerminal("\(shell) prompt \(codes.count)", engine: engine) { engine.isShellReady && codes.count >= 4 }
            XCTAssertEqual(keyboardInterrupts, 1)
            XCTAssertTrue(engine.terminal.process.running, shell)
            try engine.execute(command: "printf 'AFTER_INTERRUPT\\n'", workingDirectory: directory.path)
            try await waitForTerminal("\(shell) prompt \(codes.count)", engine: engine) { engine.isShellReady && codes.count >= 5 }
            XCTAssertTrue(String(decoding: engine.terminal.terminal.getBufferAsData(), as: UTF8.self).contains("AFTER_INTERRUPT"))

            try engine.execute(command: #"/bin/sh -c 'trap "" INT; printf "IGNORING_INTERRUPT\n"; read value'"#, workingDirectory: directory.path)
            try await waitForTerminal("\(shell) ignoring SIGINT", engine: engine) {
                String(decoding: engine.terminal.terminal.getBufferAsData(), as: UTF8.self).contains("IGNORING_INTERRUPT")
            }
            XCTAssertTrue(engine.interrupt())
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertFalse(engine.isShellReady)
            XCTAssertThrowsError(try engine.execute(command: "echo MUST_NOT_RUN", workingDirectory: directory.path))
        }
    }

    private func waitForTerminal(_ label: String, engine: SwiftTermProjectRunEngine, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        guard condition() else { throw NSError(domain: "\(label): \(String(decoding: engine.terminal.terminal.getBufferAsData(), as: UTF8.self))", code: 1) }
    }

    func testWorkspaceMovesPreserveSessionsAndSubmittedRestartsButRejectLaterInvalidStarts() throws {
        for moveProject in [true, false] {
            for includeRelated in [true, false] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: root) }
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let configuration = ProjectRunConfiguration(id: "run", projectID: root.path, name: "服务", command: "sleep 30", workingDirectory: ".")
                let sibling = ProjectRunConfiguration(id: "sibling", projectID: root.path, name: "后台", command: "worker", workingDirectory: "")
                let fixture = try ProjectRunTestFixture(directory: root, configurations: [configuration, sibling], projectRoots: [root])
                let target = try XCTUnwrap(fixture.projectsModel.createWorkspace(name: "目标"))
                XCTAssertTrue(fixture.projectsModel.selectWorkspace(configuration.workspaceID))
                let coordinator = fixture.coordinator
                XCTAssertEqual(coordinator.run(configuration, projectRoot: root.path), .started)
                XCTAssertEqual(coordinator.run(sibling, projectRoot: root.path), .started)
                let session = try XCTUnwrap(coordinator.session(for: configuration.id))
                let siblingSession = try XCTUnwrap(coordinator.session(for: sibling.id))
                let execution = session.activeExecution
                let siblingExecution = siblingSession.activeExecution
                let engine = fixture.factory.engines[0]
                let terminal = engine.terminalView
                coordinator.restart(configuration, projectRoot: root.path)
                let signals = engine.signals
                let selection: WorkspaceMoveTarget = moveProject ? .project(root.path) : .configuration(configuration.id)
                let beforeMove = fixture.projectsModel.document
                try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
                let failed = coordinator.move(selection, to: target.id, includingRelated: includeRelated)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
                XCTAssertFalse(failed)
                XCTAssertEqual(fixture.projectsModel.document, beforeMove)
                XCTAssertTrue(coordinator.move(selection, to: target.id, includingRelated: includeRelated))
                XCTAssertEqual(fixture.projectsModel.currentWorkspace.id, configuration.workspaceID)
                XCTAssertEqual(session.state, .restarting)
                XCTAssertTrue(coordinator.session(for: configuration.id) === session)
                XCTAssertTrue(session.terminalView === terminal)
                XCTAssertEqual(session.activeExecution, execution)
                XCTAssertEqual(siblingSession.activeExecution, siblingExecution)
                XCTAssertTrue(fixture.factory.engines[1].signals.isEmpty)
                XCTAssertEqual(engine.signals, signals)
                XCTAssertEqual(engine.launches.count, 1)
                let moved = try XCTUnwrap(coordinator.runConfigurations().first { $0.id == configuration.id })
                XCTAssertEqual(moved.workspaceID, !moveProject || includeRelated ? target.id : configuration.workspaceID)
                XCTAssertEqual(coordinator.runConfigurations(workspaceID: target.id).count, includeRelated ? 2 : (moveProject ? 0 : 1))
                engine.prompt(exitCode: 130)
                XCTAssertEqual(session.state, .running)
                XCTAssertEqual(engine.launches.count, 1)
                XCTAssertEqual(engine.commands.count, 2)
                XCTAssertNotEqual(session.activeExecution?.id, execution?.id)
                XCTAssertTrue(session.terminalView === terminal)
                if !includeRelated {
                    coordinator.restart(moved, projectRoot: root.path)
                    XCTAssertEqual(engine.launches.count, 1)
                    XCTAssertTrue(coordinator.batchStartCandidates(in: [moved]).isEmpty)
                }
                coordinator.stop(configurationID: moved.id)
                engine.prompt(exitCode: 130)
                XCTAssertEqual(session.state, .ready)
                if !includeRelated {
                    guard case .rejected = coordinator.run(moved) else { return XCTFail("失效关联不能再次启动") }
                    XCTAssertEqual(engine.launches.count, 1)
                } else {
                    XCTAssertEqual(coordinator.run(moved), .started)
                }
            }
        }
    }

    func testMovingIndependentConfigurationAndRepeatedMovesKeepFrozenRestartDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let independent = ProjectRunConfiguration(id: "independent", name: "独立", command: "pwd", workingDirectory: root.path)
        let fixture = try ProjectRunTestFixture(directory: root, configurations: [independent], projectRoots: [])
        let target = try XCTUnwrap(fixture.projectsModel.createWorkspace(name: "目标"))
        let coordinator = fixture.coordinator
        XCTAssertEqual(coordinator.run(independent), .started)
        coordinator.restart(independent)
        XCTAssertTrue(coordinator.move(.configuration(independent.id), to: target.id, includingRelated: true))
        XCTAssertTrue(coordinator.move(.configuration(independent.id), to: independent.workspaceID, includingRelated: true))
        fixture.factory.engines[0].prompt(exitCode: 130)
        XCTAssertEqual(coordinator.session(for: independent.id)?.state, .running)
        XCTAssertEqual(fixture.factory.engines.first?.commands.count, 2)
        XCTAssertEqual(fixture.factory.engines.first?.commands.last?.workingDirectory, root.path)
    }
    func testWorkspaceRunFiltersPreserveLifecycleAndSearchProjectNames() {
        var configuration = ProjectRunConfiguration(name: "Web 前端", command: "npm run dev", workingDirectory: "")
        let cases: [(ProjectRunSessionState, Set<RunListStatusFilter>)] = [
            (.inactive, [.all, .inactive]),
            (.starting, [.all, .active]),
            (.running, [.all, .active]),
            (.stopping, [.all, .active]),
            (.restarting, [.all, .active]),
            (.stopFailed("busy"), [.all, .active, .failed]),
            (.restartFailed("busy"), [.all, .active, .failed]),
            (.stopped(0), [.all, .ended]),
            (.exited(0), [.all, .ended]),
            (.exited(1), [.all, .failed]),
            (.launchFailed("missing directory"), [.all, .failed]),
        ]
        for (state, expected) in cases {
            for filter in RunListStatusFilter.allCases {
                XCTAssertEqual(filter.includes(configuration, state: state, searchText: "", projectTitle: "收付宝"), expected.contains(filter))
            }
        }
        for query in [" web ", "NPM", "收付宝", "  "] {
            XCTAssertTrue(RunListStatusFilter.all.includes(configuration, state: .inactive, searchText: query, projectTitle: "收付宝"))
        }
        XCTAssertFalse(RunListStatusFilter.all.includes(configuration, state: .inactive, searchText: "不存在", projectTitle: "收付宝"))
        configuration.isEnabled = false
        for filter in RunListStatusFilter.allCases {
            XCTAssertEqual(filter.includes(configuration, state: .exited(1), searchText: "", projectTitle: "收付宝"), filter == .all || filter == .disabled)
        }
    }

    func testRunSearchMatchesAllSevenFieldsAndMultiTokenAnd() {
        let configuration = ProjectRunConfiguration(
            name: "巨航 Web 前端",
            command: "NODE_OPTIONS=--use-system-ca VITE_APP_DOMAIN=https://127.0.0.1:3060\nbun run dev --port 3061",
            workingDirectory: "apps/web-admin",
            webURL: "http://127.0.0.1:3061/login"
        )
        let projectTitle = "jh_web_admin"
        let projectPath = "/Users/dev/projects/juhang-portal"
        let ports = [3061, 24678]

        let matchingQueries = [
            "巨航",                     // name
            "前端",                     // name
            "巨航 前端",                // multi-token within name
            "  巨航\u{3000}前端  ",     // full-width space + leading/trailing whitespace
            "bun",                     // command
            "jh_web",                  // projectTitle
            "juhang-portal",           // projectPath
            "apps/web-admin",          // workingDirectory
            "login",                   // webURL
            "24678",                   // live listening port
            "巨航 3061",                // cross-field multi-token (name + port/command/url)
            "web juhang-portal 24678", // 3-token cross-field AND
            "   ",                     // whitespace-only matches all
        ]
        for query in matchingQueries {
            XCTAssertTrue(
                RunListStatusFilter.all.includes(
                    configuration,
                    state: .running,
                    searchText: query,
                    projectTitle: projectTitle,
                    projectPath: projectPath,
                    ports: ports
                ),
                "预期查询「\(query)」应命中"
            )
        }

        let nonMatchingQueries = [
            "巨航 后端",
            "巨航 9999",
            "web nonexistent",
        ]
        for query in nonMatchingQueries {
            XCTAssertFalse(
                RunListStatusFilter.all.includes(
                    configuration,
                    state: .running,
                    searchText: query,
                    projectTitle: projectTitle,
                    projectPath: projectPath,
                    ports: ports
                ),
                "预期查询「\(query)」不应命中"
            )
        }

        // 状态筛选与多词搜索组合生效。
        XCTAssertTrue(
            RunListStatusFilter.active.includes(
                configuration,
                state: .running,
                searchText: "巨航 24678",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports
            )
        )
        XCTAssertFalse(
            RunListStatusFilter.inactive.includes(
                configuration,
                state: .running,
                searchText: "巨航 24678",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports
            )
        )
    }

    func testRunSearchHiddenMatchHintOnlyAppearsForHiddenFields() {
        let configuration = ProjectRunConfiguration(
            name: "巨航 Web 前端",
            command: "NODE_OPTIONS=--use-system-ca VITE_APP_DOMAIN=https://127.0.0.1:3060\nbun run dev --port 3061",
            workingDirectory: "apps/web-admin",
            webURL: "http://127.0.0.1:8088/dashboard"
        )
        let projectTitle = "jh_web_admin"
        let projectPath = "/Users/dev/workspace/juhang-portal"
        let ports = [3061, 24678]

        // 空查询无提示。
        XCTAssertNil(
            RunSearchMatcher.hiddenMatchHint(
                for: configuration,
                searchText: "   ",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports,
                detailColumnCount: 1
            )
        )

        // 命中可见名称列：无需提示。
        XCTAssertNil(
            RunSearchMatcher.hiddenMatchHint(
                for: configuration,
                searchText: "巨航 前端",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports,
                detailColumnCount: 1
            )
        )

        // detailColumnCount == 1 时项目列可见，命中项目名无需提示；detailColumnCount == 0 时项目列隐藏，提示命中项目。
        XCTAssertNil(
            RunSearchMatcher.hiddenMatchHint(
                for: configuration,
                searchText: "jh_web",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports,
                detailColumnCount: 1
            )
        )
        let hiddenProjectHint = RunSearchMatcher.hiddenMatchHint(
            for: configuration,
            searchText: "jh_web",
            projectTitle: projectTitle,
            projectPath: projectPath,
            ports: ports,
            detailColumnCount: 0
        )
        XCTAssertEqual(hiddenProjectHint?.field, .projectTitle)
        XCTAssertEqual(hiddenProjectHint?.label, "命中项目")

        // detailColumnCount == 1 时命令列隐藏，搜 "APP" 仅由命令环境变量命中 -> 展示命中命令提示；
        // detailColumnCount == 2 时命令列可见 -> 不再展示提示。
        let hiddenCommandHint = RunSearchMatcher.hiddenMatchHint(
            for: configuration,
            searchText: "app",
            projectTitle: projectTitle,
            projectPath: projectPath,
            ports: ports,
            detailColumnCount: 1
        )
        XCTAssertEqual(hiddenCommandHint?.field, .command)
        XCTAssertEqual(hiddenCommandHint?.label, "命中命令")
        XCTAssertTrue(hiddenCommandHint?.snippet.localizedCaseInsensitiveContains("APP") == true)
        XCTAssertFalse(hiddenCommandHint?.snippet.contains("\n") == true)
        XCTAssertNil(
            RunSearchMatcher.hiddenMatchHint(
                for: configuration,
                searchText: "app",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports,
                detailColumnCount: 2
            )
        )

        // 端口列在 detailColumnCount == 2 时隐藏，在 3 时可见。
        let hiddenPortHint = RunSearchMatcher.hiddenMatchHint(
            for: configuration,
            searchText: "24678",
            projectTitle: projectTitle,
            projectPath: projectPath,
            ports: ports,
            detailColumnCount: 2
        )
        XCTAssertEqual(hiddenPortHint?.field, .ports)
        XCTAssertEqual(hiddenPortHint?.label, "命中端口")
        XCTAssertNil(
            RunSearchMatcher.hiddenMatchHint(
                for: configuration,
                searchText: "24678",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports,
                detailColumnCount: 3
            )
        )

        // webURL、workingDirectory、projectPath 始终不在列表列中，均应返回对应提示。
        XCTAssertEqual(
            RunSearchMatcher.hiddenMatchHint(
                for: configuration,
                searchText: "8088",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports,
                detailColumnCount: 3
            )?.field,
            .webURL
        )
        XCTAssertEqual(
            RunSearchMatcher.hiddenMatchHint(
                for: configuration,
                searchText: "apps/web-admin",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports,
                detailColumnCount: 3
            )?.field,
            .workingDirectory
        )
        XCTAssertEqual(
            RunSearchMatcher.hiddenMatchHint(
                for: configuration,
                searchText: "juhang-portal",
                projectTitle: projectTitle,
                projectPath: projectPath,
                ports: ports,
                detailColumnCount: 3
            )?.field,
            .projectPath
        )
    }

    func testRunSuggestionSearchAndActiveFilterSummary() {
        let suggestion = ProjectRunSuggestion(
            projectID: "proj-1",
            name: "Node.js · dev:h5",
            command: "pnpm run dev:h5",
            workingDirectory: "packages/mobile",
            sourceIdentity: "packages/mobile/package.json#scripts.dev:h5",
            sourceDescription: "package.json"
        )

        XCTAssertTrue(RunSearchMatcher.matchesSuggestion(suggestion, searchText: "", projectTitle: "jh_app"))
        XCTAssertTrue(RunSearchMatcher.matchesSuggestion(suggestion, searchText: "pnpm h5", projectTitle: "jh_app"))
        XCTAssertTrue(RunSearchMatcher.matchesSuggestion(suggestion, searchText: "jh_app mobile", projectTitle: "jh_app"))
        XCTAssertTrue(
            RunSearchMatcher.matchesSuggestion(
                suggestion,
                searchText: "dev juhang",
                projectTitle: "jh_app",
                projectPath: "/Users/dev/juhang/jh_app"
            )
        )
        XCTAssertFalse(RunSearchMatcher.matchesSuggestion(suggestion, searchText: "flask", projectTitle: "jh_app"))
        XCTAssertFalse(RunSearchMatcher.matchesSuggestion(suggestion, searchText: "pnpm backend", projectTitle: "jh_app"))

        XCTAssertEqual(
            RunSearchMatcher.activeFilterSummary(
                searchText: "  巨航 前端 ",
                statusFilter: .active,
                projectTitle: "jh_app"
            ),
            "关键词「巨航 前端」 · 状态「活动运行」 · 项目「jh_app」"
        )
        XCTAssertEqual(
            RunSearchMatcher.activeFilterSummary(
                searchText: "",
                statusFilter: .all,
                projectTitle: nil
            ),
            ""
        )
    }

    @MainActor
    func testTerminalContainerDoesNotStealFocusFromActiveTextInputOrWhenAutoFocusDisabled() {
        final class FocusableTerminalStub: NSView {
            override var acceptsFirstResponder: Bool { true }
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let rootView = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        window.contentView = rootView

        let searchField = NSTextField(frame: NSRect(x: 12, y: 316, width: 200, height: 28))
        rootView.addSubview(searchField)

        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(searchField))
        let fieldEditor = window.firstResponder
        XCTAssertTrue(fieldEditor is NSText, "NSTextField 激活后 firstResponder 应为文本字段编辑器")
        XCTAssertFalse(ProjectTerminalContainerView.shouldStealFocus(from: fieldEditor))
        XCTAssertFalse(ProjectTerminalContainerView.shouldStealFocus(from: searchField))
        XCTAssertTrue(ProjectTerminalContainerView.shouldStealFocus(from: nil))
        XCTAssertTrue(ProjectTerminalContainerView.shouldStealFocus(from: window))
        defer { window.close() }

        // 场景 1：搜索框正在输入时，新建终端容器（即使 autoFocus == true）也不得抢走焦点。
        let firstTerminal = FocusableTerminalStub(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let firstContainer = ProjectTerminalContainerView(frame: NSRect(x: 240, y: 20, width: 320, height: 240))
        firstContainer.mount(firstTerminal, adopting: true, autoFocus: true)
        rootView.addSubview(firstContainer)
        rootView.layoutSubtreeIfNeeded()
        XCTAssertTrue(firstTerminal.superview === firstContainer, "终端视图仍应正常挂载显示")
        XCTAssertTrue(window.firstResponder === fieldEditor, "搜索框编辑态不得被终端抢走焦点")

        // 场景 2：无文本输入但显式 autoFocus == false（例如平铺卡片或搜索聚焦态）时不得抢焦。
        XCTAssertTrue(window.makeFirstResponder(nil))
        let secondTerminal = FocusableTerminalStub(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let secondContainer = ProjectTerminalContainerView(frame: NSRect(x: 240, y: 20, width: 320, height: 240))
        secondContainer.mount(secondTerminal, adopting: true, autoFocus: false)
        rootView.addSubview(secondContainer)
        rootView.layoutSubtreeIfNeeded()
        XCTAssertTrue(secondTerminal.superview === secondContainer)
        XCTAssertFalse(window.firstResponder === secondTerminal, "autoFocus == false 时不得自动聚焦终端")

        // 场景 3：无文本编辑冲突且 autoFocus == true 时，正常聚焦终端。
        let thirdTerminal = FocusableTerminalStub(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let thirdContainer = ProjectTerminalContainerView(frame: NSRect(x: 240, y: 20, width: 320, height: 240))
        thirdContainer.mount(thirdTerminal, adopting: true, autoFocus: true)
        rootView.addSubview(thirdContainer)
        rootView.layoutSubtreeIfNeeded()
        XCTAssertTrue(thirdTerminal.superview === thirdContainer)
        XCTAssertTrue(window.firstResponder === thirdTerminal, "无文本输入冲突且允许自动聚焦时应聚焦终端")
    }

    func testAddingParentPreservesChildRunsAndDetachedDirectoriesAcrossReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: directory) }
        let parent = directory.appendingPathComponent("parent")
        let child = parent.appendingPathComponent("child")
        let scripts = child.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        let manifest = child.appendingPathComponent("package.json")
        try Data("{}".utf8).write(to: manifest)
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [child])
        let coordinator = fixture.coordinator
        let cases = [("", child.path), ("scripts", scripts.path), ("..", parent.path), (directory.path, directory.path)]
        let configurations = try cases.enumerated().map { index, entry in
            try XCTUnwrap(coordinator.createRunConfiguration(
                projectID: child.path, name: "运行 \(index)", command: "pwd", workingDirectory: entry.0,
                sourceIdentity: "source-\(index)", sourceProjectID: child.path
            ))
        }
        XCTAssertEqual(coordinator.run(configurations[0]), .started)
        let execution = try XCTUnwrap(coordinator.session(for: configurations[0].id)?.activeExecution)

        let before = fixture.projectsModel.document
        let recordsFile = directory.appendingPathComponent("records.json")
        try FileManager.default.removeItem(at: recordsFile)
        try FileManager.default.createDirectory(at: recordsFile, withIntermediateDirectories: false)
        fixture.projectsModel.addDirect([parent])
        XCTAssertEqual(fixture.projectsModel.document, before)
        XCTAssertNotNil(fixture.projectsModel.operationError)
        try FileManager.default.removeItem(at: recordsFile)
        try fixture.store.save(before)

        fixture.projectsModel.addDirect([parent])
        XCTAssertFalse(fixture.projectsModel.records.contains { $0.id == child.path })
        XCTAssertTrue(fixture.projectsModel.ignoredProjects.isEmpty)
        XCTAssertEqual(coordinator.session(for: configurations[0].id)?.activeExecution, execution)
        let reloaded = ProjectsViewModel(store: fixture.store)
        let factory = FakeProjectRunEngineFactory()
        let restoredCoordinator = ProjectRunCoordinator(
            projectsModel: reloaded, makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"), scheduler: FakeProjectRunScheduler()
        )
        for (configuration, entry) in zip(configurations, cases) {
            var retained = try XCTUnwrap(restoredCoordinator.runConfigurations().first { $0.id == configuration.id })
            XCTAssertEqual(retained.deletedProjectTitle, "child")
            XCTAssertEqual(retained.deletedProjectPath, child.path)
            XCTAssertEqual(retained.workingDirectory, entry.1)
            XCTAssertEqual(retained.sourceIdentity, configuration.sourceIdentity)
            XCTAssertEqual(retained.sourceProjectID, configuration.sourceProjectID)
            XCTAssertEqual(restoredCoordinator.run(retained), .rejected(ProjectRunConfigurationError.projectNotFound.localizedDescription))
            retained.projectID = nil
            XCTAssertTrue(restoredCoordinator.updateRunConfiguration(
                retained, name: retained.name, command: retained.command, workingDirectory: retained.workingDirectory
            ))
            let detached = try XCTUnwrap(restoredCoordinator.runConfigurations().first { $0.id == configuration.id })
            XCTAssertEqual(restoredCoordinator.run(detached), .started)
            XCTAssertEqual(restoredCoordinator.session(for: detached.id)?.activeExecution?.workingDirectory, entry.1)
            XCTAssertEqual(factory.engines.last?.launches.last?.workingDirectory, entry.1)
        }
        XCTAssertEqual(try Data(contentsOf: manifest), Data("{}".utf8))
    }

    func testProjectRemovalCannotInterruptAnAlreadyStoppingConfigurationDeletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [directory])
        let coordinator = fixture.coordinator
        let configuration = try XCTUnwrap(coordinator.createRunConfiguration(
            projectID: directory.path, name: "删除", command: "pwd", workingDirectory: ""
        ))
        XCTAssertEqual(coordinator.run(configuration), .started)
        coordinator.stop(configurationID: configuration.id)
        coordinator.requestDeletion(configurationID: configuration.id)
        coordinator.confirmDeletion()
        XCTAssertNil(coordinator.removeProjects(projectIDs: [directory.path]))
        while !fixture.scheduler.actions.isEmpty { fixture.scheduler.runNext() }
        XCTAssertNil(coordinator.activeDeletion)
        XCTAssertTrue(coordinator.runConfigurations().isEmpty)
        XCTAssertEqual(fixture.projectsModel.records.count, 1)
    }

    func testDeletionSaveFailureRetainsRecordsAndCanRetryWithoutRestartingProcesses() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [directory])
        let coordinator = fixture.coordinator
        let configuration = try XCTUnwrap(coordinator.createRunConfiguration(name: "保存失败", command: "pwd", workingDirectory: ""))
        XCTAssertEqual(coordinator.run(configuration), .started)
        let before = fixture.projectsModel.document
        let records = directory.appendingPathComponent("records.json")
        try FileManager.default.removeItem(at: records)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: false)
        coordinator.requestDeletion(workspaceID: Workspace.defaultWorkspace.id)
        coordinator.confirmDeletion()
        fixture.scheduler.runNext()
        fixture.scheduler.runNext()
        XCTAssertEqual(fixture.projectsModel.document, before)
        XCTAssertNotNil(coordinator.deletionError)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .stopped(137))
        try FileManager.default.removeItem(at: records)
        coordinator.requestDeletion(workspaceID: Workspace.defaultWorkspace.id)
        coordinator.confirmDeletion()
        XCTAssertNil(coordinator.deletionError)
        XCTAssertTrue(try fixture.store.load().workspaces.isEmpty)
        XCTAssertEqual(fixture.factory.engines[0].launches.count, 1)
    }

    func testDeletionRejectsReplacementExecutionAndCancelsPendingRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [])
        let coordinator = fixture.coordinator
        let configuration = try XCTUnwrap(coordinator.createRunConfiguration(name: "替代执行", command: "pwd", workingDirectory: ""))
        XCTAssertEqual(coordinator.run(configuration), .started)
        coordinator.requestDeletion(configurationID: configuration.id)
        coordinator.restart(configuration)
        fixture.factory.engines[0].prompt(exitCode: 130)
        fixture.factory.engines[0].ownedProcessIDs = [42]
        coordinator.confirmDeletion()
        XCTAssertNotNil(coordinator.deletionError)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .running)
        coordinator.restart(configuration)
        coordinator.requestDeletion(configurationID: configuration.id)
        coordinator.confirmDeletion()
        XCTAssertEqual(coordinator.run(configuration), .rejected("正在删除运行配置"))
        coordinator.restart(configuration)
        while !fixture.scheduler.actions.isEmpty { fixture.scheduler.runNext() }
        XCTAssertTrue(coordinator.runConfigurations().isEmpty)
        XCTAssertNil(coordinator.session(for: configuration.id))
        XCTAssertEqual(fixture.factory.engines[0].commands.count, 2)
    }

    func testWorkspaceDeletionFailureKeepsAllRecordsAndOtherWorkspaceRunThenRetries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [directory])
        let coordinator = fixture.coordinator
        let first = try XCTUnwrap(coordinator.createRunConfiguration(name: "一", command: "pwd", workingDirectory: directory.path))
        let second = try XCTUnwrap(coordinator.createRunConfiguration(name: "二", command: "pwd", workingDirectory: directory.path))
        let otherWorkspace = try XCTUnwrap(fixture.projectsModel.createWorkspace(name: "其他"))
        let other = try XCTUnwrap(coordinator.createRunConfiguration(name: "其他", command: "pwd", workingDirectory: directory.path))
        for configuration in [first, second, other] { XCTAssertEqual(coordinator.run(configuration), .started) }
        fixture.factory.engines[1].signalSucceeds = false
        coordinator.requestDeletion(workspaceID: Workspace.defaultWorkspace.id)
        coordinator.confirmDeletion()
        for _ in 0 ..< 4 { fixture.scheduler.runNext() }
        XCTAssertNotNil(coordinator.activeDeletion, "停止失败时应保持删除横幅并立即开放逃生选项")
        XCTAssertTrue(coordinator.canEscapeActiveDeletion)
        XCTAssertNotNil(coordinator.activeDeletionFailureMessage)
        XCTAssertEqual(coordinator.runConfigurations().count, 3)
        XCTAssertEqual(fixture.projectsModel.document.workspaces.count, 2)
        XCTAssertTrue(coordinator.session(for: second.id)?.state.isLive == true)
        XCTAssertTrue(fixture.factory.engines[2].signals.isEmpty)
        coordinator.cancelActiveDeletion()
        XCTAssertNil(coordinator.activeDeletion)
        fixture.factory.engines[1].signalSucceeds = true
        coordinator.requestDeletion(workspaceID: Workspace.defaultWorkspace.id)
        coordinator.confirmDeletion()
        for _ in 0 ..< 8 where coordinator.activeDeletion != nil { fixture.scheduler.runNext() }
        XCTAssertNil(coordinator.deletionError)
        XCTAssertEqual(coordinator.runConfigurations(), [other])
        XCTAssertEqual(fixture.projectsModel.document.workspaces, [otherWorkspace])
        XCTAssertEqual(coordinator.session(for: other.id)?.state, .running)
        XCTAssertTrue(fixture.factory.engines[2].signals.isEmpty)
        XCTAssertEqual(try fixture.store.load(), fixture.projectsModel.document)
    }

    func testDeletingLastWorkspacePreservesFilesAndRejectsStaleStarts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [directory])
        let file = directory.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: file)
        let coordinator = fixture.coordinator
        let configuration = try XCTUnwrap(coordinator.createRunConfiguration(name: "待删除", command: "pwd", workingDirectory: ""))
        let start = coordinator.makeBatchStartIntent(in: [configuration])
        coordinator.requestDeletion(workspaceID: Workspace.defaultWorkspace.id)
        coordinator.confirmDeletion()
        XCTAssertTrue(fixture.projectsModel.document.workspaces.isEmpty)
        XCTAssertTrue(fixture.projectsModel.records.isEmpty)
        XCTAssertEqual(try fixture.store.load().selectedWorkspaceID, "")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "keep")
        coordinator.submitBatchStart(start)
        XCTAssertNil(coordinator.session(for: configuration.id))
        XCTAssertNil(coordinator.createRunConfiguration(name: "无工作区", command: "pwd", workingDirectory: ""))
        fixture.projectsModel.addDirect([directory])
        XCTAssertTrue(fixture.projectsModel.records.isEmpty)
        XCTAssertNotNil(fixture.projectsModel.createWorkspace(name: "重新开始"))
        XCTAssertNotNil(coordinator.createRunConfiguration(name: "新配置", command: "pwd", workingDirectory: ""))
        XCTAssertEqual(try fixture.store.load(), fixture.projectsModel.document)
    }

    func testDeletionWaitsForSafeStopAndCancelDoesNothing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [])
        let coordinator = fixture.coordinator
        let configuration = try XCTUnwrap(coordinator.createRunConfiguration(name: "删除", command: "pwd", workingDirectory: ""))
        let sibling = try XCTUnwrap(coordinator.createRunConfiguration(name: "保留", command: "pwd", workingDirectory: ""))
        XCTAssertEqual(coordinator.run(configuration), .started)
        XCTAssertEqual(coordinator.run(sibling), .started)
        coordinator.requestDeletion(configurationID: configuration.id)
        coordinator.cancelDeletion()
        XCTAssertTrue(fixture.factory.engines[0].signals.isEmpty)
        XCTAssertEqual(Set(coordinator.runConfigurations().map(\.id)), [configuration.id, sibling.id])
        coordinator.requestDeletion(configurationID: configuration.id)
        coordinator.confirmDeletion()
        XCTAssertEqual(Set(coordinator.runConfigurations().map(\.id)), [configuration.id, sibling.id])
        fixture.scheduler.runNext()
        fixture.scheduler.runNext()
        XCTAssertEqual(coordinator.runConfigurations(), [sibling])
        XCTAssertNil(coordinator.session(for: configuration.id))
        XCTAssertEqual(try fixture.store.load().runConfigurations, [sibling])
        XCTAssertEqual(coordinator.session(for: sibling.id)?.state, .running)
        XCTAssertTrue(fixture.factory.engines[1].signals.isEmpty)
    }

    func testDetachingProjectPreservesDefaultAndRelativeWorkingDirectories() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [projectRoot])
        let coordinator = fixture.coordinator
        for (path, expected) in [("", projectRoot.path), ("..", directory.path)] {
            var configuration = try XCTUnwrap(coordinator.createRunConfiguration(projectID: projectRoot.path, name: "解除关联", command: "pwd", workingDirectory: path))
            configuration.projectID = nil
            XCTAssertTrue(coordinator.updateRunConfiguration(configuration, name: configuration.name, command: configuration.command, workingDirectory: path))
            let saved = try XCTUnwrap(coordinator.runConfigurations().first { $0.id == configuration.id })
            XCTAssertNil(saved.projectID)
            XCTAssertEqual(saved.workingDirectory, expected)
            XCTAssertEqual(coordinator.run(saved), .started)
            XCTAssertEqual(coordinator.session(for: saved.id)?.activeExecution?.workingDirectory, expected)
        }
    }

    func testLiveStaleAssociationCanBeEditedDetachedAndRelinkedWithoutChangingExecution() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [root])
        let model = fixture.projectsModel
        let coordinator = fixture.coordinator
        XCTAssertTrue(model.renameProject(root.path, title: "旧 API"))
        let run = try XCTUnwrap(coordinator.createRunConfiguration(
            projectID: root.path, name: "API", command: "sleep 30", workingDirectory: "",
            sourceIdentity: "package.json#scripts.dev"
        ))
        XCTAssertEqual(coordinator.run(run), .started)
        let session = try XCTUnwrap(coordinator.session(for: run.id))
        let execution = session.activeExecution
        XCTAssertNotNil(coordinator.removeProjects(projectIDs: [root.path]))
        var stale = try XCTUnwrap(fixture.store.load().runConfigurations.first)
        XCTAssertEqual(stale.missingProjectTitle, "旧 API（已失效）")
        XCTAssertEqual(stale.deletedProjectPath, root.path)
        XCTAssertTrue(coordinator.updateRunConfiguration(stale, name: "编辑后", command: "pwd", workingDirectory: ".."))
        stale = try XCTUnwrap(coordinator.runConfigurations().first)
        XCTAssertEqual(stale.deletedProjectTitle, "旧 API")
        var forged = stale
        forged.projectID = "不存在的新关联"
        XCTAssertFalse(coordinator.updateRunConfiguration(forged, name: forged.name, command: forged.command, workingDirectory: ""))
        stale.projectID = nil
        XCTAssertTrue(coordinator.updateRunConfiguration(stale, name: stale.name, command: stale.command, workingDirectory: stale.workingDirectory))
        var detached = try XCTUnwrap(coordinator.runConfigurations().first)
        XCTAssertNil(detached.deletedProjectTitle)
        XCTAssertNil(detached.deletedProjectPath)
        XCTAssertEqual(detached.workingDirectory, directory.path)
        model.addDirect([root])
        let replacement = try XCTUnwrap(model.records.first)
        XCTAssertNotEqual(replacement.id, run.projectID)
        detached.projectID = replacement.id
        XCTAssertTrue(coordinator.updateRunConfiguration(detached, name: detached.name, command: detached.command, workingDirectory: ""))
        XCTAssertEqual(session.activeExecution, execution)
        XCTAssertEqual(session.state, .running)
        XCTAssertTrue(fixture.factory.engines[0].signals.isEmpty)
        XCTAssertEqual(try fixture.store.load().runConfigurations.first?.sourceProjectID, run.sourceProjectID)
    }

    func testDetachingConfigurationKeepsItsOriginalSuggestionSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"packageManager":"npm@10","scripts":{"dev":"serve"}}"#.utf8).write(to: root.appendingPathComponent("package.json"))
        let fixture = try ProjectRunTestFixture(directory: root, configurations: [], projectRoots: [root])
        fixture.projectsModel.refreshProjects()
        for _ in 0 ..< 100 where fixture.projectsModel.isRefreshingProjects {
            try await Task.sleep(for: .milliseconds(10))
        }
        let coordinator = fixture.coordinator
        let suggestion = try XCTUnwrap(coordinator.runSuggestions().first)
        var configuration = try XCTUnwrap(coordinator.adoptSuggestion(suggestion))
        configuration.projectID = nil
        XCTAssertTrue(coordinator.updateRunConfiguration(configuration, name: configuration.name, command: configuration.command, workingDirectory: root.path))
        let detached = try XCTUnwrap(coordinator.runConfigurations().first)
        XCTAssertTrue(coordinator.isSuggestionSourceAvailable(detached))
        XCTAssertTrue(coordinator.runSuggestions().isEmpty)
        XCTAssertEqual(try fixture.store.load().runConfigurations.first, detached)
    }

    func testIndependentConfigurationPersistsAndUsesFreshDefaultDirectoryOnEachExecution() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [])
        let coordinator = fixture.coordinator
        let configuration = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "独立运行", command: "  printf hello\n", workingDirectory: ""
        ))
        XCTAssertNil(configuration.projectID)
        XCTAssertEqual(try fixture.store.load().runConfigurations, [configuration])
        XCTAssertEqual(coordinator.run(configuration), .started)
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        let first = try XCTUnwrap(session.activeExecution)
        XCTAssertNil(first.projectRoot)
        XCTAssertEqual(first.command, "  printf hello\n")
        XCTAssertEqual(first.workingDirectory, FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path)
        XCTAssertEqual(coordinator.run(configuration), .rejected("终端正忙，请停止或重启当前命令"))
        XCTAssertFalse(coordinator.setRunConfigurationEnabled(configuration, isEnabled: false))
        coordinator.restart(configuration)
        fixture.factory.engines[0].prompt(exitCode: 130)
        XCTAssertEqual(session.state, .running)
        XCTAssertNotEqual(session.activeExecution?.id, first.id)
        XCTAssertEqual(session.activeExecution?.workingDirectory, first.workingDirectory)
        coordinator.closeTerminal(configurationID: configuration.id)
        while !fixture.scheduler.actions.isEmpty { fixture.scheduler.runNext() }
        XCTAssertFalse(session.state.isLive)
        XCTAssertTrue(coordinator.setRunConfigurationEnabled(configuration, isEnabled: false))
        XCTAssertEqual(coordinator.run(configuration), .rejected("运行配置已禁用"))
        XCTAssertNotNil(session.terminalView)
    }

    func testOptionalAssociationValidatesWorkspaceAndPreservesSourceAndDirectoryIntent() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [projectRoot])
        let model = fixture.projectsModel
        let coordinator = fixture.coordinator
        let configuration = try XCTUnwrap(coordinator.createRunConfiguration(
            name: "来源配置", command: "pwd", workingDirectory: "", sourceIdentity: "package.json#scripts.dev"
        ))
        var linked = configuration
        linked.projectID = projectRoot.path
        XCTAssertTrue(coordinator.updateRunConfiguration(linked, name: linked.name, command: linked.command, workingDirectory: ""))
        linked = try XCTUnwrap(coordinator.runConfigurations().first)
        XCTAssertEqual(linked.sourceIdentity, configuration.sourceIdentity)
        XCTAssertEqual(coordinator.run(linked), .started)
        XCTAssertEqual(coordinator.session(for: linked.id)?.activeExecution?.workingDirectory, projectRoot.path)
        fixture.factory.engines[0].finish(exitCode: 0)
        XCTAssertTrue(coordinator.updateRunConfiguration(linked, name: linked.name, command: linked.command, workingDirectory: ".."))
        let relative = try XCTUnwrap(coordinator.runConfigurations().first)
        XCTAssertEqual(coordinator.run(relative), .started)
        XCTAssertEqual(coordinator.session(for: linked.id)?.activeExecution?.workingDirectory, directory.path)
        fixture.factory.engines[0].finish(exitCode: 0)
        _ = try XCTUnwrap(model.createWorkspace(name: "其他工作区"))
        XCTAssertNil(coordinator.createRunConfiguration(projectID: projectRoot.path, name: "越界", command: "pwd", workingDirectory: ""))
        let independent = try XCTUnwrap(coordinator.createRunConfiguration(name: "独立", command: "pwd", workingDirectory: ""))
        var forged = independent
        forged.projectID = projectRoot.path
        XCTAssertFalse(coordinator.updateRunConfiguration(forged, name: forged.name, command: forged.command, workingDirectory: ""))
        guard case .rejected = coordinator.run(forged) else { return XCTFail("拒绝跨工作区项目关联") }
        XCTAssertEqual(try fixture.store.load().runConfigurations.first { $0.id == independent.id }, independent)
    }

    func testIndependentMissingDirectoryFailsWithoutFallbackAndFailedSavePreservesRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [])
        let coordinator = fixture.coordinator
        let missing = directory.appendingPathComponent("missing").path
        let configuration = try XCTUnwrap(coordinator.createRunConfiguration(name: "缺失", command: "pwd", workingDirectory: missing))
        guard case .rejected = coordinator.run(configuration) else { return XCTFail("缺失目录不能回退") }
        XCTAssertTrue(fixture.factory.engines.flatMap(\.launches).isEmpty)
        XCTAssertNil(coordinator.session(for: configuration.id)?.activeExecution)
        XCTAssertNil(coordinator.createRunConfiguration(name: "无项目相对目录", command: "pwd", workingDirectory: "."))
        let stored = try fixture.store.load()
        let recordsFile = directory.appendingPathComponent("records.json")
        try FileManager.default.removeItem(at: recordsFile)
        try FileManager.default.createDirectory(at: recordsFile, withIntermediateDirectories: false)
        XCTAssertNil(coordinator.createRunConfiguration(name: "不能保存", command: "pwd", workingDirectory: ""))
        XCTAssertEqual(coordinator.runConfigurations(), stored.runConfigurations)
        XCTAssertFalse(coordinator.updateRunConfiguration(configuration, name: "不能保存", command: "new", workingDirectory: ""))
        XCTAssertEqual(coordinator.runConfigurations(), stored.runConfigurations)
    }

    func testCoordinatorAcceptsAbsoluteWorkingDirectoryWithoutTrust() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = ProjectsViewModel(store: ProjectRecordStore(fileURL: root.appendingPathComponent("records.json")))
        model.addDirect([root])
        for _ in 0 ..< 100 where model.isRefreshingProjects { try await Task.sleep(for: .milliseconds(10)) }
        let project = try XCTUnwrap(model.records.first)
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model, makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"), scheduler: FakeProjectRunScheduler()
        )
        let configuration = try XCTUnwrap(coordinator.createRunConfiguration(
            projectID: project.id, name: "Absolute", command: "pwd", workingDirectory: "/"
        ))
        XCTAssertEqual(coordinator.run(configuration, project: project), .started)
        XCTAssertEqual(factory.engines.first?.launches.first?.workingDirectory, "/")
    }

    func testWorkspaceSwitchAndRenameKeepExecutionsDraftsAndWindowSessionsAlive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = ProjectsViewModel(store: ProjectRecordStore(fileURL: root.appendingPathComponent("records.json")))
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model, makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"), scheduler: FakeProjectRunScheduler()
        )
        model.addDirect([root])
        let firstProject = try XCTUnwrap(model.workspaceRecords.first)
        let first = try XCTUnwrap(coordinator.createRunConfiguration(projectID: firstProject.id, name: "服务", command: "sleep 30", workingDirectory: "."))
        XCTAssertEqual(coordinator.run(first, projectRoot: root.path), .started)
        let session = try XCTUnwrap(coordinator.session(for: first.id))
        let executionID = try XCTUnwrap(session.activeExecution?.id)
        let secondWorkspace = try XCTUnwrap(model.createWorkspace(name: "其他"))
        model.addDirect([root])
        let secondProject = try XCTUnwrap(model.workspaceRecords.first)
        let second = try XCTUnwrap(coordinator.createRunConfiguration(projectID: secondProject.id, name: "服务", command: "sleep 60", workingDirectory: "."))
        XCTAssertTrue(model.renameWorkspace(secondWorkspace.id, name: "后台服务"))
        XCTAssertEqual(coordinator.runConfigurations(workspaceID: secondWorkspace.id), [second])
        XCTAssertEqual(Set(coordinator.runConfigurations().map(\.id)), [first.id, second.id])
        XCTAssertEqual(coordinator.makeBatchStartIntent(in: coordinator.runConfigurations(workspaceID: secondWorkspace.id)).startRequests.map(\.configuration.id), [second.id])
        XCTAssertEqual(coordinator.run(second, projectRoot: root.path), .started)
        XCTAssertTrue(model.selectWorkspace(first.workspaceID))
        _ = ContentView(projectsModel: model, runCoordinator: coordinator)
        _ = ContentView(projectsModel: model, runCoordinator: coordinator)
        XCTAssertTrue(coordinator.session(for: first.id) === session)
        XCTAssertEqual(session.activeExecution?.id, executionID)
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(coordinator.session(for: second.id)?.state, .running)
        XCTAssertTrue(factory.engines.allSatisfy { $0.signals.isEmpty })
        XCTAssertEqual(factory.engines.count, 2)
    }

    @MainActor
    func testWorkspaceBatchScopeKeepsIndependentRunsInTheirWorkspace() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ProjectsViewModel(
            store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        )
        let first = try XCTUnwrap(model.createRunConfiguration(
            name: "API", command: "first", workingDirectory: directory.path
        ))
        let secondWorkspace = try XCTUnwrap(model.createWorkspace(name: "后台服务"))
        XCTAssertTrue(model.selectWorkspace(secondWorkspace.id))
        let second = try XCTUnwrap(model.createRunConfiguration(
            name: "API", command: "second", workingDirectory: directory.path
        ))
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: { FakeProjectRunEngine() },
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(coordinator.runConfigurations(workspaceID: first.workspaceID).map(\.id), [first.id])
        XCTAssertEqual(coordinator.runConfigurations(workspaceID: second.workspaceID).map(\.id), [second.id])
        XCTAssertEqual(
            coordinator.makeBatchStartIntent(in: coordinator.runConfigurations(workspaceID: second.workspaceID))
                .startRequests.map(\.configuration.id),
            [second.id]
        )
    }

    func testSameDirectoryRecordRemovalKeepsSiblingExecutionAndConfiguration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = ProjectsViewModel(store: ProjectRecordStore(fileURL: root.appendingPathComponent("records.json")))
        model.addDirect([root])
        let first = try XCTUnwrap(model.records.first)
        model.addDirect([root])
        let second = try XCTUnwrap(model.records.first { $0.id != first.id })
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        let firstRun = try XCTUnwrap(coordinator.createRunConfiguration(
            projectID: first.id, name: "API", command: "sleep 30", workingDirectory: "."
        ))
        let secondRun = try XCTUnwrap(coordinator.createRunConfiguration(
            projectID: second.id, name: "Worker", command: "sleep 60", workingDirectory: "."
        ))
        XCTAssertEqual(coordinator.run(firstRun, projectRoot: first.path), .started)
        XCTAssertEqual(coordinator.run(secondRun, projectRoot: second.path), .started)
        let execution = try XCTUnwrap(coordinator.session(for: secondRun.id)?.activeExecution)
        XCTAssertEqual(execution.workingDirectory, second.path)
        XCTAssertTrue(model.renameProject(second.id, title: "Renamed worker"))
        XCTAssertEqual(coordinator.runConfigurations(projectID: second.id), [secondRun])
        XCTAssertNotNil(coordinator.removeProjects(projectIDs: [first.id]))
        XCTAssertEqual(coordinator.session(for: firstRun.id)?.state, .running)
        XCTAssertEqual(coordinator.session(for: secondRun.id)?.activeExecution?.id, execution.id)
        XCTAssertEqual(coordinator.session(for: secondRun.id)?.state, .running)
        XCTAssertEqual(Set(coordinator.runConfigurations().map(\.id)), [firstRun.id, secondRun.id])
        XCTAssertTrue(factory.engines[0].signals.isEmpty)
        XCTAssertTrue(factory.engines[1].signals.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
    }

    func testRunSessionSummaryClassifiesLifecycleAndExitStates() {
        XCTAssertEqual(ProjectRunSessionState.starting.summaryCategory, .running)
        XCTAssertEqual(ProjectRunSessionState.stopping.summaryCategory, .running)
        XCTAssertEqual(ProjectRunSessionState.restarting.summaryCategory, .running)
        XCTAssertEqual(ProjectRunSessionState.stopped(137).summaryCategory, .stopped)
        XCTAssertEqual(ProjectRunSessionState.exited(0).summaryCategory, .stopped)
        XCTAssertEqual(ProjectRunSessionState.exited(2).summaryCategory, .exceptional)
        XCTAssertEqual(ProjectRunSessionState.stopFailed("仍有进程").summaryCategory, .exceptional)
        XCTAssertEqual(ProjectRunSessionState.restartFailed("仍有进程").summaryCategory, .exceptional)
        XCTAssertEqual(ProjectRunSessionState.launchFailed("启动失败").summaryCategory, .exceptional)
        XCTAssertEqual(ProjectRunSessionState.inactive.summaryCategory, .ignored)
    }

    @MainActor
    func testStatusBarMenuKeepsControlsVisibleWithoutSessions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectsModel = ProjectsViewModel(
            store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: { FakeProjectRunEngine() },
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        let appDelegate = DevEnvAppDelegate(projectsModel: projectsModel, runCoordinator: coordinator)
        appDelegate.rebuildStatusMenu()

        XCTAssertEqual(
            appDelegate.statusMenu.items.map(\.title),
            ["打开 DevEnv", "", "0 个运行中", "", "默认工作区", "暂无运行配置", "", "启动未运行配置", "停止此工作区", "", "全局操作", "", "检查更新…", "", "退出 DevEnv…"]
        )
        XCTAssertFalse(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区启动")?.isEnabled ?? true)
        XCTAssertFalse(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区停止")?.isEnabled ?? true)
    }

    func testStatusMenuImagesStayVisibleOnMacOS27AcrossSessionStates() throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("Requires macOS 27 menu image visibility") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = ProjectsViewModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")))
        let configuration = try XCTUnwrap(model.createRunConfiguration(
            name: "Web", command: "pnpm dev", workingDirectory: directory.path
        ))
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(projectsModel: model, makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"), scheduler: FakeProjectRunScheduler())
        let delegate = DevEnvAppDelegate(projectsModel: model, runCoordinator: coordinator)

        func checkMenuImages() throws {
            delegate.rebuildStatusMenu()
            let summary = try XCTUnwrap(delegate.statusMenu.items.first { $0.title.hasSuffix("个运行中") })
            XCTAssertNotNil(summary.image)
            let configurationItem = try XCTUnwrap(delegate.statusMenu.items.first {
                $0.representedObject as? String == configuration.id && $0.submenu != nil
            })
            XCTAssertNotNil(configurationItem.image)
            var menus = [delegate.statusMenu]
            while let menu = menus.popLast() {
                for item in menu.items {
                    if item.image != nil {
                        XCTAssertEqual(item.value(forKey: "preferredImageVisibility") as? Int, 1,
                                       "Hidden menu image: \(item.title)")
                    }
                    if let submenu = item.submenu { menus.append(submenu) }
                }
            }
        }

        try checkMenuImages()
        XCTAssertEqual(coordinator.run(configuration), .started)
        try checkMenuImages()
        factory.engines[0].prompt(exitCode: 0)
        try checkMenuImages()
    }

    func testNativeStatusMenuBoundsLongCommandsAndScopesWorkspaceControls() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ProjectsViewModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")))
        let first = try XCTUnwrap(model.createRunConfiguration(name: "退出 DevEnv…", command: "sleep 30", workingDirectory: directory.path))
        let workspace = try XCTUnwrap(model.createWorkspace(name: "其他工作区"))
        XCTAssertTrue(model.selectWorkspace(workspace.id))
        let command = String(repeating: "LONG_ENVIRONMENT_VALUE=1234567890 ", count: 20) + "npm run dev"
        for index in 0..<12 {
            _ = try XCTUnwrap(model.createRunConfiguration(name: index == 0 ? "全局操作" : "Web \(index)", command: command, workingDirectory: directory.path))
        }
        let coordinator = ProjectRunCoordinator(projectsModel: model, makeEngine: { FakeProjectRunEngine() },
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"), scheduler: FakeProjectRunScheduler())
        let delegate = DevEnvAppDelegate(projectsModel: model, runCoordinator: coordinator, statusBarRunPageHandoff: {})
        delegate.rebuildStatusMenu()
        let rows = delegate.statusMenu.items.filter { $0.submenu?.item(withTitle: "查看配置") != nil }
        XCTAssertEqual(rows.count, 12)
        XCTAssertFalse(rows.contains { $0.representedObject as? String == first.id })
        XCTAssertEqual(rows.first?.subtitle, String(command.prefix(35)) + "…")
        XCTAssertNil(rows.first?.toolTip)
        XCTAssertEqual(delegate.statusMenu.minimumWidth, 320)
        XCTAssertTrue(delegate.statusMenu.items.allSatisfy { $0.view == nil })
        let global = try XCTUnwrap(delegate.statusMenu.items.first { $0.submenu?.item(withTitle: "全部工作区启动 (13)…") != nil })
        XCTAssertEqual(global.submenu?.items.map(\.title), ["全部工作区启动 (13)…", "全部工作区停止"])
        XCTAssertEqual(delegate.statusMenu.items.last?.keyEquivalent, "q")

        let choices = try XCTUnwrap(delegate.statusMenu.item(withTitle: workspace.name)?.submenu)
        let displayedMenu = delegate.statusMenu
        XCTAssertEqual(choices.items.first { $0.representedObject as? String == workspace.id }?.state, .on)
        let choice = try XCTUnwrap(choices.items.first { $0.representedObject as? String == first.workspaceID })
        let button = try XCTUnwrap(choice.view?.subviews.first as? NSButton)
        button.performClick(nil)
        XCTAssertEqual(model.document.selectedWorkspaceID, first.workspaceID)
        XCTAssertTrue(delegate.statusMenu === displayedMenu)
        XCTAssertTrue(delegate.statusMenu.item(withTitle: "默认工作区")?.submenu === choices)
        XCTAssertEqual(button.state, .on)
        XCTAssertEqual(choices.items.first { $0.representedObject as? String == workspace.id }?.state, .off)
        let selectedRows = delegate.statusMenu.items.filter { $0.submenu?.item(withTitle: "查看配置") != nil }
        XCTAssertEqual(selectedRows.compactMap { $0.representedObject as? String }, [first.id])
        let start = try XCTUnwrap(delegate.statusMenu.item(withTitle: "启动未运行配置"))
        XCTAssertEqual(start.representedObject as? String, first.workspaceID)
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(start.action), to: start.target, from: start))
        XCTAssertEqual(coordinator.session(for: first.id)?.state, .running)
        XCTAssertEqual(coordinator.sessions.count, 1)
    }

    func testStatusBarConfigurationStartOnlyLaunchesSelectedIdleConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ProjectsViewModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")))
        let first = try XCTUnwrap(model.createRunConfiguration(name: "API", command: "first", workingDirectory: directory.path))
        let second = try XCTUnwrap(model.createRunConfiguration(name: "Web", command: "second", workingDirectory: directory.path))
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(projectsModel: model, makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"), scheduler: FakeProjectRunScheduler())
        let delegate = DevEnvAppDelegate(projectsModel: model, runCoordinator: coordinator)
        func startItem() throws -> NSMenuItem {
            delegate.rebuildStatusMenu()
            return try XCTUnwrap(delegate.statusMenu.items.first {
                $0.representedObject as? String == first.id
            }?.submenu?.item(withTitle: "启动"))
        }
        let start = try startItem()
        XCTAssertTrue(start.isEnabled)
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(start.action), to: start.target, from: start))
        XCTAssertEqual(coordinator.session(for: first.id)?.state, .running)
        XCTAssertNil(coordinator.session(for: second.id))
        XCTAssertFalse(try startItem().isEnabled)
        // A stale menu action must not dispatch the command twice.
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(start.action), to: start.target, from: start))
        XCTAssertEqual(factory.engines.flatMap(\.commands).map(\.command), ["first"])
        factory.engines[0].prompt(exitCode: 0)
        XCTAssertTrue(try startItem().isEnabled)
        XCTAssertTrue(model.setRunConfigurationEnabled(first, isEnabled: false))
        XCTAssertFalse(try startItem().isEnabled)
    }

    func testStatusBarWorkspaceStartDoesNotStartOtherWorkspaces() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ProjectsViewModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")))
        let first = try XCTUnwrap(model.createRunConfiguration(name: "API", command: "first", workingDirectory: directory.path))
        let workspace = try XCTUnwrap(model.createWorkspace(name: "其他工作区"))
        XCTAssertTrue(model.selectWorkspace(workspace.id))
        let second = try XCTUnwrap(model.createRunConfiguration(name: "Web", command: "second", workingDirectory: directory.path))
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let coordinator = ProjectRunCoordinator(projectsModel: model, makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"), scheduler: scheduler)
        var handoffCount = 0
        let delegate = DevEnvAppDelegate(projectsModel: model, runCoordinator: coordinator,
            statusBarRunPageHandoff: { handoffCount += 1 })
        delegate.rebuildStatusMenu()
        let start = try XCTUnwrap(delegate.statusMenu.items.first {
            $0.title == "启动未运行配置" && $0.representedObject as? String == workspace.id
        })
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(start.action), to: start.target, from: start))
        XCTAssertNil(coordinator.session(for: first.id))
        XCTAssertEqual(coordinator.session(for: second.id)?.state, .running)
        delegate.rebuildStatusMenu()
        let stop = try XCTUnwrap(delegate.statusMenu.items.first {
            $0.title == "停止此工作区" && $0.representedObject as? String == workspace.id
        })
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(stop.action), to: stop.target, from: stop))
        XCTAssertEqual(factory.engines[0].signals, [SIGINT])
        XCTAssertEqual(coordinator.session(for: second.id)?.state, .stopping)
        XCTAssertNil(coordinator.session(for: first.id))
        XCTAssertEqual(handoffCount, 1, "停止操作不应再次打开运行页")

        // Other workspaces must not affect this workspace's close-ready action.
        _ = coordinator.run(first)
        factory.engines[0].prompt(exitCode: 0)
        delegate.rebuildStatusMenu()
        XCTAssertNil(delegate.statusMenu.item(withTitle: "停止此工作区"))
        let close = try XCTUnwrap(delegate.statusMenu.item(withTitle: "关闭所有终端"))
        XCTAssertTrue(close.isEnabled)
        XCTAssertEqual(close.representedObject as? String, workspace.id)
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(close.action), to: close.target, from: close))
        while !scheduler.actions.isEmpty { scheduler.runNext() }
        XCTAssertNil(coordinator.session(for: second.id))
        XCTAssertEqual(coordinator.session(for: first.id)?.state, .running)
        XCTAssertTrue(factory.engines[1].signals.isEmpty)
        XCTAssertEqual(handoffCount, 1, "关闭操作不应再次打开运行页")
    }

    func testStatusBarGlobalStartSubmitsAllProjectsToSharedFrozenIntent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstRoot = directory.appendingPathComponent("first")
        let secondRoot = directory.appendingPathComponent("second")
        let secondWorkingDirectory = secondRoot.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondWorkingDirectory, withIntermediateDirectories: true)
        let first = ProjectRunConfiguration(
            id: "first",
            projectID: firstRoot.path,
            name: "First",
            command: "swift run",
            workingDirectory: "."
        )
        let second = ProjectRunConfiguration(
            id: "second",
            projectID: secondRoot.path,
            name: "Second",
            command: "pnpm run dev",
            workingDirectory: "app"
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [first, second])
        document.records = [firstRoot.path, secondRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        projectsModel.refreshProjects()
        for _ in 0 ..< 100 where projectsModel.isRefreshingProjects { try await Task.sleep(for: .milliseconds(10)) }
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        var handoffCount = 0
        let appDelegate = DevEnvAppDelegate(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            statusBarRunPageHandoff: {
                handoffCount += 1
                XCTAssertTrue(coordinator.updateRunConfiguration(
                    first,
                    name: first.name,
                    command: "changed during handoff",
                    workingDirectory: first.workingDirectory
                ))
            }
        )
        appDelegate.rebuildStatusMenu()
        let startItem = try XCTUnwrap(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区启动"))

        XCTAssertTrue(startItem.isEnabled)
        XCTAssertTrue(NSApplication.shared.sendAction(
            try XCTUnwrap(startItem.action),
            to: startItem.target,
            from: startItem
        ))

        XCTAssertEqual(handoffCount, 1)
        XCTAssertEqual(factory.engines.flatMap(\.launches).map(\.workingDirectory), [firstRoot.path, secondWorkingDirectory.path])
    }

    @MainActor
    func testStatusBarNamesAndStartsIndependentRunsAcrossAllWorkspaces() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectsModel = ProjectsViewModel(
            store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        )
        let first = try XCTUnwrap(projectsModel.createRunConfiguration(
            name: "API", command: "first", workingDirectory: directory.path
        ))
        let secondWorkspace = try XCTUnwrap(projectsModel.createWorkspace(name: "后台服务"))
        XCTAssertTrue(projectsModel.selectWorkspace(secondWorkspace.id))
        let second = try XCTUnwrap(projectsModel.createRunConfiguration(
            name: "API", command: "second", workingDirectory: directory.path
        ))
        XCTAssertEqual(first.workspaceID, Workspace.defaultWorkspace.id)
        XCTAssertEqual(second.workspaceID, secondWorkspace.id)
        XCTAssertNil(first.projectID)
        XCTAssertNil(second.projectID)
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler
        )
        let appDelegate = DevEnvAppDelegate(projectsModel: projectsModel, runCoordinator: coordinator)

        appDelegate.rebuildStatusMenu()
        let startItem = try XCTUnwrap(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区启动"))
        XCTAssertTrue(startItem.isEnabled)
        XCTAssertTrue(NSApplication.shared.sendAction(
            try XCTUnwrap(startItem.action),
            to: startItem.target,
            from: startItem
        ))
        appDelegate.rebuildStatusMenu()

        XCTAssertEqual(factory.engines.flatMap(\.commands).map(\.command), ["first", "second"])
        XCTAssertNotNil(appDelegate.statusMenu.item(withTitle: "后台服务"))
        XCTAssertNotNil(appDelegate.statusMenu.item(withTitle: "后台服务")?.submenu?.item(withTitle: "默认工作区"))
        let rows = appDelegate.statusMenu.items.filter { $0.title == "API" }
        XCTAssertEqual(rows.compactMap(\.subtitle), ["second"])
        XCTAssertEqual(rows.first?.submenu?.items.map(\.title), ["API", "", "启动", "重启", "停止", "", "打开终端", "", "查看配置"])
        XCTAssertNotNil(rows.first?.image)

        factory.engines[0].prompt(exitCode: 0)
        appDelegate.rebuildStatusMenu()
        XCTAssertTrue(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区停止")?.isEnabled ?? false)
        XCTAssertNil(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区关闭"))

        factory.engines[1].prompt(exitCode: 0)
        appDelegate.rebuildStatusMenu()
        let closeItem = try XCTUnwrap(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区关闭"))
        XCTAssertTrue(closeItem.isEnabled)
        XCTAssertNil(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区停止"))
        XCTAssertTrue(NSApplication.shared.sendAction(
            try XCTUnwrap(closeItem.action), to: closeItem.target, from: closeItem
        ))
        while !scheduler.actions.isEmpty { scheduler.runNext() }
        XCTAssertNil(coordinator.session(for: first.id))
        XCTAssertNil(coordinator.session(for: second.id))
        appDelegate.rebuildStatusMenu()
        XCTAssertFalse(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区停止")?.isEnabled ?? true)
        XCTAssertNil(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区关闭"))
    }

    func testStatusBarTrustedGlobalStartIsImmediateAndRetainsSharedSessions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(
            id: "trusted",
            projectID: projectRoot.path,
            name: "Trusted",
            command: "swift run",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [configuration])
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        projectsModel.refreshProjects()
        for _ in 0 ..< 100 where projectsModel.records.contains(where: { $0.availability == .unknown }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        var handoffCount = 0
        let appDelegate = DevEnvAppDelegate(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            statusBarRunPageHandoff: { handoffCount += 1 }
        )
        appDelegate.rebuildStatusMenu()
        let startItem = try XCTUnwrap(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区启动"))

        XCTAssertTrue(NSApplication.shared.sendAction(
            try XCTUnwrap(startItem.action),
            to: startItem.target,
            from: startItem
        ))

        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        let executionID = try XCTUnwrap(session.activeExecution?.id)
        XCTAssertEqual(handoffCount, 1)
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(coordinator.sessionSummary, ProjectRunSessionSummary(running: 1, stopped: 0, exceptional: 0))
        _ = ContentView(projectsModel: projectsModel, runCoordinator: coordinator)
        _ = ContentView(projectsModel: projectsModel, runCoordinator: coordinator)
        XCTAssertTrue(coordinator.session(for: configuration.id) === session)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.activeExecution?.id, executionID)
    }

    func testStatusBarGlobalStopImmediatelyStopsEveryCurrentExecutionWithoutOpeningWindow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstRoot = directory.appendingPathComponent("first")
        let secondRoot = directory.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
        let first = ProjectRunConfiguration(
            id: "first",
            projectID: firstRoot.path,
            name: "First",
            command: "sleep 30",
            workingDirectory: "."
        )
        let second = ProjectRunConfiguration(
            id: "second",
            projectID: secondRoot.path,
            name: "Second",
            command: "sleep 30",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [first, second])
        document.records = [firstRoot.path, secondRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        XCTAssertEqual(coordinator.run(first, projectRoot: firstRoot.path), .started)
        XCTAssertEqual(coordinator.run(second, projectRoot: secondRoot.path), .started)
        let executionIDs = try [first, second].map {
            try XCTUnwrap(coordinator.session(for: $0.id)?.activeExecution?.id)
        }
        var handoffCount = 0
        let appDelegate = DevEnvAppDelegate(
            projectsModel: projectsModel,
            runCoordinator: coordinator,
            statusBarRunPageHandoff: {
                handoffCount += 1
                factory.engines[0].finish(exitCode: 0)
                XCTAssertEqual(coordinator.run(first, projectRoot: firstRoot.path), .started)
            }
        )
        appDelegate.rebuildStatusMenu()
        let stopItem = try XCTUnwrap(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区停止"))

        XCTAssertFalse(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区启动")?.isEnabled ?? true)
        XCTAssertTrue(stopItem.isEnabled)
        XCTAssertTrue(NSApplication.shared.sendAction(
            try XCTUnwrap(stopItem.action),
            to: stopItem.target,
            from: stopItem
        ))

        XCTAssertEqual(handoffCount, 0)
        XCTAssertEqual(factory.engines.map(\.signals), [[SIGINT], [SIGINT]])
        XCTAssertEqual(try [first, second].map {
            try XCTUnwrap(coordinator.session(for: $0.id)?.activeExecution?.id)
        }, executionIDs)
        XCTAssertEqual(coordinator.session(for: first.id)?.state, .stopping)
        XCTAssertEqual(coordinator.session(for: second.id)?.state, .stopping)
        appDelegate.rebuildStatusMenu()
        XCTAssertTrue(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区停止")?.isEnabled ?? false)
    }

    func testStatusBarMenuRebuildsWhenProjectConfigurationsChange() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument()
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: { FakeProjectRunEngine() },
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        let appDelegate = DevEnvAppDelegate(projectsModel: projectsModel, runCoordinator: coordinator)
        appDelegate.rebuildStatusMenu()
        XCTAssertFalse(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区启动")?.isEnabled ?? true)

        XCTAssertNotNil(coordinator.createRunConfiguration(
            projectID: projectRoot.path,
            name: "Dev",
            command: "swift run",
            workingDirectory: "."
        ))
        for _ in 0 ..< 3 { await Task.yield() }

        XCTAssertTrue(appDelegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区启动")?.isEnabled ?? false)
    }

    func testLaunchWaitsForSwiftUIInsteadOfCreatingAFallbackWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [])
        let delegate = DevEnvAppDelegate(projectsModel: fixture.projectsModel, runCoordinator: fixture.coordinator)
        let existingWindows = Set(NSApplication.shared.windows.filter { $0.styleMask.contains(.titled) }.map(ObjectIdentifier.init))
        let activationPolicy = NSApplication.shared.activationPolicy()
        defer {
            if let item = delegate.statusItem { NSStatusBar.system.removeStatusItem(item) }
            for window in NSApplication.shared.windows where window.styleMask.contains(.titled) && !existingWindows.contains(ObjectIdentifier(window)) {
                window.close()
            }
            NSApplication.shared.setActivationPolicy(activationPolicy)
        }

        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }

        XCTAssertTrue(NSApplication.shared.windows.filter { $0.styleMask.contains(.titled) }.allSatisfy { existingWindows.contains(ObjectIdentifier($0)) },
                      "启动必须等待 SwiftUI 主窗口，不能抢先创建备用窗口")
    }

    func testLaunchDockAndStatusMenuUseTheSameMainWindowOpener() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [])
        let delegate = DevEnvAppDelegate(projectsModel: fixture.projectsModel, runCoordinator: fixture.coordinator)
        let activationPolicy = NSApplication.shared.activationPolicy()
        defer {
            if let item = delegate.statusItem { NSStatusBar.system.removeStatusItem(item) }
            NSApplication.shared.setActivationPolicy(activationPolicy)
        }
        var openCount = 0
        delegate.connectMainWindow { openCount += 1 }

        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(openCount, 1)

        XCTAssertFalse(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true))
        XCTAssertEqual(openCount, 2, "Dock 必须唤起同一个场景，并阻止默认重开处理")
        XCTAssertFalse(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
        XCTAssertEqual(openCount, 3)

        let openItem = try XCTUnwrap(delegate.statusMenu.item(withTitle: "打开 DevEnv"))
        delegate.statusMenu.performActionForItem(at: delegate.statusMenu.index(of: openItem))
        XCTAssertEqual(openCount, 4, "菜单栏必须复用相同的主窗口入口")
    }

    func testMainWindowNavigationWaitsForInitialPresentationAndReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [])
        let delegate = DevEnvAppDelegate(projectsModel: fixture.projectsModel, runCoordinator: fixture.coordinator)
        let activationPolicy = NSApplication.shared.activationPolicy()
        defer { NSApplication.shared.setActivationPolicy(activationPolicy) }
        var notifications: [Notification] = []
        let observer = NotificationCenter.default.publisher(for: .devEnvStatusBarAction)
            .filter { $0.userInfo?["configurationID"] as? String == "window-regression" }
            .sink { notifications.append($0) }
        defer { observer.cancel() }
        var openCount = 0

        delegate.openMainWindow(configurationID: "window-regression", detailTab: "详情")
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(notifications.isEmpty, "首次显示前不能发送会丢失的导航通知")

        delegate.connectMainWindow { openCount += 1 }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(notifications.count, 1)
        XCTAssertEqual(notifications.first?.userInfo?["detailTab"] as? String, "详情")
        XCTAssertEqual(openCount, 0, "首次注册时窗口已经存在，无需再次开窗")

        notifications.removeAll()
        delegate.disconnectMainWindow()
        delegate.openMainWindow(configurationID: "window-regression", detailTab: "终端")
        XCTAssertEqual(openCount, 1, "关闭后通过保留的 SwiftUI 入口重开主窗口")
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(notifications.isEmpty)

        delegate.connectMainWindow { openCount += 1 }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(notifications.count, 1)
        XCTAssertEqual(notifications.first?.userInfo?["detailTab"] as? String, "终端")

        delegate.connectMainWindow { openCount += 1 }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(notifications.count, 1, "重复出现时不能再次发送已经交付的请求")
    }

    func testOpenMainWindowFallsBackToAppKitWindowWhenSwiftUIOpenerIsMissing() async throws {
        // 模拟「登录时重新打开窗口」的状态恢复 / 后台启动：SwiftUI Window 场景没有自动建窗，
        // DevEnvMainWindowContent.onAppear 未触发，mainWindowOpener 始终为 nil。
        // 此时菜单栏 / Dock 唤起也必须能打开主窗口，而不是静默失败。
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [])
        let delegate = DevEnvAppDelegate(projectsModel: fixture.projectsModel, runCoordinator: fixture.coordinator)
        let existingWindows = Set(NSApplication.shared.windows.filter { $0.styleMask.contains(.titled) }.map(ObjectIdentifier.init))
        let activationPolicy = NSApplication.shared.activationPolicy()
        defer {
            if let item = delegate.statusItem { NSStatusBar.system.removeStatusItem(item) }
            for window in NSApplication.shared.windows where window.styleMask.contains(.titled) && !existingWindows.contains(ObjectIdentifier(window)) {
                window.close()
            }
            NSApplication.shared.setActivationPolicy(activationPolicy)
        }

        // 明确不注册 opener，模拟 SwiftUI 场景缺失。
        delegate.openMainWindow()

        // 兜底建窗有 0.2s 的延迟复查窗口，等待其触发。
        try await Task.sleep(nanoseconds: 500_000_000)

        let created = NSApplication.shared.windows.filter {
            $0.styleMask.contains(.titled) && !existingWindows.contains(ObjectIdentifier($0))
        }
        XCTAssertFalse(created.isEmpty, "opener 缺失时必须由 AppKit 兜底创建主窗口")
        XCTAssertTrue(created.contains { $0.isVisible }, "兜底主窗口必须可见")
    }

    func testPhysicalMemoryReadsCurrentProcess() throws {
        XCTAssertGreaterThan(
            try XCTUnwrap(ProjectRunPhysicalMemory.total(processIDs: [getpid()])),
            0
        )
    }

    func testPhysicalMemoryTotalsOwnedProcessesAndRejectsIncompleteSamples() {
        let footprints: [pid_t: UInt64] = [11: 40, 12: 60]

        XCTAssertEqual(
            ProjectRunPhysicalMemory.total(processIDs: [11, 12]) { footprints[$0] },
            100
        )
        XCTAssertNil(ProjectRunPhysicalMemory.total(processIDs: [11, 13]) { footprints[$0] })
        XCTAssertNil(ProjectRunPhysicalMemory.total(processIDs: [11, 12]) {
            $0 == 11 ? UInt64.max : 1
        })
    }

    func testOverviewAdaptsTableRowsWithoutMaximum() {
        XCTAssertEqual(overviewVisibleRunLimit(cardHeight: 322, itemCount: 4), 2)
        XCTAssertEqual(overviewVisibleRunLimit(cardHeight: 345, itemCount: 4), 2)
        XCTAssertEqual(overviewVisibleRunLimit(cardHeight: 346, itemCount: 4), 3)
        XCTAssertEqual(overviewVisibleRunLimit(cardHeight: 377, itemCount: 4), 3)
        XCTAssertEqual(overviewVisibleRunLimit(cardHeight: 378, itemCount: 4), 4)
        XCTAssertEqual(overviewVisibleRunLimit(cardHeight: 434, itemCount: 5), 4)
        XCTAssertEqual(overviewVisibleRunLimit(cardHeight: 446, itemCount: 5), 5)
        XCTAssertEqual(overviewVisibleRunLimit(cardHeight: 550, itemCount: 7), 6)
        XCTAssertEqual(overviewVisibleRunLimit(cardHeight: 582, itemCount: 7), 7)
    }

    func testListenerBindingTextPreservesAddressFamily() {
        XCTAssertEqual(
            listenerBindingText(ListenerBinding(address: "*", port: 3070, family: .ipv4)),
            "0.0.0.0:3070"
        )
        XCTAssertEqual(
            listenerBindingText(ListenerBinding(address: "*", port: 3071, family: .ipv6)),
            "[::]:3071"
        )
    }

    func testSignalTargetsRejectUnsafeAndUnownedProcessGroups() {
        let ownedGroups = ProjectRunProcessOwnership.processGroups(
            in: [
                ProjectRunOwnedProcess(userID: 501, terminalDevice: 7, processGroup: 1),
                ProjectRunOwnedProcess(userID: 501, terminalDevice: 7, processGroup: 900),
                ProjectRunOwnedProcess(userID: 502, terminalDevice: 7, processGroup: 901),
                ProjectRunOwnedProcess(userID: 501, terminalDevice: 8, processGroup: 902),
                ProjectRunOwnedProcess(userID: 501, terminalDevice: 7, processGroup: 903),
            ],
            userID: 501,
            terminalDevice: 7
        )
        var sentGroups: [pid_t] = []
        var sentSignals: [Int32] = []

        let succeeded = ProjectRunSignalTargets.signal(
            SIGTERM,
            requestedGroups: [-5, 0, 1, 2, 900, 901, 902, 903],
            ownedGroups: ownedGroups.union([-5, 0, 1]),
            currentProcessGroup: { 900 },
            send: { group, signal in
                sentGroups.append(group)
                sentSignals.append(signal)
                return true
            }
        )

        XCTAssertEqual(ownedGroups, [900, 903])
        XCTAssertEqual(
            ProjectRunProcessOwnership.revalidatedGroup(witnessedGroup: 903, currentGroup: 903),
            903
        )
        XCTAssertNil(
            ProjectRunProcessOwnership.revalidatedGroup(witnessedGroup: 903, currentGroup: 904)
        )
        XCTAssertNil(
            ProjectRunProcessOwnership.revalidatedGroup(witnessedGroup: 1, currentGroup: 1)
        )
        XCTAssertTrue(succeeded)
        XCTAssertEqual(sentGroups, [903])
        XCTAssertEqual(sentSignals, [SIGTERM])
        XCTAssertNil(ProjectRunPTYOwnershipToken(masterDescriptor: -1))
    }

    func testConcurrentConfigurationsAreActiveFirstAndSurviveWindowRecreation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstRoot = directory.appendingPathComponent("first")
        let secondRoot = directory.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
        let factory = FakeProjectRunEngineFactory()
        let first = ProjectRunConfiguration(
            id: "first",
            projectID: firstRoot.path,
            name: "前端",
            command: "npm run dev",
            workingDirectory: "."
        )
        let sameProject = ProjectRunConfiguration(
            id: "same-project",
            projectID: firstRoot.path,
            name: "测试",
            command: "npm test",
            workingDirectory: "."
        )
        let second = ProjectRunConfiguration(
            id: "second",
            projectID: secondRoot.path,
            name: "后端",
            command: "swift run",
            workingDirectory: "."
        )
        let inactive = ProjectRunConfiguration(
            id: "inactive",
            projectID: secondRoot.path,
            name: "未启动",
            command: "swift test",
            workingDirectory: "."
        )
        let projectsModel = try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [first, sameProject, second, inactive])
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        for configuration in [first, second] {
            XCTAssertEqual(coordinator.run(
                configuration,
                projectRoot: configuration.projectID
            ), .started)
        }
        XCTAssertEqual(coordinator.run(sameProject, projectRoot: firstRoot.path), .started)
        let firstSession = try XCTUnwrap(coordinator.session(for: first.id))

        _ = ContentView(projectsModel: projectsModel, runCoordinator: coordinator)
        _ = ContentView(projectsModel: projectsModel, runCoordinator: coordinator)

        XCTAssertEqual(factory.engines.count, 3)
        XCTAssertTrue(coordinator.session(for: first.id) === firstSession)
        XCTAssertEqual(
            coordinator.activeConfigurationsFirst([inactive, second, sameProject, first]).map(\.id),
            [second.id, sameProject.id, first.id, inactive.id]
        )
    }

    func testUnavailableProjectRecordsRejectedStartWithoutLaunchingProcess() throws {
        let storageDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: storageDirectory) }
        let factory = FakeProjectRunEngineFactory()
        var project = ProjectRecord(path: "/Volumes/Missing/project", discoveredAt: Date())
        project.availability = .unavailable("项目根目录不存在")
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: project.id,
            name: "开发服务器",
            command: "npm run dev",
            workingDirectory: "."
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: storageDirectory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(
            coordinator.run(configuration, project: project),
            .rejected("项目不可用，不能执行：项目根目录不存在")
        )
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        XCTAssertEqual(session.state, .launchFailed("项目不可用，不能执行：项目根目录不存在"))
        XCTAssertEqual(session.currentExecution?.id, session.failureExecution?.id)
        XCTAssertNil(session.failureExecution?.workingDirectory)
        XCTAssertEqual(factory.engines.count, 1)
        XCTAssertTrue(factory.engines[0].launches.isEmpty)
    }

    func testUnknownProjectRecordsRejectedStartForTheRunPage() throws {
        let storageDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: storageDirectory) }
        let factory = FakeProjectRunEngineFactory()
        let project = ProjectRecord(path: storageDirectory.appendingPathComponent("project").path, discoveredAt: Date())
        let configuration = ProjectRunConfiguration(
            id: "unknown-run",
            projectID: project.id,
            name: "Unknown Run",
            command: "npm run dev",
            workingDirectory: "."
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: storageDirectory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(
            coordinator.run(configuration, project: project),
            .rejected("正在确认项目是否可用")
        )
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        XCTAssertEqual(session.state, .launchFailed("正在确认项目是否可用"))
        XCTAssertEqual(session.currentExecution?.id, session.failureExecution?.id)
        XCTAssertNil(session.failureExecution?.workingDirectory)
        XCTAssertEqual(factory.engines.count, 1)
        XCTAssertTrue(factory.engines[0].launches.isEmpty)
    }

    func testDisabledConfigurationCannotStartDirectlyOrFromFrozenIntent() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument()
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        let configuration = try XCTUnwrap(projectsModel.createRunConfiguration(
            projectID: projectRoot.path,
            name: "开发服务器",
            command: "npm run dev",
            workingDirectory: "."
        ))
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        let intent = coordinator.makeBatchStartIntent(in: [configuration])
        XCTAssertTrue(projectsModel.setRunConfigurationEnabled(configuration, isEnabled: false))
        let disabled = try XCTUnwrap(projectsModel.runConfigurations().first)

        XCTAssertFalse(coordinator.canStartBatch(in: coordinator.runConfigurations()))
        XCTAssertEqual(coordinator.run(disabled, projectRoot: projectRoot.path), .rejected("运行配置已禁用"))
        coordinator.submitBatchStart(intent)
        XCTAssertTrue(factory.engines.flatMap(\.launches).isEmpty)
    }

    func testBatchStartImmediatelyLaunchesEveryEligibleConfiguration() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let trustedRoot = directory.appendingPathComponent("trusted")
        let untrustedRoot = directory.appendingPathComponent("untrusted")
        let untrustedWorkingDirectory = untrustedRoot.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: trustedRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: untrustedWorkingDirectory, withIntermediateDirectories: true)
        let trusted = ProjectRunConfiguration(
            id: "trusted",
            projectID: trustedRoot.path,
            name: "Trusted API",
            command: "swift run api --port 8080",
            workingDirectory: "."
        )
        let untrusted = ProjectRunConfiguration(
            id: "untrusted",
            projectID: untrustedRoot.path,
            name: "Untrusted Web",
            command: "pnpm run dev -- --host 127.0.0.1",
            workingDirectory: "app"
        )
        let fixture = try ProjectRunTestFixture(
            directory: directory,
            configurations: [trusted, untrusted],
            projectRoots: [trustedRoot, untrustedRoot]
        )

        fixture.projectsModel.refreshProjects()
        for _ in 0 ..< 100 where fixture.projectsModel.records.contains(where: { $0.availability == .unknown }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        fixture.coordinator.startBatch(in: [trusted, untrusted])

        XCTAssertEqual(fixture.coordinator.session(for: trusted.id)?.state, .running)
        XCTAssertEqual(fixture.coordinator.session(for: untrusted.id)?.state, .running)
        XCTAssertEqual(fixture.factory.engines.flatMap(\.launches).map(\.workingDirectory), [trustedRoot.path, untrustedWorkingDirectory.path])
    }

    func testBatchStartIntentUsesOnlySuppliedEligibleScope() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let includedRoot = directory.appendingPathComponent("included")
        let outsideRoot = directory.appendingPathComponent("outside")
        let activeRoot = directory.appendingPathComponent("active")
        let missingRoot = directory.appendingPathComponent("missing")
        for root in [includedRoot, outsideRoot, activeRoot] {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        let included = ProjectRunConfiguration(
            id: "included",
            projectID: includedRoot.path,
            name: "Included",
            command: "run included",
            workingDirectory: "."
        )
        let outside = ProjectRunConfiguration(
            id: "outside",
            projectID: outsideRoot.path,
            name: "Outside",
            command: "run outside",
            workingDirectory: "."
        )
        let disabled = ProjectRunConfiguration(
            id: "disabled",
            projectID: includedRoot.path,
            name: "Disabled",
            command: "run disabled",
            workingDirectory: ".",
            isEnabled: false
        )
        let active = ProjectRunConfiguration(
            id: "active",
            projectID: activeRoot.path,
            name: "Active",
            command: "run active",
            workingDirectory: "."
        )
        let unavailable = ProjectRunConfiguration(
            id: "unavailable",
            projectID: missingRoot.path,
            name: "Unavailable",
            command: "run unavailable",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [
            included, outside, disabled, active, unavailable,
        ])
        document.records = [includedRoot.path, outsideRoot.path, activeRoot.path, missingRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        projectsModel.refreshProjects()
        for _ in 0 ..< 100 where projectsModel.records.contains(where: { $0.availability == .unknown }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(
            projectsModel.records.first { $0.id == missingRoot.path }?.availability,
            .unavailable("项目根目录不存在")
        )
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        XCTAssertEqual(coordinator.run(active, projectRoot: activeRoot.path), .started)

        let scope = [included, disabled, active, unavailable]
        XCTAssertEqual(coordinator.batchStartCandidates(in: scope).map(\.id), [included.id])
        XCTAssertTrue(coordinator.canStartBatch(in: scope))
        XCTAssertFalse(coordinator.canStartBatch(in: [disabled, active, unavailable]))

        let intent = coordinator.makeBatchStartIntent(in: scope)
        XCTAssertEqual(intent.startRequests, [
            ProjectRunFrozenStartRequest(
                configuration: included,
                projectRoot: includedRoot.path,
                command: included.command,
                workingDirectory: includedRoot.path
            ),
        ])
        coordinator.submitBatchStart(intent)
        XCTAssertEqual(coordinator.session(for: included.id)?.state, .running)
        XCTAssertNil(coordinator.session(for: outside.id))
    }

    func testBatchStopRequestFreezesOnlyTargetableExecutionIDsInSuppliedScope() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let includedRoot = directory.appendingPathComponent("included")
        let outsideRoot = directory.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: includedRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        let included = ProjectRunConfiguration(
            id: "included",
            projectID: includedRoot.path,
            name: "Included",
            command: "run included",
            workingDirectory: "."
        )
        let outside = ProjectRunConfiguration(
            id: "outside",
            projectID: outsideRoot.path,
            name: "Outside",
            command: "run outside",
            workingDirectory: "."
        )
        let inactive = ProjectRunConfiguration(
            id: "inactive",
            projectID: includedRoot.path,
            name: "Inactive",
            command: "run inactive",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [included, outside, inactive])
        document.records = [includedRoot.path, outsideRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        XCTAssertEqual(coordinator.run(included, projectRoot: includedRoot.path), .started)
        XCTAssertEqual(coordinator.run(outside, projectRoot: outsideRoot.path), .started)
        let includedExecutionID = try XCTUnwrap(coordinator.session(for: included.id)?.activeExecution?.id)
        let outsideExecutionID = try XCTUnwrap(coordinator.session(for: outside.id)?.activeExecution?.id)

        XCTAssertTrue(coordinator.canStopBatch(in: [inactive, included, included]))
        let intent = coordinator.makeBatchStopIntent(in: [inactive, included, included])

        XCTAssertEqual(intent?.executionIDs, [includedExecutionID])
        XCTAssertFalse(intent?.executionIDs.contains(outsideExecutionID) ?? true)
        coordinator.submitBatchStop(try XCTUnwrap(intent))
        XCTAssertEqual(factory.engines[0].signals, [SIGINT])
        XCTAssertTrue(factory.engines[1].signals.isEmpty)
        XCTAssertEqual(coordinator.session(for: outside.id)?.state, .running)
    }

    func testBatchStopIncludesStoppingCommandsAndCanResendInterrupt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(
            id: "stopping",
            projectID: directory.path,
            name: "Stopping",
            command: "sleep 30",
            workingDirectory: "."
        )
        let fixture = try ProjectRunTestFixture(
            directory: directory,
            configurations: [configuration],
            projectRoots: [directory]
        )
        XCTAssertEqual(fixture.coordinator.run(configuration, projectRoot: directory.path), .started)
        let executionID = try XCTUnwrap(fixture.coordinator.session(for: configuration.id)?.activeExecution?.id)
        fixture.coordinator.stop(executionID: executionID)
        XCTAssertEqual(fixture.coordinator.session(for: configuration.id)?.state, .stopping)
        XCTAssertEqual(fixture.factory.engines[0].signals, [SIGINT])

        XCTAssertTrue(fixture.coordinator.canStopBatch(in: [configuration]))
        let intent = fixture.coordinator.makeBatchStopIntent(in: [configuration])
        XCTAssertEqual(intent?.executionIDs, [executionID])

        fixture.coordinator.submitBatchStop(try XCTUnwrap(intent))

        XCTAssertEqual(fixture.factory.engines[0].signals, [SIGINT, SIGINT])
        XCTAssertEqual(fixture.coordinator.session(for: configuration.id)?.state, .stopping)
    }

    func testCapturingBatchStopIntentDoesNotSendSignals() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(
            id: "cancelled-stop",
            projectID: directory.path,
            name: "Cancelled Stop",
            command: "sleep 30",
            workingDirectory: "."
        )
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)
        let intent = coordinator.makeBatchStopIntent(in: [configuration])
        XCTAssertNotNil(intent)

        XCTAssertTrue(factory.engines[0].signals.isEmpty)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .running)
    }

    func testSubmittingBatchStopSkipsEndedAndReplacementExecutions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ended = ProjectRunConfiguration(
            id: "ended",
            projectID: directory.path,
            name: "Ended",
            command: "run ended",
            workingDirectory: "."
        )
        let replaced = ProjectRunConfiguration(
            id: "replaced",
            projectID: directory.path,
            name: "Replaced",
            command: "run replaced",
            workingDirectory: "."
        )
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [ended, replaced]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(coordinator.run(ended, projectRoot: directory.path), .started)
        XCTAssertEqual(coordinator.run(replaced, projectRoot: directory.path), .started)
        let endedExecutionID = try XCTUnwrap(coordinator.session(for: ended.id)?.activeExecution?.id)
        let replacedExecutionID = try XCTUnwrap(coordinator.session(for: replaced.id)?.activeExecution?.id)
        let intent = coordinator.makeBatchStopIntent(in: [ended, replaced])
        XCTAssertEqual(
            intent?.executionIDs,
            [endedExecutionID, replacedExecutionID]
        )

        factory.engines[0].finish(exitCode: 0)
        factory.engines[1].finish(exitCode: 0)
        XCTAssertEqual(coordinator.run(replaced, projectRoot: directory.path), .started)
        let replacementExecutionID = try XCTUnwrap(coordinator.session(for: replaced.id)?.activeExecution?.id)
        XCTAssertNotEqual(replacementExecutionID, replacedExecutionID)
        let signalCountsBeforeSubmission = factory.engines.map { $0.signals.count }

        coordinator.submitBatchStop(try XCTUnwrap(intent))

        XCTAssertEqual(factory.engines.map { $0.signals.count }, signalCountsBeforeSubmission)
        XCTAssertEqual(coordinator.session(for: ended.id)?.state, .exited(0))
        XCTAssertNil(coordinator.session(for: ended.id)?.failureMessage)
        XCTAssertEqual(coordinator.session(for: replaced.id)?.state, .running)
        XCTAssertEqual(coordinator.session(for: replaced.id)?.activeExecution?.id, replacementExecutionID)
    }

    func testSubmittingBatchStopCancelsPendingRestartWithoutLaunchingReplacement() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(
            id: "restarting",
            projectID: directory.path,
            name: "Restarting",
            command: "sleep 30",
            workingDirectory: "."
        )
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler
        )

        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)
        coordinator.restart(configuration, projectRoot: directory.path)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .restarting)
        XCTAssertTrue(coordinator.canStopBatch(in: [configuration]))
        XCTAssertEqual(factory.engines[0].signals, [SIGINT])

        coordinator.stopBatch(in: [configuration])

        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .stopping)
        XCTAssertEqual(factory.engines[0].signals, [SIGINT, SIGINT])
        XCTAssertTrue(coordinator.canStopBatch(in: [configuration]))
        factory.engines[0].prompt(exitCode: 130)
        while !scheduler.actions.isEmpty { scheduler.runNext() }
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .ready)
        XCTAssertNil(coordinator.session(for: configuration.id)?.activeExecution)
        XCTAssertEqual(factory.engines[0].launches.count, 1)
    }

    func testBatchStopContinuesAfterIndependentStopFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let first = ProjectRunConfiguration(
            id: "first-stop",
            projectID: directory.path,
            name: "First",
            command: "run first",
            workingDirectory: "."
        )
        let second = ProjectRunConfiguration(
            id: "second-stop",
            projectID: directory.path,
            name: "Second",
            command: "run second",
            workingDirectory: "."
        )
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [first, second]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler
        )

        XCTAssertEqual(coordinator.run(first, projectRoot: directory.path), .started)
        XCTAssertEqual(coordinator.run(second, projectRoot: directory.path), .started)
        factory.engines[0].signalSucceeds = false

        let intent = coordinator.makeBatchStopIntent(in: [first, second])
        factory.engines[1].returnsToPromptOnInterrupt = true
        coordinator.submitBatchStop(try XCTUnwrap(intent))

        XCTAssertEqual(factory.engines[0].signals, [SIGINT])
        XCTAssertEqual(factory.engines[1].signals, [SIGINT])
        while !scheduler.actions.isEmpty { scheduler.runNext() }
        XCTAssertEqual(
            coordinator.session(for: first.id)?.state,
            .stopFailed("中断未完成，可再次停止或关闭终端")
        )
        XCTAssertEqual(
            coordinator.session(for: first.id)?.failureMessage,
            "停止失败：中断未完成，可再次停止或关闭终端"
        )
        XCTAssertTrue(coordinator.canStopBatch(in: [first]))
        XCTAssertEqual(coordinator.session(for: second.id)?.state, .ready)
        XCTAssertNil(coordinator.session(for: second.id)?.failureMessage)
        XCTAssertEqual(factory.engines[0].signals, [SIGINT])
        XCTAssertEqual(factory.engines[1].signals, [SIGINT])
    }

    func testBatchStartCandidateSelectionTracksActiveExecutionLifecycleStates() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        func configuration(_ id: String) -> ProjectRunConfiguration {
            ProjectRunConfiguration(
                id: id,
                projectID: projectRoot.path,
                name: id,
                command: "run \(id)",
                workingDirectory: "."
            )
        }
        let inactive = configuration("inactive")
        let stopped = configuration("stopped")
        let exited = configuration("exited")
        let launchFailed = configuration("launch-failed")
        let running = configuration("running")
        let stopFailed = configuration("stop-failed")
        let restartFailed = configuration("restart-failed")
        let restarting = configuration("restarting")
        let configurations = [
            inactive, stopped, exited, launchFailed, running, stopFailed, restartFailed, restarting,
        ]
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: configurations)
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        let factory = FakeProjectRunEngineFactory()
        factory.startErrors = [nil, nil, FakeProjectRunError.launchFailed, nil, nil, nil, nil]
        let scheduler = FakeProjectRunScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler
        )

        XCTAssertEqual(coordinator.run(stopped, projectRoot: projectRoot.path), .started)
        coordinator.stop(configurationID: stopped.id)
        factory.engines[0].prompt(exitCode: 130)
        while !scheduler.actions.isEmpty { scheduler.runNext() }
        XCTAssertEqual(coordinator.session(for: stopped.id)?.state, .ready)

        XCTAssertEqual(coordinator.run(exited, projectRoot: projectRoot.path), .started)
        factory.engines[1].finish(exitCode: 0)
        XCTAssertEqual(coordinator.session(for: exited.id)?.state, .exited(0))

        XCTAssertEqual(
            coordinator.run(launchFailed, projectRoot: projectRoot.path),
            .rejected(FakeProjectRunError.launchFailed.localizedDescription)
        )
        XCTAssertEqual(
            coordinator.session(for: launchFailed.id)?.state,
            .launchFailed(FakeProjectRunError.launchFailed.localizedDescription)
        )

        XCTAssertEqual(coordinator.run(running, projectRoot: projectRoot.path), .started)

        XCTAssertEqual(coordinator.run(stopFailed, projectRoot: projectRoot.path), .started)
        factory.engines[4].signalSucceeds = false
        coordinator.stop(configurationID: stopFailed.id)
        scheduler.runNext()
        XCTAssertEqual(
            coordinator.session(for: stopFailed.id)?.state,
            .stopFailed("中断未完成，可再次停止或关闭终端")
        )

        XCTAssertEqual(coordinator.run(restartFailed, projectRoot: projectRoot.path), .started)
        factory.engines[5].signalSucceeds = false
        coordinator.restart(restartFailed, projectRoot: projectRoot.path)
        for _ in 0..<10 where coordinator.session(for: restartFailed.id)?.state == .restarting {
            scheduler.runNext()
        }
        XCTAssertEqual(
            coordinator.session(for: restartFailed.id)?.state,
            .restartFailed("中断未完成，未发送配置命令")
        )

        XCTAssertEqual(coordinator.run(restarting, projectRoot: projectRoot.path), .started)
        coordinator.restart(restarting, projectRoot: projectRoot.path)
        XCTAssertEqual(coordinator.session(for: restarting.id)?.state, .restarting)

        XCTAssertEqual(
            coordinator.batchStartCandidates(in: configurations).map(\.id),
            [inactive.id, stopped.id, exited.id, launchFailed.id]
        )
        XCTAssertFalse(coordinator.canStartBatch(in: [running, stopFailed, restartFailed, restarting]))
    }

    func testBatchStartKeepsUnknownAvailabilityAsCandidateAndRecordsItsRejection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(
            id: "unknown",
            projectID: projectRoot.path,
            name: "Unknown",
            command: "run unknown",
            workingDirectory: "."
        )
        let fixture = try ProjectRunTestFixture(
            directory: directory,
            configurations: [configuration],
            projectRoots: [projectRoot]
        )
        XCTAssertEqual(fixture.projectsModel.records.first?.availability, .unknown)

        XCTAssertEqual(fixture.coordinator.batchStartCandidates(in: [configuration]).map(\.id), [configuration.id])
        let intent = fixture.coordinator.makeBatchStartIntent(in: [configuration])
        XCTAssertEqual(intent.startRequests.map(\.configuration.id), [configuration.id])

        fixture.coordinator.submitBatchStart(intent)

        let session = try XCTUnwrap(fixture.coordinator.session(for: configuration.id))
        XCTAssertEqual(session.state, .launchFailed("正在确认项目是否可用"))
        XCTAssertEqual(session.currentExecution?.id, session.failureExecution?.id)
        XCTAssertEqual(session.failureExecution?.command, configuration.command)
        XCTAssertEqual(fixture.factory.engines.count, 1)
        XCTAssertTrue(fixture.factory.engines[0].launches.isEmpty)
    }

    func testBatchStartRecordsPreflightFailureAndStartsValidSiblingsIndependently() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let valid = ProjectRunConfiguration(
            id: "valid",
            projectID: projectRoot.path,
            name: "Valid",
            command: "run valid",
            workingDirectory: "."
        )
        let invalid = ProjectRunConfiguration(
            id: "invalid",
            projectID: projectRoot.path,
            name: "Invalid",
            command: "run invalid",
            workingDirectory: "missing"
        )
        let fixture = try ProjectRunTestFixture(
            directory: directory,
            configurations: [valid, invalid],
            projectRoots: [projectRoot]
        )
        fixture.projectsModel.refreshProjects()
        for _ in 0 ..< 100 where fixture.projectsModel.records.contains(where: { $0.availability == .unknown }) {
            try await Task.sleep(for: .milliseconds(10))
        }

        let intent = fixture.coordinator.makeBatchStartIntent(in: [invalid, valid])
        XCTAssertEqual(intent.startRequests.map(\.configuration.id), [valid.id])
        let failedSession = try XCTUnwrap(fixture.coordinator.session(for: invalid.id))
        XCTAssertEqual(
            failedSession.state,
            .launchFailed(ProjectRunConfigurationError.workingDirectoryMissing.localizedDescription)
        )
        XCTAssertEqual(failedSession.currentExecution?.id, failedSession.failureExecution?.id)
        XCTAssertNil(failedSession.failureExecution?.workingDirectory)
        let firstFailureExecutionID = try XCTUnwrap(failedSession.failureExecution?.id)
        _ = fixture.coordinator.makeBatchStartIntent(in: [invalid])
        XCTAssertNotEqual(failedSession.failureExecution?.id, firstFailureExecutionID)

        fixture.coordinator.submitBatchStart(intent)

        XCTAssertEqual(fixture.coordinator.session(for: valid.id)?.state, .running)
        XCTAssertEqual(fixture.factory.engines.last?.commands.first?.command, valid.command)
        let validExecutionID = fixture.coordinator.session(for: valid.id)?.currentExecution?.id
        fixture.coordinator.submitBatchStart(intent)
        XCTAssertEqual(fixture.coordinator.session(for: valid.id)?.currentExecution?.id, validExecutionID)
        XCTAssertEqual(fixture.factory.engines.last?.launches.count, 1)
    }

    func testBatchStartFreezesDraftAndDirectoryWhileRejectingDisabledStateDrift() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        let firstDirectory = projectRoot.appendingPathComponent("first")
        let secondDirectory = projectRoot.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: firstDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        let drafted = ProjectRunConfiguration(
            id: "drafted",
            projectID: projectRoot.path,
            name: "Drafted",
            command: "run saved",
            workingDirectory: "first"
        )
        let disabledAfterReview = ProjectRunConfiguration(
            id: "disabled-after-review",
            projectID: projectRoot.path,
            name: "Disabled after review",
            command: "run disabled",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [drafted, disabledAfterReview])
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        projectsModel.refreshProjects()
        for _ in 0 ..< 100 where projectsModel.records.contains(where: { $0.availability == .unknown }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        let draftCommand = "  run frozen\n"
        XCTAssertTrue(coordinator.updateRunConfiguration(
            drafted,
            name: drafted.name,
            command: draftCommand,
            workingDirectory: drafted.workingDirectory
        ))

        let intent = coordinator.makeBatchStartIntent(in: coordinator.runConfigurations())
        let draftedRequest = try XCTUnwrap(intent.startRequests.first {
            $0.configuration.id == drafted.id
        })
        XCTAssertEqual(draftedRequest.command, draftCommand)
        XCTAssertEqual(draftedRequest.workingDirectory, firstDirectory.path)

        let effectiveDrafted = try XCTUnwrap(coordinator.runConfigurations().first { $0.id == drafted.id })
        let newerDraft = "run newer"
        XCTAssertTrue(coordinator.updateRunConfiguration(
            effectiveDrafted,
            name: effectiveDrafted.name,
            command: newerDraft,
            workingDirectory: "second"
        ))
        XCTAssertTrue(coordinator.setRunConfigurationEnabled(disabledAfterReview, isEnabled: false))

        coordinator.submitBatchStart(intent)

        let launch = try XCTUnwrap(factory.engines.flatMap(\.launches).first)
        XCTAssertEqual(factory.engines.flatMap(\.commands).first?.command, draftCommand)
        XCTAssertEqual(launch.workingDirectory, firstDirectory.path)
        XCTAssertEqual(coordinator.session(for: drafted.id)?.currentExecution?.command, draftCommand)
        let disabledSession = try XCTUnwrap(coordinator.session(for: disabledAfterReview.id))
        XCTAssertEqual(disabledSession.state, .launchFailed("运行配置已禁用"))
        XCTAssertEqual(disabledSession.currentExecution?.id, disabledSession.failureExecution?.id)
        let savedDrafted = try XCTUnwrap(try store.load().runConfigurations.first { $0.id == drafted.id })
        XCTAssertEqual(savedDrafted.command, draftCommand)
        XCTAssertEqual(savedDrafted.workingDirectory, "second")
        XCTAssertTrue(coordinator.hasCommandDraft(configurationID: drafted.id))
        XCTAssertEqual(
            coordinator.runConfigurations().first { $0.id == drafted.id }?.command,
            newerDraft
        )
    }

    func testBatchStartRecordsActiveExecutionConflictWithoutReplacingTheRunningExecution() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(
            id: "conflict",
            projectID: projectRoot.path,
            name: "Conflict",
            command: "run conflict",
            workingDirectory: "."
        )
        let fixture = try ProjectRunTestFixture(
            directory: directory,
            configurations: [configuration],
            projectRoots: [projectRoot]
        )
        fixture.projectsModel.refreshProjects()
        for _ in 0 ..< 100 where fixture.projectsModel.records.contains(where: { $0.availability == .unknown }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let intent = fixture.coordinator.makeBatchStartIntent(in: [configuration])
        XCTAssertEqual(fixture.coordinator.run(configuration, projectRoot: projectRoot.path), .started)
        let runningExecutionID = try XCTUnwrap(
            fixture.coordinator.session(for: configuration.id)?.activeExecution?.id
        )

        fixture.coordinator.submitBatchStart(intent)

        let session = try XCTUnwrap(fixture.coordinator.session(for: configuration.id))
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(session.activeExecution?.id, runningExecutionID)
        XCTAssertEqual(session.currentExecution?.id, runningExecutionID)
        XCTAssertNotEqual(session.failureExecution?.id, runningExecutionID)
        XCTAssertEqual(session.failureMessage, "终端正忙，请停止或重启当前命令")
        XCTAssertEqual(fixture.factory.engines[0].launches.count, 1)
    }

    func testBatchStartRejectsChangedWorkingDirectoryWithoutBlockingSibling() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        let firstTarget = projectRoot.appendingPathComponent("first")
        let secondTarget = projectRoot.appendingPathComponent("second")
        let current = projectRoot.appendingPathComponent("current")
        try FileManager.default.createDirectory(at: firstTarget, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondTarget, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: current, withDestinationURL: firstTarget)
        let changed = ProjectRunConfiguration(
            id: "changed",
            projectID: projectRoot.path,
            name: "Changed",
            command: "run changed",
            workingDirectory: "current"
        )
        let sibling = ProjectRunConfiguration(
            id: "sibling",
            projectID: projectRoot.path,
            name: "Sibling",
            command: "run sibling",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [changed, sibling])
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        projectsModel.refreshProjects()
        for _ in 0 ..< 100 where projectsModel.records.contains(where: { $0.availability == .unknown }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        let intent = coordinator.makeBatchStartIntent(in: [changed, sibling])
        XCTAssertEqual(intent.startRequests.first?.workingDirectory, firstTarget.path)
        try FileManager.default.removeItem(at: current)
        try FileManager.default.createSymbolicLink(at: current, withDestinationURL: secondTarget)

        coordinator.submitBatchStart(intent)

        XCTAssertEqual(
            coordinator.session(for: changed.id)?.state,
            .launchFailed(ProjectRunLaunchError.reviewedWorkingDirectoryChanged.localizedDescription)
        )
        XCTAssertEqual(coordinator.session(for: changed.id)?.currentExecution?.workingDirectory, firstTarget.path)
        XCTAssertEqual(coordinator.session(for: sibling.id)?.state, .running)
        XCTAssertEqual(factory.engines.last?.commands.first?.command, sibling.command)
    }

    func testBatchStartRejectsRemovedProjectRootWithoutBlockingSibling() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let removedRoot = directory.appendingPathComponent("removed")
        let survivingRoot = directory.appendingPathComponent("surviving")
        try FileManager.default.createDirectory(at: removedRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: survivingRoot, withIntermediateDirectories: true)
        let removed = ProjectRunConfiguration(
            id: "removed",
            projectID: removedRoot.path,
            name: "Removed",
            command: "run removed",
            workingDirectory: "."
        )
        let surviving = ProjectRunConfiguration(
            id: "surviving",
            projectID: survivingRoot.path,
            name: "Surviving",
            command: "run surviving",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [removed, surviving])
        document.records = [removedRoot.path, survivingRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        projectsModel.refreshProjects()
        for _ in 0 ..< 100 where projectsModel.records.contains(where: { $0.availability == .unknown }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        let intent = coordinator.makeBatchStartIntent(in: [removed, surviving])
        XCTAssertNotNil(coordinator.removeProjects(projectIDs: [removedRoot.path]))

        coordinator.submitBatchStart(intent)

        let removedSession = try XCTUnwrap(coordinator.session(for: removed.id))
        XCTAssertEqual(removedSession.state, .launchFailed("所属项目记录不存在"))
        XCTAssertEqual(removedSession.currentExecution?.id, removedSession.failureExecution?.id)
        XCTAssertEqual(coordinator.session(for: surviving.id)?.state, .running)
        XCTAssertEqual(factory.engines.count, 2)
        XCTAssertTrue(factory.engines[0].launches.isEmpty)
        XCTAssertEqual(factory.engines[1].commands.first?.command, surviving.command)
    }

    func testBatchStartPersistsSuccessfulDraftsWithoutBlockingOnSiblingLaunchFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let failed = ProjectRunConfiguration(
            id: "failed",
            projectID: projectRoot.path,
            name: "Failed",
            command: "run saved failed",
            workingDirectory: "."
        )
        let successful = ProjectRunConfiguration(
            id: "successful",
            projectID: projectRoot.path,
            name: "Successful",
            command: "run saved successful",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [failed, successful])
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        projectsModel.refreshProjects()
        for _ in 0 ..< 100 where projectsModel.records.contains(where: { $0.availability == .unknown }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let factory = FakeProjectRunEngineFactory()
        factory.startErrors = [FakeProjectRunError.launchFailed, nil]
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        let failedDraft = "run draft failed"
        let successfulDraft = "run draft successful"
        XCTAssertTrue(coordinator.updateRunConfiguration(
            failed,
            name: failed.name,
            command: failedDraft,
            workingDirectory: failed.workingDirectory
        ))
        XCTAssertTrue(coordinator.updateRunConfiguration(
            successful,
            name: successful.name,
            command: successfulDraft,
            workingDirectory: successful.workingDirectory
        ))

        coordinator.startBatch(in: coordinator.runConfigurations())

        XCTAssertEqual(
            coordinator.session(for: failed.id)?.state,
            .launchFailed(FakeProjectRunError.launchFailed.localizedDescription)
        )
        XCTAssertEqual(coordinator.session(for: successful.id)?.state, .running)
        XCTAssertEqual(factory.engines.count, 2)
        XCTAssertTrue(coordinator.hasCommandDraft(configurationID: failed.id))
        XCTAssertFalse(coordinator.hasCommandDraft(configurationID: successful.id))
        let savedConfigurations = try store.load().runConfigurations
        XCTAssertEqual(savedConfigurations.first { $0.id == failed.id }?.command, failed.command)
        XCTAssertEqual(savedConfigurations.first { $0.id == successful.id }?.command, successfulDraft)
    }

    func testActiveConfigurationMustStopBeforeDisabling() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument()
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        let configuration = try XCTUnwrap(projectsModel.createRunConfiguration(
            projectID: projectRoot.path,
            name: "开发服务器",
            command: "npm run dev",
            workingDirectory: "."
        ))
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: { FakeProjectRunEngine() },
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        XCTAssertEqual(coordinator.run(configuration, projectRoot: projectRoot.path), .started)

        XCTAssertFalse(coordinator.setRunConfigurationEnabled(configuration, isEnabled: false))
        XCTAssertTrue(try XCTUnwrap(projectsModel.runConfigurations().first).isEnabled)
    }

    func testSessionKeepsLaunchFactsAndOnlyRecordsUnexpectedFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let factory = FakeProjectRunEngineFactory()
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: directory.path,
            name: "开发服务器",
            command: "npm run dev",
            workingDirectory: "."
        )
        let projectsModel = try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration])
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)
        let firstSession = try XCTUnwrap(coordinator.session(for: configuration.id))
        XCTAssertEqual(firstSession.lastSuccessfulCommand, configuration.command)
        XCTAssertNotNil(firstSession.startedAt)
        XCTAssertEqual(firstSession.ownedProcessIDs, [42])

        factory.engines[0].finish(exitCode: 2)
        XCTAssertEqual(firstSession.failureMessage, "命令以状态码 2 退出")
        XCTAssertNotNil(firstSession.failureAt)

        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)
        XCTAssertNil(firstSession.failureMessage)
        coordinator.stop(configurationID: configuration.id)
        factory.engines[0].finish(exitCode: 130)
        XCTAssertNil(firstSession.failureMessage)
    }

    func testSuccessiveStartsCreateDistinctExecutionsWhileReusingSession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let factory = FakeProjectRunEngineFactory()
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: directory.path,
            name: "开发服务器",
            command: "npm run dev",
            workingDirectory: "."
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        let terminal = session.terminalView
        let firstExecution = try XCTUnwrap(session.currentExecution)
        XCTAssertEqual(firstExecution.configurationID, configuration.id)
        XCTAssertEqual(firstExecution.command, configuration.command)
        XCTAssertEqual(firstExecution.projectRoot, directory.path)
        XCTAssertEqual(firstExecution.workingDirectory, directory.path)
        XCTAssertEqual(session.activeExecution?.id, firstExecution.id)

        factory.engines[0].finish(exitCode: 0)
        XCTAssertNil(session.activeExecution)
        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)

        let secondExecution = try XCTUnwrap(session.currentExecution)
        XCTAssertNotEqual(secondExecution.id, firstExecution.id)
        XCTAssertEqual(session.activeExecution?.id, secondExecution.id)
        XCTAssertTrue(coordinator.session(for: configuration.id) === session)
        XCTAssertTrue(session.terminalView === terminal)
        XCTAssertEqual(factory.engines.count, 1)
        XCTAssertEqual(factory.engines[0].launches.count, 2)
    }

    func testLaunchFailureHasItsOwnExecutionIdentityBeforeRetry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let factory = FakeProjectRunEngineFactory()
        factory.startError = FakeProjectRunError.launchFailed
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: directory.path,
            name: "开发服务器",
            command: "npm run dev",
            workingDirectory: "."
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(
            coordinator.run(configuration, projectRoot: directory.path),
            .rejected(FakeProjectRunError.launchFailed.localizedDescription)
        )
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        let failedExecution = try XCTUnwrap(session.currentExecution)
        XCTAssertEqual(session.state, .launchFailed(FakeProjectRunError.launchFailed.localizedDescription))
        XCTAssertNil(session.activeExecution)

        factory.engines[0].startError = nil
        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)

        let retryExecution = try XCTUnwrap(session.currentExecution)
        XCTAssertNotEqual(retryExecution.id, failedExecution.id)
        XCTAssertEqual(session.activeExecution?.id, retryExecution.id)
        XCTAssertEqual(factory.engines[0].launches.count, 1)
    }

    func testRestartPreflightFailureHasDistinctExecutionIdentityWithoutReplacingActiveExecution() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        let workingDirectory = projectRoot.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(
            id: "restart-preflight",
            projectID: projectRoot.path,
            name: "Restart Preflight",
            command: "run restart",
            workingDirectory: "app"
        )
        let fixture = try ProjectRunTestFixture(
            directory: directory,
            configurations: [configuration],
            projectRoots: [projectRoot]
        )
        XCTAssertEqual(fixture.coordinator.run(configuration, projectRoot: projectRoot.path), .started)
        let session = try XCTUnwrap(fixture.coordinator.session(for: configuration.id))
        let activeExecutionID = try XCTUnwrap(session.activeExecution?.id)
        try FileManager.default.removeItem(at: workingDirectory)

        fixture.coordinator.restart(configuration, projectRoot: projectRoot.path)

        XCTAssertEqual(
            session.state,
            .restartFailed(ProjectRunConfigurationError.workingDirectoryMissing.localizedDescription)
        )
        XCTAssertEqual(session.activeExecution?.id, activeExecutionID)
        XCTAssertEqual(session.currentExecution?.id, activeExecutionID)
        XCTAssertNotEqual(session.failureExecution?.id, activeExecutionID)
        XCTAssertNil(session.failureExecution?.workingDirectory)
        XCTAssertEqual(fixture.factory.engines[0].launches.count, 1)
        XCTAssertTrue(fixture.factory.engines[0].signals.isEmpty)
    }

    func testLaunchRejectsAWorkingDirectoryChangedAfterFreezing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        let firstTarget = projectRoot.appendingPathComponent("first")
        let secondTarget = projectRoot.appendingPathComponent("second")
        let workingDirectory = projectRoot.appendingPathComponent("current")
        try FileManager.default.createDirectory(at: firstTarget, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondTarget, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: workingDirectory, withDestinationURL: firstTarget)
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: projectRoot.path,
            name: "开发服务器",
            command: "npm run dev",
            workingDirectory: "current"
        )

        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [configuration], projectRoots: [projectRoot])
        let factory = fixture.factory
        fixture.projectsModel.refreshProjects()
        for _ in 0 ..< 100 where fixture.projectsModel.isRefreshingProjects { try await Task.sleep(for: .milliseconds(10)) }
        let coordinator = fixture.coordinator
        let intent = coordinator.makeBatchStartIntent(in: [configuration])
        let request = try XCTUnwrap(intent.startRequests.first)
        XCTAssertEqual(request.workingDirectory, firstTarget.path)
        try FileManager.default.removeItem(at: workingDirectory)
        try FileManager.default.createSymbolicLink(at: workingDirectory, withDestinationURL: secondTarget)

        coordinator.submitBatchStart(intent)
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        XCTAssertEqual(session.currentExecution?.workingDirectory, firstTarget.path)
        XCTAssertEqual(
            session.state,
            .launchFailed(ProjectRunLaunchError.reviewedWorkingDirectoryChanged.localizedDescription)
        )
        XCTAssertNil(session.activeExecution)
        XCTAssertEqual(factory.engines.first?.launches.count, 0)
    }

    func testExecutionAwareStopIgnoresEndedAndReplacedExecutions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let factory = FakeProjectRunEngineFactory()
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: directory.path,
            name: "开发服务器",
            command: "npm run dev",
            workingDirectory: "."
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        let firstExecutionID = try XCTUnwrap(session.currentExecution?.id)
        let engine = try XCTUnwrap(factory.engines.first)

        engine.finish(exitCode: 0)
        let endedSignalCount = engine.signals.count
        coordinator.stop(executionID: firstExecutionID)
        XCTAssertEqual(engine.signals.count, endedSignalCount)
        XCTAssertEqual(session.state, .exited(0))

        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)
        let replacementExecutionID = try XCTUnwrap(session.currentExecution?.id)
        XCTAssertNotEqual(replacementExecutionID, firstExecutionID)
        let replacementSignalCount = engine.signals.count

        coordinator.stop(executionID: firstExecutionID)
        XCTAssertEqual(engine.signals.count, replacementSignalCount)
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(session.activeExecution?.id, replacementExecutionID)

        coordinator.stop(executionID: replacementExecutionID)
        XCTAssertEqual(engine.signals.last, SIGINT)
        XCTAssertEqual(session.state, .stopping)
    }

    func testRemovingProjectRecordPreservesSessionsAndRequiresExplicitDetachmentAfterReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstRoot = directory.appendingPathComponent("first")
        let secondRoot = directory.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
        let first = ProjectRunConfiguration(
            id: "first",
            projectID: firstRoot.path,
            name: "前端",
            command: "sleep 30",
            workingDirectory: "."
        )
        let second = ProjectRunConfiguration(
            id: "second",
            projectID: secondRoot.path,
            name: "后端",
            command: "sleep 30",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [first, second])
        document.records = [firstRoot.path, secondRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        for configuration in [first, second] {
            XCTAssertEqual(coordinator.run(
                configuration,
                projectRoot: configuration.projectID
            ), .started)
        }
        factory.engines[0].signalSucceeds = false

        let session = try XCTUnwrap(coordinator.session(for: first.id))
        let executionID = session.activeExecution?.id
        let summary = coordinator.removeProjects(projectIDs: [firstRoot.path])

        XCTAssertEqual(summary, ProjectRemovalSummary(projectCount: 1, ignoredProjectCount: 0))
        XCTAssertTrue(factory.engines[0].signals.isEmpty)
        XCTAssertTrue(factory.engines[1].signals.isEmpty)
        XCTAssertTrue(coordinator.session(for: first.id) === session)
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(session.activeExecution?.id, executionID)
        XCTAssertNotNil(coordinator.session(for: second.id))
        XCTAssertEqual(Set(projectsModel.runConfigurations().map(\.id)), [first.id, second.id])
        XCTAssertEqual(Set(try store.load().runConfigurations.map(\.id)), [first.id, second.id])

        let stale = try XCTUnwrap(coordinator.runConfigurations().first { $0.id == first.id })
        XCTAssertTrue(coordinator.updateRunConfiguration(
            stale, name: "已删除项目的服务", command: "pwd", workingDirectory: stale.workingDirectory
        ))
        XCTAssertEqual(session.activeExecution?.id, executionID)
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(session.activeExecution?.command, first.command)
        XCTAssertEqual(try store.load().runConfigurations.first { $0.id == first.id }?.name, "已删除项目的服务")

        let reloadedModel = ProjectsViewModel(store: store)
        let relaunchedCoordinator = ProjectRunCoordinator(
            projectsModel: reloadedModel,
            makeEngine: FakeProjectRunEngineFactory().makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        var retained = try XCTUnwrap(relaunchedCoordinator.runConfigurations().first { $0.id == first.id })
        XCTAssertEqual(retained.projectID, first.projectID)
        guard case .rejected = relaunchedCoordinator.run(retained) else { return XCTFail("失效关联不能启动") }
        reloadedModel.addDirect([firstRoot])
        guard case .rejected = relaunchedCoordinator.run(retained) else { return XCTFail("同目录新记录不能恢复旧关联") }
        retained.projectID = nil
        XCTAssertTrue(reloadedModel.updateRunConfiguration(
            retained, name: retained.name, command: retained.command, workingDirectory: retained.workingDirectory
        ))
        let detached = try XCTUnwrap(reloadedModel.runConfigurations().first { $0.id == first.id })
        XCTAssertEqual(detached.workingDirectory, firstRoot.path)
        XCTAssertEqual(relaunchedCoordinator.run(detached), .started)
        XCTAssertEqual(relaunchedCoordinator.session(for: first.id)?.activeExecution?.workingDirectory, firstRoot.path)
        XCTAssertEqual(relaunchedCoordinator.run(second, projectRoot: secondRoot.path), .started)
    }

    func testFailedProjectRemovalPreservesSessionsConfigurations() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        let storageDirectory = directory.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: projectRoot.path,
            name: "服务",
            command: "sleep 30",
            workingDirectory: "."
        )
        let store = ProjectRecordStore(fileURL: storageDirectory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: [configuration])
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        let factory = FakeProjectRunEngineFactory()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        XCTAssertEqual(coordinator.run(
            configuration,
            projectRoot: projectRoot.path
        ), .started)
        try FileManager.default.removeItem(at: storageDirectory)
        try Data().write(to: storageDirectory)

        XCTAssertNil(coordinator.removeProjects(projectIDs: [projectRoot.path]))
        XCTAssertTrue(factory.engines[0].signals.isEmpty)
        XCTAssertNotNil(coordinator.session(for: configuration.id))
        XCTAssertEqual(projectsModel.runConfigurations(), [configuration])

        let relaunchedCoordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: FakeProjectRunEngineFactory().makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        XCTAssertEqual(
            relaunchedCoordinator.run(configuration, projectRoot: projectRoot.path),
            .started
        )
    }

    func testFirstRunLaunchesImmediatelyAndCanRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        let workingDirectory = projectRoot.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let factory = FakeProjectRunEngineFactory()
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: projectRoot.path,
            name: "开发服务器",
            command: "printf '\u{1b}[31mred\u{1b}[0m\\n'",
            workingDirectory: "scripts"
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: store, configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(coordinator.run(configuration, projectRoot: projectRoot.path), .started)
        let engine = try XCTUnwrap(factory.engines.first)
        XCTAssertEqual(engine.launches, [
            .init(
                executable: "/bin/zsh",
                arguments: ["-i"],
                loginName: "-zsh",
                workingDirectory: workingDirectory.path
            ),
        ])
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .running)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.lastSuccessfulCommand, configuration.command)

        let relaunchedFactory = FakeProjectRunEngineFactory()
        let relaunchedCoordinator = ProjectRunCoordinator(
            projectsModel: ProjectsViewModel(store: store),
            makeEngine: relaunchedFactory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        XCTAssertEqual(relaunchedCoordinator.run(configuration, projectRoot: projectRoot.path), .started)
        XCTAssertEqual(relaunchedFactory.engines.count, 1)
    }

    func testCoordinatorCommitsAnEditedCommandOnlyAfterLaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: projectRoot.path,
            name: "服务",
            command: "printf old",
            workingDirectory: "."
        )
        var document = ProjectRecordDocument(runConfigurations: [configuration])
        document.records = [projectRoot.path].map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) }
        try store.save(document)
        let projectsModel = ProjectsViewModel(store: store)
        let factory = FakeProjectRunEngineFactory()
        factory.startError = FakeProjectRunError.launchFailed
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )
        let draft = "  printf new\n"

        XCTAssertTrue(coordinator.updateRunConfiguration(
            configuration,
            name: configuration.name,
            command: draft,
            workingDirectory: configuration.workingDirectory
        ))
        let staged = try XCTUnwrap(coordinator.runConfigurations().first)
        XCTAssertEqual(staged.command, draft)
        XCTAssertEqual(try store.load().runConfigurations.first?.command, configuration.command)
        guard case .rejected = coordinator.run(staged, projectRoot: projectRoot.path) else {
            return XCTFail("启动失败必须保留 launch draft")
        }
        XCTAssertEqual(try store.load().runConfigurations.first?.command, configuration.command)

        factory.engines[0].startError = nil
        XCTAssertEqual(coordinator.run(staged, projectRoot: projectRoot.path), .started)
        XCTAssertEqual(try store.load().runConfigurations.first?.command, draft)
        XCTAssertEqual(coordinator.runConfigurations().first?.command, draft)
    }

    func testClosingTerminalEscalatesAndApplicationExitKillsLiveSessions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let first = ProjectRunConfiguration(
            id: "first",
            projectID: projectRoot.path,
            name: "服务",
            command: "sleep 30",
            workingDirectory: "."
        )
        let second = ProjectRunConfiguration(
            id: "second",
            projectID: projectRoot.path,
            name: "工作进程",
            command: "sleep 30 & wait",
            workingDirectory: "."
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [first, second]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler
        )

        XCTAssertEqual(coordinator.run(first, projectRoot: projectRoot.path), .started)
        XCTAssertEqual(coordinator.run(first, projectRoot: projectRoot.path), .rejected("终端正忙，请停止或重启当前命令"))

        let retainedSession = try XCTUnwrap(coordinator.session(for: first.id))
        coordinator.closeTerminal(configurationID: first.id)

        let firstEngine = try XCTUnwrap(factory.engines.first)
        firstEngine.clearsOwnedProcessesOnKill = false
        XCTAssertEqual(retainedSession.state, .stopping)
        XCTAssertEqual(firstEngine.signals, [SIGHUP])
        firstEngine.finish(exitCode: 130)
        XCTAssertEqual(retainedSession.state, .stopping)
        scheduler.runNext()
        XCTAssertEqual(firstEngine.signals, [SIGHUP, SIGTERM])
        scheduler.runNext()
        XCTAssertEqual(firstEngine.signals, [SIGHUP, SIGTERM, SIGKILL, 0])
        XCTAssertEqual(retainedSession.state, .stopping)
        firstEngine.ownedProcessIDs = []
        scheduler.runNext()
        XCTAssertEqual(retainedSession.state, .stopped(130))
        XCTAssertNil(retainedSession.failureMessage)

        XCTAssertEqual(coordinator.run(second, projectRoot: projectRoot.path), .started)
        let secondEngine = try XCTUnwrap(factory.engines.last)
        secondEngine.signalSucceeds = false
        XCTAssertFalse(coordinator.terminateAllForApplicationExit())
        XCTAssertEqual(coordinator.session(for: second.id)?.state, .stopping)
        XCTAssertEqual(firstEngine.signals, [SIGHUP, SIGTERM, SIGKILL, 0, 0])
        XCTAssertFalse(coordinator.sessions.isEmpty)
        secondEngine.signalSucceeds = true
        XCTAssertTrue(coordinator.terminateAllForApplicationExit())
        XCTAssertEqual(secondEngine.signals, [SIGKILL, SIGKILL])
        XCTAssertTrue(coordinator.sessions.isEmpty)
    }

    func testRestartWaitsForPromptAndCanBeCancelled() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: directory.path,
            name: "服务",
            command: "sleep 30",
            workingDirectory: "."
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler
        )

        XCTAssertEqual(coordinator.run(configuration, projectRoot: directory.path), .started)
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        let firstExecutionID = try XCTUnwrap(session.currentExecution?.id)
        let engine = try XCTUnwrap(factory.engines.first)
        let terminal = engine.terminalView

        engine.signalSucceeds = false
        coordinator.restart(configuration, projectRoot: directory.path)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .restarting)
        XCTAssertEqual(engine.launches.count, 1)
        scheduler.runNext()
        XCTAssertEqual(
            coordinator.session(for: configuration.id)?.state,
            .restartFailed("中断未完成，未发送配置命令")
        )
        XCTAssertEqual(engine.launches.count, 1)
        XCTAssertEqual(session.activeExecution?.id, firstExecutionID)

        engine.signalSucceeds = true
        coordinator.restart(configuration, projectRoot: directory.path)
        engine.prompt(exitCode: 130)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .running)
        XCTAssertEqual(engine.commands.count, 2)
        let restartedExecutionID = try XCTUnwrap(session.currentExecution?.id)
        XCTAssertNotEqual(restartedExecutionID, firstExecutionID)
        XCTAssertEqual(session.activeExecution?.id, restartedExecutionID)
        XCTAssertTrue(coordinator.session(for: configuration.id)?.terminalView === terminal)

        coordinator.restart(configuration, projectRoot: directory.path)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .restarting)
        coordinator.stop(configurationID: configuration.id)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .stopping)
        engine.prompt(exitCode: 130)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .ready)
        XCTAssertNil(session.activeExecution)
        XCTAssertEqual(session.currentExecution?.id, restartedExecutionID)
        XCTAssertEqual(engine.commands.count, 2)
    }

    func testClosingFailureRetainsTerminalUntilOwnedProcessesExit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: directory.path,
            name: "服务",
            command: "sleep 30",
            workingDirectory: "."
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler
        )

        XCTAssertEqual(coordinator.run(
            configuration,
            projectRoot: directory.path
        ), .started)
        let engine = try XCTUnwrap(factory.engines.first)
        engine.signalSucceeds = false

        coordinator.closeTerminal(configurationID: configuration.id)
        scheduler.runNext()
        scheduler.runNext()

        XCTAssertEqual(
            coordinator.session(for: configuration.id)?.state,
            .stopFailed("仍有进程未退出")
        )
        XCTAssertEqual(
            coordinator.session(for: configuration.id)?.failureMessage,
            "停止失败：仍有进程未退出"
        )
        XCTAssertTrue(coordinator.session(for: configuration.id)?.state.isLive == true)

        coordinator.restart(configuration)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .stopFailed("仍有进程未退出"))
        XCTAssertEqual(engine.commands.count, 1, "清理失败的终端不能重新执行命令")
        engine.signalSucceeds = true
        engine.ownedProcessIDs = []
        // The shell exit notification may already have arrived before the timeout.
        XCTAssertFalse(scheduler.actions.isEmpty, "停止失败后必须继续只读复查")
        if !scheduler.actions.isEmpty { scheduler.runNext() }

        XCTAssertNil(coordinator.session(for: configuration.id))
        XCTAssertNil(coordinator.session(for: configuration.id)?.failureMessage)
    }

    func testUnexpectedExitCleanupFailureConvergesAndKeepsExitSemantics() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: directory.path,
            name: "服务",
            command: "exit 2",
            workingDirectory: "."
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler
        )

        XCTAssertEqual(coordinator.run(
            configuration,
            projectRoot: directory.path
        ), .started)
        let engine = try XCTUnwrap(factory.engines.first)
        engine.signalSucceeds = false

        engine.finish(exitCode: 2)
        for _ in 0..<10 { scheduler.runNext() }

        XCTAssertEqual(
            coordinator.session(for: configuration.id)?.state,
            .stopFailed("仍有进程未退出")
        )

        engine.signalSucceeds = true
        engine.ownedProcessIDs = []
        engine.finish(exitCode: 2)

        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .exited(2))
        XCTAssertEqual(
            coordinator.session(for: configuration.id)?.failureMessage,
            "命令以状态码 2 退出"
        )
    }

    func testRerunRevalidatesPathAndShellWithoutDiscardingTheTerminal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        let workingDirectory = projectRoot.appendingPathComponent("scripts")
        let outside = directory.appendingPathComponent("outside")
        for item in [workingDirectory, outside] {
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        }
        let factory = FakeProjectRunEngineFactory()
        let shellProvider = FakeProjectRunShellProvider(path: "/bin/zsh")
        let configuration = ProjectRunConfiguration(
            id: "run",
            projectID: projectRoot.path,
            name: "测试",
            command: "exit 7",
            workingDirectory: "scripts"
        )
        let coordinator = ProjectRunCoordinator(
            projectsModel: try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [configuration]),
            makeEngine: factory.makeEngine,
            shellProvider: shellProvider,
            scheduler: FakeProjectRunScheduler()
        )

        XCTAssertEqual(coordinator.run(configuration, projectRoot: projectRoot.path), .started)
        let session = try XCTUnwrap(coordinator.session(for: configuration.id))
        let engine = try XCTUnwrap(factory.engines.first)
        let retainedTerminal = engine.terminalView
        engine.finish(exitCode: 7)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.state, .exited(7))

        var rerun = configuration
        rerun.command = "exit 0"
        XCTAssertEqual(coordinator.run(rerun, projectRoot: projectRoot.path), .started)
        XCTAssertTrue(coordinator.session(for: configuration.id)?.terminalView === retainedTerminal)
        engine.finish(exitCode: 0)
        let successfulExecutionID = try XCTUnwrap(session.currentExecution?.id)

        try FileManager.default.removeItem(at: workingDirectory)
        try FileManager.default.createSymbolicLink(at: workingDirectory, withDestinationURL: outside.appendingPathComponent("missing"))
        guard case .rejected = coordinator.run(rerun, projectRoot: projectRoot.path) else {
            return XCTFail("失效符号链接必须拒绝")
        }
        XCTAssertEqual(engine.launches.count, 2)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.lastSuccessfulCommand, "exit 0")
        let preflightFailureExecution = try XCTUnwrap(session.currentExecution)
        XCTAssertNotEqual(preflightFailureExecution.id, successfulExecutionID)
        XCTAssertEqual(preflightFailureExecution.id, session.failureExecution?.id)
        XCTAssertNil(preflightFailureExecution.workingDirectory)
        XCTAssertNil(session.activeExecution)

        try FileManager.default.removeItem(at: workingDirectory)
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: false)
        shellProvider.error = FakeProjectRunError.unavailableShell
        guard case .rejected = coordinator.run(rerun, projectRoot: projectRoot.path) else {
            return XCTFail("Default Login Shell 不可用时必须拒绝")
        }
        XCTAssertEqual(engine.launches.count, 2)
        XCTAssertEqual(coordinator.session(for: configuration.id)?.lastSuccessfulCommand, "exit 0")
        let shellFailureExecution = try XCTUnwrap(session.currentExecution)
        XCTAssertNotEqual(shellFailureExecution.id, successfulExecutionID)
        XCTAssertEqual(shellFailureExecution.workingDirectory, workingDirectory.path)
        XCTAssertNil(session.activeExecution)

        coordinator.closeTerminal(configurationID: configuration.id)
        XCTAssertNil(coordinator.session(for: configuration.id))
        shellProvider.error = nil
        XCTAssertEqual(coordinator.run(rerun, projectRoot: projectRoot.path), .started)
        XCTAssertEqual(factory.engines.count, 2)
        XCTAssertFalse(coordinator.session(for: configuration.id)?.terminalView === retainedTerminal)
    }

    func testRealSwiftTermAcceptanceCoversANSIInputResizeInterruptAndExitCode() async throws {
        let engine = SwiftTermProjectRunEngine()
        engine.terminal.frame = NSRect(x: 0, y: 0, width: 900, height: 360)
        let exited = expectation(description: "真实 SwiftTerm 会话退出")
        var exitCode: Int32?
        engine.onExit = { code in
            exitCode = code
            exited.fulfill()
        }
        let command = #"printf '\033[31mANSI\033[0m\n'; read value; printf 'INPUT:%s\n' "$value"; /bin/sh -c 'trap "exit 7" INT; printf "READY\n"; while :; do :; done'"#
        func output() -> String {
            String(
                data: engine.terminal.terminal.getBufferAsData(kind: .normal),
                encoding: .utf8
            ) ?? ""
        }

        try engine.start(
            executable: "/bin/zsh",
            arguments: ["-i", "-c", command],
            loginName: "-zsh",
            workingDirectory: FileManager.default.temporaryDirectory.path
        )
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !output().contains("ANSI"), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let input = Array("hello\n".utf8)
        engine.terminal.process.send(data: input[...])
        engine.terminal.setFrameSize(NSSize(width: 720, height: 300))
        while !output().contains("READY"), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(output().contains("READY"))
        let interrupt: [UInt8] = [0x03]
        engine.terminal.process.send(data: interrupt[...])

        await fulfillment(of: [exited], timeout: 5)
        let renderedOutput = output()
        XCTAssertEqual(exitCode, 7, renderedOutput)
        XCTAssertTrue(renderedOutput.contains("ANSI"))
        XCTAssertTrue(renderedOutput.contains("INPUT:hello"))
    }

    func testClearingTerminalRemovesVisibleContentAndScrollback() {
        let engine = SwiftTermProjectRunEngine()
        engine.terminal.feed(text: (1...100).map { "HISTORY:\($0)\n" }.joined())
        engine.terminal.feed(text: "\u{1B}[?1049hALTERNATE")

        engine.clearTerminal()

        for kind in [Terminal.BufferKind.normal, .alt] {
            let output = String(
                data: engine.terminal.terminal.getBufferAsData(kind: kind),
                encoding: .utf8
            ) ?? ""
            XCTAssertFalse(output.contains("HISTORY:"))
            XCTAssertFalse(output.contains("ALTERNATE"))
        }
    }

    func testRealSwiftTermRetainsHistoryWhenExpandedTerminalReturnsToDetailSize() async throws {
        let engine = SwiftTermProjectRunEngine()
        let exited = expectation(description: "终端退出")
        engine.onExit = { _ in exited.fulfill() }
        func terminalOutput() -> String {
            String(
                data: engine.terminal.terminal.getBufferAsData(kind: .normal),
                encoding: .utf8
            ) ?? ""
        }
        let model = ExpandedTerminalHarnessModel()
        let host = NSHostingController(rootView: ExpandedTerminalHarness(
            model: model,
            terminalView: engine.terminal
        ))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 392, height: 280))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        try engine.start(
            executable: "/bin/zsh",
            arguments: ["-f", "-c", "for i in {1..1500}; do printf 'HISTORY:%05d\\n' $i; done; sleep 30"],
            loginName: "-zsh",
            workingDirectory: FileManager.default.temporaryDirectory.path
        )
        let clock = ContinuousClock()
        var deadline = clock.now.advanced(by: .seconds(5))
        while !terminalOutput().contains("HISTORY:01500"), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(terminalOutput().contains("HISTORY:00001"), "after detail mounting")
        XCTAssertTrue(terminalOutput().contains("HISTORY:01500"), "after detail mounting")

        model.isExpanded = true
        deadline = clock.now.advanced(by: .seconds(2))
        while engine.terminal.window === window, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(engine.terminal.window)
        XCTAssertTrue(terminalOutput().contains("HISTORY:00001"), "after expanding")
        XCTAssertTrue(terminalOutput().contains("HISTORY:01500"), "after expanding")

        model.isExpanded = false
        deadline = clock.now.advanced(by: .seconds(2))
        while engine.terminal.window !== window, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let output = terminalOutput()
        XCTAssertTrue(engine.terminal.window === window)
        XCTAssertNotNil(engine.terminal.superview)
        XCTAssertLessThanOrEqual(engine.terminal.bounds.width, 392)
        XCTAssertTrue(output.contains("HISTORY:00001"))
        XCTAssertTrue(output.contains("HISTORY:01500"))
        XCTAssertTrue(engine.signalProcessGroups(SIGKILL))
        await fulfillment(of: [exited], timeout: 5)
    }

    func testRealSwiftTermGrowsHistoryToTenThousandLineLimit() async throws {
        let engine = SwiftTermProjectRunEngine()
        engine.terminal.frame = NSRect(x: 0, y: 0, width: 800, height: 480)
        let exited = expectation(description: "日志输出完成")
        engine.onExit = { _ in exited.fulfill() }

        try engine.start(
            executable: "/bin/zsh",
            arguments: [
                "-f",
                "-c",
                "for i in {1..5000}; do printf 'LINE:%05d\\n' $i; done; read; "
                    + "for i in {5001..11000}; do printf 'LINE:%05d\\n' $i; done; sleep 30",
            ],
            loginName: "-zsh",
            workingDirectory: FileManager.default.temporaryDirectory.path
        )

        func terminalOutput() -> String {
            String(
                data: engine.terminal.terminal.getBufferAsData(kind: .normal),
                encoding: .utf8
            ) ?? ""
        }
        let clock = ContinuousClock()
        var deadline = clock.now.advanced(by: .seconds(5))
        while !terminalOutput().contains("LINE:05000"), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        var output = terminalOutput()
        XCTAssertEqual(engine.terminal.terminal.options.scrollback, 5_000)
        XCTAssertTrue(output.contains("LINE:00001"))
        XCTAssertTrue(output.contains("LINE:05000"))

        engine.terminal.process.send(data: [0x0A][...])
        deadline = clock.now.advanced(by: .seconds(5))
        while !terminalOutput().contains("LINE:11000"), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        output = terminalOutput()
        XCTAssertEqual(engine.terminal.terminal.options.scrollback, 10_000)
        XCTAssertFalse(output.contains("LINE:00001"))
        XCTAssertTrue(output.contains("LINE:11000"))

        engine.clearTerminal()
        XCTAssertEqual(engine.terminal.terminal.options.scrollback, TerminalOptions.default.scrollback)
        XCTAssertTrue(engine.signalProcessGroups(SIGKILL))
        await fulfillment(of: [exited], timeout: 5)
    }

    func testRealConcurrentSessionsRetainLongOutputAcrossWindowRecreationAndExitCleanly() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstRoot = directory.appendingPathComponent("first")
        let secondRoot = directory.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
        let first = ProjectRunConfiguration(
            id: "first",
            projectID: firstRoot.path,
            name: "长输出",
            command: "for i in {1..1500}; do printf 'FIRST:%s\\n' \"$i\"; done; sleep 30",
            workingDirectory: "."
        )
        let second = ProjectRunConfiguration(
            id: "second",
            projectID: secondRoot.path,
            name: "并发服务",
            command: "printf 'SECOND\\n'; sleep 30",
            workingDirectory: "."
        )
        let background = ProjectRunConfiguration(
            id: "background",
            projectID: firstRoot.path,
            name: "后台进程",
            command: #"/bin/sh -c 'trap "" HUP INT TERM; while :; do sleep 1; done' & child=$!; disown; printf 'BACKGROUND:%s\n' "$child"; sleep 1"#,
            workingDirectory: "."
        )
        let projectsModel = try storedRunModel(store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")), configurations: [first, second, background])
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: { SwiftTermProjectRunEngine() },
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler()
        )

        for configuration in [first, second] {
            XCTAssertEqual(coordinator.run(
                configuration,
                projectRoot: configuration.projectID
            ), .started)
        }
        XCTAssertEqual(coordinator.run(background, projectRoot: firstRoot.path), .started)
        let firstSession = try XCTUnwrap(coordinator.session(for: first.id))
        let secondSession = try XCTUnwrap(coordinator.session(for: second.id))
        let backgroundSession = try XCTUnwrap(coordinator.session(for: background.id))
        let firstTerminal = try XCTUnwrap(firstSession.terminalView as? LocalProcessTerminalView)
        let secondTerminal = try XCTUnwrap(secondSession.terminalView as? LocalProcessTerminalView)
        let backgroundTerminal = try XCTUnwrap(backgroundSession.terminalView as? LocalProcessTerminalView)
        func output(_ terminal: LocalProcessTerminalView) -> String {
            String(data: terminal.terminal.getBufferAsData(kind: .normal), encoding: .utf8) ?? ""
        }
        let clock = ContinuousClock()
        let outputDeadline = clock.now.advanced(by: .seconds(5))
        while (!output(firstTerminal).contains("FIRST:1500")
            || !output(secondTerminal).contains("SECOND")
            || !output(backgroundTerminal).contains("BACKGROUND:")),
              clock.now < outputDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        let firstHost = NSHostingController(rootView: AnyView(
            ProjectTerminalView(terminalView: firstTerminal).id(first.id)
        ))
        let firstWindow = NSWindow(contentViewController: firstHost)
        firstWindow.isReleasedWhenClosed = false
        firstWindow.setContentSize(NSSize(width: 900, height: 500))
        firstWindow.makeKeyAndOrderFront(nil)
        firstWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(firstTerminal.window === firstWindow)

        firstWindow.close()
        let reopenedHost = NSHostingController(rootView: AnyView(
            ProjectTerminalView(terminalView: secondTerminal).id(second.id)
        ))
        let reopenedWindow = NSWindow(contentViewController: reopenedHost)
        reopenedWindow.isReleasedWhenClosed = false
        reopenedWindow.setContentSize(NSSize(width: 900, height: 500))
        reopenedWindow.makeKeyAndOrderFront(nil)
        reopenedWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(secondTerminal.window === reopenedWindow)

        reopenedHost.rootView = AnyView(ProjectTerminalView(terminalView: firstTerminal).id(first.id))
        reopenedWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(firstTerminal.window === reopenedWindow)

        XCTAssertTrue(output(firstTerminal).contains("FIRST:1500"))
        XCTAssertTrue(output(secondTerminal).contains("SECOND"))
        XCTAssertTrue(coordinator.session(for: first.id) === firstSession)
        XCTAssertTrue(coordinator.session(for: second.id) === secondSession)
        var processIDs = [firstTerminal.process.shellPid, secondTerminal.process.shellPid]
        let backgroundOutput = output(backgroundTerminal)
        let backgroundRange = try XCTUnwrap(
            backgroundOutput.range(of: #"BACKGROUND:\d+"#, options: .regularExpression)
        )
        let backgroundPID = try XCTUnwrap(
            pid_t(backgroundOutput[backgroundRange].dropFirst("BACKGROUND:".count))
        )
        var backgroundNeedsCleanup = true
        defer { if backgroundNeedsCleanup { Darwin.kill(backgroundPID, SIGKILL) } }
        let backgroundExitDeadline = clock.now.advanced(by: .seconds(5))
        while backgroundSession.state != .ready, clock.now < backgroundExitDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(backgroundSession.state, .ready)
        XCTAssertEqual(Darwin.kill(backgroundPID, 0), 0, "配置命令结束后 Shell 和后台任务应继续保留")
        processIDs.append(backgroundPID)

        let appDelegate = DevEnvAppDelegate(
            projectsModel: projectsModel,
            runCoordinator: coordinator
        )
        XCTAssertEqual(appDelegate.applicationShouldTerminate(NSApplication.shared), .terminateNow)
        let exitDeadline = clock.now.advanced(by: .seconds(2))
        while processIDs.contains(where: { Darwin.kill($0, 0) == 0 }), clock.now < exitDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        backgroundNeedsCleanup = Darwin.kill(backgroundPID, 0) == 0
        reopenedWindow.close()
        XCTAssertTrue(coordinator.sessions.isEmpty)
        XCTAssertTrue(processIDs.allSatisfy { Darwin.kill($0, 0) != 0 })
    }

    func testRealEngineDoesNotFinishBeforeChildExitsAndReapsIt() async throws {
        let engine = SwiftTermProjectRunEngine()
        var exits: [Int32?] = []
        engine.onExit = { exits.append($0) }
        try engine.start(
            executable: "/bin/sh",
            arguments: ["-c", "sleep 1; exit 7"],
            loginName: "sh",
            workingDirectory: FileManager.default.temporaryDirectory.path
        )
        let pid = engine.terminal.process.shellPid
        defer { _ = engine.signalProcessGroups(SIGKILL) }

        engine.processTerminated(source: engine.terminal, exitCode: nil)
        XCTAssertTrue(exits.isEmpty, "终端通知不等于子进程已经退出")
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while exits.isEmpty, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(exits.count, 1)
        XCTAssertEqual(exits.first ?? nil, 7)
        XCTAssertNotEqual(Darwin.kill(pid, 0), 0, "子进程必须回收，不能留下僵尸")
        XCTAssertTrue(engine.signalProcessGroups(0))
        XCTAssertEqual(engine.ownedProcessIDs, [])
    }

    func testRealEngineStopEscalationKillsBackgroundProcessGroupsAfterShellExit() async throws {
        let engine = SwiftTermProjectRunEngine()
        engine.terminal.frame = NSRect(x: 0, y: 0, width: 900, height: 360)
        let exited = expectation(description: "真实 SwiftTerm 会话退出")
        engine.onExit = { _ in exited.fulfill() }
        func output() -> String {
            String(
                data: engine.terminal.terminal.getBufferAsData(kind: .normal),
                encoding: .utf8
            ) ?? ""
        }

        try engine.start(
            executable: "/bin/zsh",
            arguments: [
                "-f",
                "-i",
                "-c",
                #"/bin/sh -c 'trap "" INT TERM HUP; printf "CHILD_READY\n"; while :; do :; done' & printf 'CHILD:%s\n' "$!"; trap 'kill -KILL $$' INT; while :; do :; done"#,
            ],
            loginName: "-zsh",
            workingDirectory: FileManager.default.temporaryDirectory.path
        )
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while (!output().contains("CHILD:") || !output().contains("CHILD_READY")),
              clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let renderedOutput = output()
        let childRange = try XCTUnwrap(
            renderedOutput.range(of: #"CHILD:\d+"#, options: .regularExpression)
        )
        let childPID = try XCTUnwrap(pid_t(renderedOutput[childRange].dropFirst("CHILD:".count)))
        var childNeedsCleanup = true
        defer { if childNeedsCleanup { Darwin.kill(childPID, SIGKILL) } }
        func isRunning(_ processID: pid_t) -> Bool {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            return proc_pidinfo(processID, PROC_PIDTBSDINFO, 0, &info, size) == size
                && info.pbi_status != SZOMB
        }

        _ = engine.signalProcessGroups(SIGINT)

        await fulfillment(of: [exited], timeout: 5)
        XCTAssertTrue(isRunning(childPID), "子进程未忽略 SIGINT")
        _ = engine.signalProcessGroups(SIGTERM)
        XCTAssertTrue(isRunning(childPID), "子进程未忽略 SIGTERM")
        _ = engine.signalProcessGroups(SIGKILL)
        let cleanupDeadline = clock.now.advanced(by: .seconds(2))
        while isRunning(childPID), clock.now < cleanupDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        childNeedsCleanup = isRunning(childPID)
        XCTAssertFalse(childNeedsCleanup, "后台子进程仍然存活：\(childPID)")
    }

    func testEnteringTiledFullscreenKeepsTerminalMounted() throws {
        let terminals = (0 ..< 3).map { _ in NSView() }
        let model = TiledFullscreenHarnessModel()
        let host = NSHostingController(rootView: TiledFullscreenHarness(model: model, terminals: terminals))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 900, height: 700))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        func pump(_ duration: TimeInterval = 0.35) {
            let deadline = Date().addingTimeInterval(duration)
            while Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
            }
        }

        pump()
        XCTAssertTrue(
            terminals.allSatisfy { $0.window === window },
            "平铺网格中每张卡片的终端都应挂载到窗口"
        )

        let first = terminals[0]
        withAnimation(.easeInOut(duration: 0.18)) { model.fullscreen = true }
        pump()
        XCTAssertNotNil(
            first.superview,
            "进入平铺全屏后终端不应从视图树中被摘下，否则全屏卡片会空白"
        )
        XCTAssertTrue(first.window === window, "进入平铺全屏后终端应仍显示在同一窗口")
        XCTAssertGreaterThan(first.frame.height, 100, "全屏终端应占据除卡片头部外的可用高度")

        withAnimation(.easeInOut(duration: 0.18)) { model.fullscreen = false }
        pump()
        XCTAssertTrue(
            terminals.allSatisfy { $0.window === window },
            "退出全屏回到平铺后每张卡片的终端都应重新挂载"
        )
    }

    func testOffscreenContainerDoesNotStealTerminalFromVisibleContainer() {
        let terminal = NSView()

        let visibleContainer = ProjectTerminalContainerView()
        // 模拟 makeNSView：容器还没进入窗口时先请求接管。
        visibleContainer.mount(terminal, adopting: true)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 280),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = visibleContainer
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        XCTAssertTrue(terminal.superview === visibleContainer, "首次上屏后终端应挂到可见容器")
        XCTAssertTrue(terminal.window === window)

        // 模拟切换视图时 SwiftUI 先创建、但还没上屏的容器。它不能在离屏状态抢走终端，
        // 否则一旦它随后被销毁，可见的卡片就会白屏。
        let offscreenContainer = ProjectTerminalContainerView()
        offscreenContainer.mount(terminal, adopting: true)
        XCTAssertTrue(
            terminal.superview === visibleContainer,
            "离屏容器不得抢走可见容器里的终端"
        )
        XCTAssertTrue(terminal.window === window)

        // 离屏容器真正上屏后才允许接管终端。
        let secondWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 280),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        secondWindow.isReleasedWhenClosed = false
        secondWindow.contentView = offscreenContainer
        secondWindow.makeKeyAndOrderFront(nil)
        secondWindow.contentView?.layoutSubtreeIfNeeded()
        defer { secondWindow.close() }

        XCTAssertTrue(terminal.superview === offscreenContainer, "上屏后的容器应接管终端")
        XCTAssertTrue(terminal.window === secondWindow)
    }

    func testTerminalCopyableBufferTextTrimsBlankLinesAndWideCharacterPlaceholders() {
        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        terminal.feed(text: "\n\n中文\nz\n\n")
        let text = terminal.copyableBufferText()
        XCTAssertFalse(text.contains("\u{0}"), "复制文本不应包含宽字符占位产生的 NUL")
        XCTAssertTrue(text.contains("中文"))
        XCTAssertTrue(text.contains("z"))
        XCTAssertFalse(text.hasPrefix("\n"))
        XCTAssertFalse(text.hasSuffix("\n"))
    }

    func testTerminalContainerOnlyHitTestsMountedTerminalArea() {
        let terminal = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        let container = ProjectTerminalContainerView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        container.mount(terminal, adopting: true)
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        // resize 会把终端铺满容器；这里手动缩小终端，模拟容器 frame 大于终端可见区域的过渡态。
        terminal.frame = NSRect(x: 0, y: 0, width: 200, height: 120)
        XCTAssertNotNil(container.hitTest(NSPoint(x: 10, y: 10)), "终端区域内应命中终端")
        XCTAssertNil(container.hitTest(NSPoint(x: 10, y: 180)), "终端之外的透明区域不得拦截点击")

        let empty = ProjectTerminalContainerView()
        empty.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        XCTAssertNil(empty.hitTest(NSPoint(x: 10, y: 10)), "未挂载终端的容器不得拦截点击")
    }

    @MainActor
    func testWorkspaceDeletionReportsAccountCountAndRejectsConcurrentAccountChange() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let configuration = ProjectRunConfiguration(
            id: "cfg-ws-delete",
            name: "Web Portal",
            command: "npm run dev",
            workingDirectory: directory.path,
            webURL: "http://localhost:3000"
        )
        let fixture = try ProjectRunTestFixture(
            directory: directory,
            configurations: [configuration],
            projectRoots: []
        )

        let initialAccounts = [
            WorkspaceAccount(id: "acc-admin", label: "管理员", username: "admin@demo.local", password: "p1", isDefault: true),
            WorkspaceAccount(id: "acc-user", label: "普通用户", username: "user@demo.local", password: nil, isDefault: false),
        ]
        XCTAssertTrue(fixture.projectsModel.updateWorkspaceAccounts(Workspace.defaultWorkspace.id, accounts: initialAccounts))

        // Request workspace deletion -> intent exposes exact account count in confirmation message.
        fixture.coordinator.requestDeletion(workspaceID: Workspace.defaultWorkspace.id)
        let intent = try XCTUnwrap(fixture.coordinator.pendingDeletion)
        XCTAssertEqual(intent.accounts, initialAccounts)
        XCTAssertTrue(intent.message.contains("2 个关联账号"), intent.message)

        // Mutating accounts concurrently before confirming MUST abort deletion and keep all records intact.
        XCTAssertNotNil(fixture.projectsModel.upsertWorkspaceAccount(
            WorkspaceAccount(id: "acc-new", label: "审计员", username: "audit@demo.local"),
            in: Workspace.defaultWorkspace.id
        ))
        fixture.coordinator.confirmDeletion()
        XCTAssertNotNil(fixture.coordinator.deletionError)
        XCTAssertEqual(fixture.projectsModel.document.workspaces.count, 1)
        XCTAssertEqual(fixture.projectsModel.workspaceAccounts(workspaceID: Workspace.defaultWorkspace.id).count, 3)

        // Re-requesting deletion with up-to-date snapshot deletes the workspace together with its accounts.
        fixture.coordinator.requestDeletion(workspaceID: Workspace.defaultWorkspace.id)
        let refreshedIntent = try XCTUnwrap(fixture.coordinator.pendingDeletion)
        XCTAssertTrue(refreshedIntent.message.contains("3 个关联账号"), refreshedIntent.message)
        fixture.coordinator.confirmDeletion()
        XCTAssertNil(fixture.coordinator.deletionError)
        XCTAssertTrue(fixture.projectsModel.document.workspaces.isEmpty)
        XCTAssertTrue(try fixture.store.load().workspaces.isEmpty)
    }

    func testZombieProcessStatusIsTreatedAsGone() {
        let zombie = ProjectRunProcessIdentityToken.state(
            fromBSDStatus: UInt32(SZOMB),
            startSeconds: 100,
            startMicroseconds: 200,
            expectedStartSeconds: 100,
            expectedStartMicroseconds: 200,
            processGroup: 4242
        )
        XCTAssertEqual(String(describing: zombie), String(describing: ProjectRunProcessIdentityState.gone))

        let running = ProjectRunProcessIdentityToken.state(
            fromBSDStatus: UInt32(SRUN),
            startSeconds: 100,
            startMicroseconds: 200,
            expectedStartSeconds: 100,
            expectedStartMicroseconds: 200,
            processGroup: 4242
        )
        if case let .current(group) = running {
            XCTAssertEqual(group, 4242)
        } else {
            XCTFail("期望运行中进程返回 .current，实际返回 \(running)")
        }
    }

    func testSharedProcessSnapshotMonitorServesMultipleSubscribersWithSinglePollAndStopsWhenEmpty() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() -> Int {
                lock.lock()
                defer { lock.unlock() }
                value += 1
                return value
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        let pollCounter = Counter()
        let monitor = ProjectRunProcessSnapshotMonitor(
            interval: .milliseconds(30),
            leeway: .milliseconds(5),
            reader: {
                _ = pollCounter.increment()
                return []
            }
        )
        var firstDeliveries = 0
        var secondDeliveries = 0
        let firstID = monitor.subscribe { _ in firstDeliveries += 1 }
        let secondID = monitor.subscribe { _ in secondDeliveries += 1 }
        XCTAssertEqual(monitor.subscriberCount, 2)
        XCTAssertTrue(monitor.isTimerActive)

        for _ in 0 ..< 40 where firstDeliveries == 0 || secondDeliveries == 0 {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertGreaterThan(firstDeliveries, 0)
        XCTAssertGreaterThan(secondDeliveries, 0)
        XCTAssertEqual(firstDeliveries, secondDeliveries, "两个订阅者应共享同一批次快照分发")
        XCTAssertLessThanOrEqual(pollCounter.count, firstDeliveries + 1)

        monitor.unsubscribe(firstID)
        XCTAssertTrue(monitor.isTimerActive)
        monitor.unsubscribe(secondID)
        XCTAssertEqual(monitor.subscriberCount, 0)
        XCTAssertFalse(monitor.isTimerActive, "全部退订后共享定时器应立即停止")
    }

    func testMultiSelectDeletionTracksProgressAndSupportsTimeoutCancelAndForceComplete() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let keep = ProjectRunConfiguration(id: "keep", name: "正常服务", command: "npm run dev", workingDirectory: directory.path)
        let spamA = ProjectRunConfiguration(id: "spam-a", name: "残留 A", command: "sleep 30", workingDirectory: directory.path)
        let spamB = ProjectRunConfiguration(id: "spam-b", name: "残留 B", command: "sleep 30", workingDirectory: directory.path)
        let model = try storedRunModel(store: store, configurations: [keep, spamA, spamB])
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler,
            deletionEscapeDelay: .milliseconds(30)
        )

        XCTAssertEqual(coordinator.run(keep), .started)
        XCTAssertEqual(coordinator.run(spamA), .started)
        XCTAssertEqual(coordinator.run(spamB), .started)
        // 模拟两项残留进程卡住不退出
        factory.engines[1].clearsOwnedProcessesOnKill = false
        factory.engines[2].clearsOwnedProcessesOnKill = false

        coordinator.requestDeletion(configurationIDs: [spamA.id, spamB.id])
        let intent = try XCTUnwrap(coordinator.pendingDeletion)
        XCTAssertEqual(intent.configurationIDs, [spamA.id, spamB.id])
        XCTAssertTrue(intent.message.contains("所选的 2 个运行配置"), intent.message)

        coordinator.confirmDeletion()
        XCTAssertEqual(coordinator.activeDeletionProgress?.stopped, 0)
        XCTAssertEqual(coordinator.activeDeletionProgress?.total, 2)
        XCTAssertFalse(coordinator.canEscapeActiveDeletion)
        XCTAssertEqual(factory.engines[1].signals, [SIGHUP])
        XCTAssertEqual(factory.engines[2].signals, [SIGHUP])

        for _ in 0 ..< 40 where !coordinator.canEscapeActiveDeletion {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(coordinator.canEscapeActiveDeletion, "超过超时阈值后应露出逃生按钮")

        // 先验证「取消删除」保留全部记录
        coordinator.cancelActiveDeletion()
        XCTAssertNil(coordinator.activeDeletion)
        XCTAssertFalse(coordinator.canEscapeActiveDeletion)
        XCTAssertEqual(Set(coordinator.runConfigurations().map(\.id)), [keep.id, spamA.id, spamB.id])

        // 再次发起多选删除，验证 1/2 进度推进与「强制删除记录（跳过残留进程）」逃生口
        coordinator.requestDeletion(configurationIDs: [spamA.id, spamB.id])
        coordinator.confirmDeletion()
        factory.engines[1].ownedProcessIDs = []
        factory.engines[1].finish(exitCode: 0)
        XCTAssertEqual(coordinator.activeDeletionProgress?.stopped, 1)
        XCTAssertEqual(coordinator.activeDeletionProgress?.total, 2)

        for _ in 0 ..< 40 where !coordinator.canEscapeActiveDeletion {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(coordinator.canEscapeActiveDeletion)

        coordinator.forceCompleteActiveDeletion()
        XCTAssertNil(coordinator.activeDeletion)
        XCTAssertNil(coordinator.deletionError)
        XCTAssertEqual(coordinator.runConfigurations().map(\.id), [keep.id])
        XCTAssertEqual(coordinator.session(for: keep.id)?.state, .running)
        XCTAssertNil(coordinator.session(for: spamA.id))
        XCTAssertNil(coordinator.session(for: spamB.id))
        XCTAssertTrue(factory.engines[2].signals.contains(SIGKILL))
    }

    func testBatchStartOverThresholdRequiresConfirmationAndLaunchesInChunks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let configs = (1 ... 7).map { index in
            ProjectRunConfiguration(
                id: "cfg-\(index)",
                name: "服务 \(index)",
                command: "echo \(index)",
                workingDirectory: directory.path
            )
        }
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = try storedRunModel(store: store, configurations: configs)
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler,
            batchStartChunkSize: 3,
            batchStartChunkDelay: .milliseconds(25)
        )

        // <= 5 个直接启动，无需确认
        coordinator.startBatch(in: Array(configs.prefix(2)))
        XCTAssertNil(coordinator.pendingBatchStart)
        XCTAssertEqual(factory.engines.count, 2)

        // 重置为全新 7 个未运行配置
        let freshConfigs = (1 ... 7).map { index in
            ProjectRunConfiguration(
                id: "fresh-\(index)",
                name: "开发服务 \(index)",
                command: "echo \(index)",
                workingDirectory: directory.path
            )
        }
        let store2 = ProjectRecordStore(fileURL: directory.appendingPathComponent("records2.json"))
        let model2 = try storedRunModel(store: store2, configurations: freshConfigs)
        let factory2 = FakeProjectRunEngineFactory()
        let coordinator2 = ProjectRunCoordinator(
            projectsModel: model2,
            makeEngine: factory2.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: FakeProjectRunScheduler(),
            batchStartChunkSize: 3,
            batchStartChunkDelay: .milliseconds(25)
        )

        // > 5 个挂起到 pendingBatchStart，不立即启动
        coordinator2.startBatch(in: freshConfigs)
        let summary = try XCTUnwrap(coordinator2.pendingBatchStartSummary)
        XCTAssertEqual(summary.totalCount, 7)
        XCTAssertEqual(summary.previewNames.count, 6)
        XCTAssertEqual(summary.remainingCount, 1)
        XCTAssertTrue(summary.message.contains("即将一次性启动 7 个运行配置"))
        XCTAssertTrue(factory2.engines.isEmpty)

        // 取消后保持未启动
        coordinator2.cancelBatchStart()
        XCTAssertNil(coordinator2.pendingBatchStart)
        XCTAssertTrue(factory2.engines.isEmpty)

        // 状态栏菜单项在超过阈值时显示数量提示并走同一确认门禁
        let delegate = DevEnvAppDelegate(projectsModel: model2, runCoordinator: coordinator2, statusBarRunPageHandoff: {})
        delegate.rebuildStatusMenu()
        let menuStart = try XCTUnwrap(delegate.statusMenu.item(withTitle: "启动未运行配置 (7)…"))
        let globalStart = try XCTUnwrap(delegate.statusMenu.item(withTitle: "全局操作")?.submenu?.item(withTitle: "全部工作区启动 (7)…"))
        XCTAssertTrue(menuStart.isEnabled)
        XCTAssertTrue(globalStart.isEnabled)
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(menuStart.action), to: menuStart.target, from: menuStart))
        XCTAssertEqual(coordinator2.pendingBatchStart?.startRequests.count, 7)
        XCTAssertTrue(factory2.engines.isEmpty)

        // 确认后先同步启动首批 3 个，随后异步分批启动剩余 4 个
        coordinator2.confirmBatchStart()
        XCTAssertNil(coordinator2.pendingBatchStart)
        XCTAssertEqual(factory2.engines.count, 3, "首批应仅同步拉起 chunkSize 个避免冻结主线程")

        for _ in 0 ..< 40 where factory2.engines.count < 7 {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(factory2.engines.count, 7)
        for cfg in freshConfigs {
            XCTAssertEqual(coordinator2.session(for: cfg.id)?.state, .running)
        }
    }

    func testBatchSetRunConfigurationsEnabledSkipsLiveSessions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let fixture = try ProjectRunTestFixture(directory: directory, configurations: [], projectRoots: [])
        let coordinator = fixture.coordinator
        let live = try XCTUnwrap(coordinator.createRunConfiguration(name: "运行中", command: "npm run dev", workingDirectory: directory.path))
        let idleA = try XCTUnwrap(coordinator.createRunConfiguration(name: "空闲 A", command: "npm run dev", workingDirectory: directory.path))
        let idleB = try XCTUnwrap(coordinator.createRunConfiguration(name: "空闲 B", command: "npm run dev", workingDirectory: directory.path))
        XCTAssertEqual(coordinator.run(live), .started)

        let beforeProjectResultMessage = fixture.projectsModel.resultMessage
        let disableResult = try XCTUnwrap(coordinator.setRunConfigurationsEnabled([live, idleA, idleB], isEnabled: false))
        XCTAssertEqual(disableResult.updated, 2)
        XCTAssertEqual(disableResult.skippedLive, 1)
        XCTAssertTrue(try XCTUnwrap(coordinator.runConfigurations().first(where: { $0.id == live.id })).isEnabled)
        XCTAssertFalse(try XCTUnwrap(coordinator.runConfigurations().first(where: { $0.id == idleA.id })).isEnabled)
        XCTAssertFalse(try XCTUnwrap(coordinator.runConfigurations().first(where: { $0.id == idleB.id })).isEnabled)
        XCTAssertEqual(coordinator.batchActionNotice, "已禁用 2 个运行配置（已跳过 1 个活动会话）")
        XCTAssertEqual(fixture.projectsModel.resultMessage, beforeProjectResultMessage, "运行页批量操作提示不得污染项目页 resultMessage")

        let enableResult = try XCTUnwrap(coordinator.setRunConfigurationsEnabled([idleA, idleB], isEnabled: true))
        XCTAssertEqual(enableResult.updated, 2)
        XCTAssertEqual(enableResult.skippedLive, 0)
        XCTAssertEqual(coordinator.batchActionNotice, "已启用 2 个运行配置")
        XCTAssertEqual(fixture.projectsModel.resultMessage, beforeProjectResultMessage)
        XCTAssertTrue(coordinator.runConfigurations().allSatisfy(\.isEnabled))

        coordinator.clearBatchActionNotice()
        XCTAssertNil(coordinator.batchActionNotice)
    }

    func testStopFailureBeforeEscapeTimeoutImmediatelyUnlocksEscapeHatchAndAllowsForceComplete() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let keep = ProjectRunConfiguration(id: "keep", name: "正常服务", command: "npm run dev", workingDirectory: directory.path)
        let stuck = ProjectRunConfiguration(id: "stuck", name: "卡死配置", command: "sleep 30", workingDirectory: directory.path)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = try storedRunModel(store: store, configurations: [keep, stuck])
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        // 故意设置很长的 60s 逃生超时，验证在超时远未到来前触发 failStop 时依然立即开放逃生口（REV-001）
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler,
            deletionEscapeDelay: .seconds(60)
        )

        XCTAssertEqual(coordinator.run(keep), .started)
        XCTAssertEqual(coordinator.run(stuck), .started)
        factory.engines[1].signalSucceeds = false

        coordinator.requestDeletion(configurationIDs: [stuck.id])
        coordinator.confirmDeletion()
        XCTAssertNotNil(coordinator.activeDeletion)
        XCTAssertFalse(coordinator.canEscapeActiveDeletion)

        // 走完 beginClosing 级联（SIGTERM -> SIGKILL 失败 -> failStop），仍在 6 秒逃生超时之前
        scheduler.runNext()
        scheduler.runNext()

        XCTAssertNotNil(coordinator.activeDeletion, "failStop 不得立即清空 activeDeletion")
        XCTAssertTrue(coordinator.canEscapeActiveDeletion, "failStop 应立即开放逃生按钮")
        XCTAssertNotNil(coordinator.activeDeletionFailureMessage)
        XCTAssertEqual(Set(coordinator.runConfigurations().map(\.id)), [keep.id, stuck.id], "默认仍应保留全部保存记录")

        // 用户显式触发「强制删除记录（跳过残留进程）」逃生口
        coordinator.forceCompleteActiveDeletion()
        XCTAssertNil(coordinator.activeDeletion)
        XCTAssertFalse(coordinator.canEscapeActiveDeletion)
        XCTAssertNil(coordinator.activeDeletionFailureMessage)
        XCTAssertNil(coordinator.deletionError)
        XCTAssertEqual(coordinator.runConfigurations().map(\.id), [keep.id])
        XCTAssertEqual(factory.engines[1].tearDownCalledCount, 1, "强制删除移除会话前必须显式释放监控资源")
    }

    func testSharedProcessSnapshotMonitorDropsStaleInFlightPollAcrossUnsubscribeAndResubscribe() async throws {
        final class ControlledReader: @unchecked Sendable {
            private let lock = NSLock()
            private var callCount = 0
            private var enteredFirstPoll = false
            let releaseFirstPoll = DispatchSemaphore(value: 0)

            var hasEnteredFirstPoll: Bool {
                lock.lock()
                defer { lock.unlock() }
                return enteredFirstPoll
            }

            func read() -> [ProjectRunProcessSnapshot]? {
                lock.lock()
                callCount += 1
                let current = callCount
                if current == 1 { enteredFirstPoll = true }
                lock.unlock()

                if current == 1 {
                    _ = releaseFirstPoll.wait(timeout: .now() + 2)
                    return [ProjectRunProcessSnapshot(
                        processID: 111, userID: 0, terminalDevice: 1, processGroup: 111,
                        startSeconds: 1, startMicroseconds: 1
                    )]
                }
                return [ProjectRunProcessSnapshot(
                    processID: 222, userID: 0, terminalDevice: 1, processGroup: 222,
                    startSeconds: 2, startMicroseconds: 2
                )]
            }

            var totalCalls: Int {
                lock.lock()
                defer { lock.unlock() }
                return callCount
            }
        }

        let reader = ControlledReader()
        let monitor = ProjectRunProcessSnapshotMonitor(
            interval: .milliseconds(20),
            leeway: .milliseconds(5),
            reader: { reader.read() }
        )

        var firstSubscriberPIDs: [pid_t] = []
        let firstID = monitor.subscribe { snapshot in
            firstSubscriberPIDs.append(contentsOf: snapshot.map(\.processID))
        }

        // 等待第 1 次在途轮询进入后台 reader()
        for _ in 0 ..< 100 where !reader.hasEnteredFirstPoll {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(reader.hasEnteredFirstPoll)

        // 在第 1 次轮询尚未完成时退订清空，再立刻重新订阅新观察者
        monitor.unsubscribe(firstID)
        XCTAssertFalse(monitor.isTimerActive)

        var secondSubscriberPIDs: [pid_t] = []
        let secondID = monitor.subscribe { snapshot in
            secondSubscriberPIDs.append(contentsOf: snapshot.map(\.processID))
        }
        XCTAssertTrue(monitor.isTimerActive)

        // 放行已过期的第 1 次轮询（返回 pid 111）
        reader.releaseFirstPoll.signal()

        // 等待后续新轮询（返回 pid 222）到达新订阅者
        for _ in 0 ..< 50 where !secondSubscriberPIDs.contains(222) {
            try await Task.sleep(for: .milliseconds(15))
        }

        XCTAssertTrue(firstSubscriberPIDs.isEmpty, "已退订的旧观察者不得收到快照")
        XCTAssertFalse(secondSubscriberPIDs.contains(111), "退订重订阅后绝不可投递在途过期快照")
        XCTAssertTrue(secondSubscriberPIDs.contains(222), "单定时器应继续正常向新订阅者投递最新快照")
        XCTAssertGreaterThanOrEqual(reader.totalCalls, 2)

        monitor.unsubscribe(secondID)
        XCTAssertFalse(monitor.isTimerActive)
    }

    func testActiveDeletionAndApplicationExitCancelPendingAndBlockChunkedBatchStarts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let configs = (1 ... 7).map { index in
            ProjectRunConfiguration(
                id: "cfg-\(index)",
                name: "服务 \(index)",
                command: "echo \(index)",
                workingDirectory: directory.path
            )
        }
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = try storedRunModel(store: store, configurations: configs)
        let factory = FakeProjectRunEngineFactory()
        let scheduler = FakeProjectRunScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: FakeProjectRunShellProvider(path: "/bin/zsh"),
            scheduler: scheduler,
            batchStartChunkSize: 2,
            batchStartChunkDelay: .milliseconds(40)
        )

        // 场景 A：活动删除期间清空 pendingBatchStart 且阻断第 0 批直接提交
        XCTAssertEqual(coordinator.run(configs[0]), .started)
        let remaining = Array(configs.dropFirst())
        coordinator.startBatch(in: remaining)
        XCTAssertEqual(coordinator.pendingBatchStart?.startRequests.count, 6)

        coordinator.requestDeletion(configurationID: configs[0].id)
        coordinator.confirmDeletion()
        XCTAssertNotNil(coordinator.activeDeletion)
        XCTAssertNil(coordinator.pendingBatchStart, "进入删除流程时应清空待确认的批量启动")

        let blockedIntent = coordinator.makeBatchStartIntent(in: remaining)
        coordinator.submitBatchStart(blockedIntent)
        XCTAssertEqual(factory.engines.count, 1, "活动删除期间必须阻断第 0 批与后续分批启动")

        coordinator.cancelActiveDeletion()

        // 场景 B：退出应用时取消挂起确认与在途分批任务，防止后台继续拉起新 Shell
        coordinator.submitBatchStart(blockedIntent)
        XCTAssertEqual(factory.engines.count, 3, "第 0 批启动 2 个配置（含原 1 个共 3 个）")
        coordinator.requestBatchStart(blockedIntent)
        XCTAssertNotNil(coordinator.pendingBatchStart)

        XCTAssertTrue(coordinator.terminateAllForApplicationExit())
        XCTAssertNil(coordinator.pendingBatchStart, "应用退出时应清空 pendingBatchStart")
        let countAfterTerminate = factory.engines.count

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(factory.engines.count, countAfterTerminate, "应用退出后后台分批任务不得再拉起新 Shell")
    }
}

@MainActor
private func storedRunModel(store: ProjectRecordStore, configurations: [ProjectRunConfiguration]) throws -> ProjectsViewModel {
    let roots = Set(configurations.compactMap(\.projectID))
    let document = ProjectRecordDocument(
        records: roots.sorted().map { ProjectRecord(id: $0, path: $0, discoveredAt: Date()) },
        runConfigurations: configurations
    )
    try store.save(document)
    return ProjectsViewModel(store: store)
}

@MainActor
private struct ProjectRunTestFixture {
    let store: ProjectRecordStore
    let projectsModel: ProjectsViewModel
    let factory: FakeProjectRunEngineFactory
    let scheduler: FakeProjectRunScheduler
    let coordinator: ProjectRunCoordinator

    init(
        directory: URL,
        configurations: [ProjectRunConfiguration],
        projectRoots: [URL],
        projectEnvironmentInjections: [URL: String] = [:],
        shellProvider: FakeProjectRunShellProvider = FakeProjectRunShellProvider(path: "/bin/zsh")
    ) throws {
        store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument(runConfigurations: configurations)
        document.records = projectRoots.map { root in
            var record = ProjectRecord(id: root.path, path: root.path, discoveredAt: Date())
            record.environmentInjectionCommand = projectEnvironmentInjections[root]
            return record
        }
        try store.save(document)
        projectsModel = ProjectsViewModel(store: store)
        factory = FakeProjectRunEngineFactory()
        scheduler = FakeProjectRunScheduler()
        coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: shellProvider,
            scheduler: scheduler
        )
    }
}

@MainActor
private final class ExpandedTerminalHarnessModel: ObservableObject {
    @Published var isExpanded = false
}

private struct ExpandedTerminalHarness: View {
    @ObservedObject var model: ExpandedTerminalHarnessModel
    let terminalView: NSView

    var body: some View {
        Group {
            if !model.isExpanded {
                ProjectTerminalView(terminalView: terminalView)
            }
        }
        .frame(minWidth: 392, minHeight: 280)
        .sheet(isPresented: $model.isExpanded) {
            ProjectTerminalView(terminalView: terminalView)
                .frame(minWidth: 900, minHeight: 500)
        }
    }
}

/// 复现平铺网格与单卡全屏之间切换的视图结构：网格卡片包在 `GeometryReader` 里，
/// 两条分支都挂载同一个共享终端，用于回归测试终端在分支切换时不被「僵尸」更新抢走。
@MainActor
private final class TiledFullscreenHarnessModel: ObservableObject {
    @Published var fullscreen = false
}

private struct TiledFullscreenHarness: View {
    @ObservedObject var model: TiledFullscreenHarnessModel
    let terminals: [NSView]

    var body: some View {
        Group {
            if model.fullscreen {
                VStack(spacing: 0) {
                    Text("全屏").frame(height: 46)
                    Divider()
                    ProjectTerminalView(terminalView: terminals[0])
                        .id("terminal-0")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(Array(terminals.enumerated()), id: \.offset) { index, terminal in
                            GeometryReader { _ in
                                VStack(spacing: 0) {
                                    Text("卡片 \(index)").frame(height: 40)
                                    Divider()
                                    ProjectTerminalView(terminalView: terminal)
                                        .id("terminal-\(index)")
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }
                            .frame(height: 200)
                        }
                    }
                }
            }
        }
    }
}

@MainActor
private final class FakeProjectRunEngineFactory {
    private(set) var engines: [FakeProjectRunEngine] = []
    var startError: Error?
    var startErrors: [Error?] = []
    var becomesReadyOnStart = true

    func makeEngine() -> any ProjectRunProcessEngine {
        let engine = FakeProjectRunEngine()
        engine.startError = startErrors.isEmpty ? startError : startErrors.removeFirst()
        engine.becomesReadyOnStart = becomesReadyOnStart
        engines.append(engine)
        return engine
    }
}

@MainActor
private final class FakeProjectRunEngine: ProjectRunProcessEngine {
    struct Launch: Equatable {
        let executable: String
        let arguments: [String]
        let loginName: String
        let workingDirectory: String
    }

    let terminalView = NSView()
    var onExit: ((Int32?) -> Void)?
    var onShellState: ((Bool, Int32?) -> Void)?
    var onUserInterrupt: (() -> Void)?
    var isShellReady = false
    private(set) var commands: [(command: String, workingDirectory: String)] = []
    var returnsToPromptOnInterrupt = false
    var becomesReadyOnStart = true

    func startShell(executable: String, workingDirectory: String) throws {
        try start(executable: executable, arguments: ["-i"], loginName: "-" + URL(fileURLWithPath: executable).lastPathComponent, workingDirectory: workingDirectory)
        ownedProcessIDs = [42]
        if becomesReadyOnStart { prompt(exitCode: 0) }
    }

    func execute(command: String, workingDirectory: String) throws {
        guard isShellReady else { throw ProjectRunLaunchError.shellNotReady }
        commands.append((command, workingDirectory))
        isShellReady = false
        onShellState?(false, nil)
    }

    func interrupt() -> Bool {
        signals.append(SIGINT)
        isShellReady = false
        if returnsToPromptOnInterrupt { prompt(exitCode: 130) }
        return signalSucceeds
    }

    func prompt(exitCode: Int32) {
        isShellReady = true
        onShellState?(true, exitCode)
    }
    var ownedProcessIDs: Set<pid_t>? = [42]
    var physicalMemoryBytes: UInt64? = 128 * 1_024 * 1_024
    private(set) var launches: [Launch] = []
    private(set) var signals: [Int32] = []
    private(set) var tearDownCalledCount = 0
    var signalSucceeds = true
    var clearsOwnedProcessesOnKill = true
    var startError: Error?

    func clearTerminal() {}

    func tearDownForForcedRemoval() {
        tearDownCalledCount += 1
    }

    func start(
        executable: String,
        arguments: [String],
        loginName: String,
        workingDirectory: String
    ) throws {
        if let startError { throw startError }
        launches.append(.init(
            executable: executable,
            arguments: arguments,
            loginName: loginName,
            workingDirectory: workingDirectory
        ))
    }

    func signalProcessGroups(_ signal: Int32) -> Bool {
        signals.append(signal)
        if signal == SIGKILL, signalSucceeds, clearsOwnedProcessesOnKill {
            ownedProcessIDs = []
        }
        return signalSucceeds
    }

    func finish(exitCode: Int32?) {
        onExit?(exitCode)
    }
}

private enum FakeProjectRunError: LocalizedError {
    case unavailableShell
    case launchFailed

    var errorDescription: String? {
        switch self {
        case .unavailableShell: "Default Login Shell 不可用"
        case .launchFailed: "PTY 启动失败"
        }
    }
}

private final class FakeProjectRunShellProvider: ProjectRunShellProviding {
    let path: String
    var error: Error?

    init(path: String) {
        self.path = path
    }

    func defaultLoginShell() throws -> String {
        if let error { throw error }
        return path
    }
}

@MainActor
private final class FakeProjectRunScheduler: ProjectRunScheduling {
    private(set) var actions: [() -> Void] = []

    func schedule(after _: Duration, _ action: @escaping () -> Void) {
        actions.append(action)
    }

    func runNext() {
        guard !actions.isEmpty else { XCTFail("没有待执行的计时器"); return }
        actions.removeFirst()()
    }
}
