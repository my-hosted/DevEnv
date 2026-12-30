import AppKit
import Combine
import Foundation
import SwiftUI
import XCTest
@testable import DevEnv

final class StatusBarTests: XCTestCase {
    private final class PortScanCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func increment() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    @MainActor
    private final class StubEngineFactory {
        private(set) var engines: [StubEngine] = []
        var nextOwnedPID: pid_t = 4200

        func makeEngine() -> any ProjectRunProcessEngine {
            let engine = StubEngine()
            engine.ownedProcessIDs = [nextOwnedPID]
            nextOwnedPID += 1
            engines.append(engine)
            return engine
        }
    }

    @MainActor
    private final class StubEngine: ProjectRunProcessEngine {
        let terminalView = NSView()
        var onExit: ((Int32?) -> Void)?
        var onShellState: ((Bool, Int32?) -> Void)?
        var onUserInterrupt: (() -> Void)?
        var isShellReady = false
        var ownedProcessIDs: Set<pid_t>? = [4200]
        var physicalMemoryBytes: UInt64? = 64 * 1_024 * 1_024
        private(set) var commands: [String] = []
        private(set) var signals: [Int32] = []

        func startShell(executable _: String, workingDirectory _: String) throws {
            isShellReady = true
            onShellState?(true, 0)
        }

        func execute(command: String, workingDirectory _: String) throws {
            commands.append(command)
            isShellReady = false
            onShellState?(false, nil)
        }

        func interrupt() -> Bool {
            signals.append(SIGINT)
            return true
        }

        func prompt(exitCode: Int32) {
            isShellReady = true
            onShellState?(true, exitCode)
        }

        func signalProcessGroups(_ signal: Int32) -> Bool {
            signals.append(signal)
            if signal == SIGKILL {
                ownedProcessIDs = []
            }
            return true
        }

        func start(
            executable _: String,
            arguments _: [String],
            loginName _: String,
            workingDirectory _: String
        ) throws {}

        func clearTerminal() {}
        func tearDownForForcedRemoval() {}
    }

    private struct StubShellProvider: ProjectRunShellProviding {
        func defaultLoginShell() throws -> String { "/bin/zsh" }
    }

    @MainActor
    private final class StubScheduler: ProjectRunScheduling {
        private(set) var actions: [() -> Void] = []
        func schedule(after _: Duration, _ action: @escaping () -> Void) { actions.append(action) }
        func runAll(maxSteps: Int = 64) {
            var remaining = maxSteps
            while !actions.isEmpty && remaining > 0 {
                remaining -= 1
                let action = actions.removeFirst()
                action()
            }
            XCTAssertTrue(actions.isEmpty, "StubScheduler exceeded \(maxSteps) steps")
        }
    }

    @MainActor
    private func makeFixture(
        in directory: URL,
        scanListeningPorts: @escaping @Sendable () -> Result<[PortListenerProcess], PortScanError> = { .success([]) }
    ) throws -> (ProjectsViewModel, ProjectRunCoordinator, StubEngineFactory, StubScheduler, DevEnvAppDelegate) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let projectsModel = ProjectsViewModel(store: store)
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: projectsModel,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler,
            batchStartChunkSize: 3,
            batchStartChunkDelay: .milliseconds(10),
            scanListeningPorts: scanListeningPorts
        )
        let delegate = DevEnvAppDelegate(projectsModel: projectsModel, runCoordinator: coordinator)
        return (projectsModel, coordinator, factory, scheduler, delegate)
    }

    // MARK: - DEC-006: 状态栏图标与 Run Session Summary 口径

    @MainActor
    func testStatusBarIconStateTracksIdleRunningReadyAndFailureWithoutRedundantRenders() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, coordinator, factory, _, delegate) = try makeFixture(in: directory)
        let api = try XCTUnwrap(model.createRunConfiguration(name: "API", command: "go run .", workingDirectory: directory.path))
        let web = try XCTUnwrap(model.createRunConfiguration(name: "Web", command: "pnpm dev", workingDirectory: directory.path))

        delegate.updateStatusBarButtonIfNeeded(force: true)
        XCTAssertEqual(delegate.statusBarIconState, StatusBarIconState(runningCount: 0, readyCount: 0, exceptionalCount: 0))
        XCTAssertFalse(delegate.statusBarIconState.showsRunningCount)
        XCTAssertFalse(delegate.statusBarIconState.showsFailureDot)
        XCTAssertEqual(delegate.statusBarIconState.compactSummaryText, "0 个运行中")
        XCTAssertEqual(delegate.statusBarIconState.toolTip, "DevEnv")
        let initialRenderCount = delegate.statusBarIconRenderCount

        // 相同状态重复触发不重复渲染图标（DEC-002）
        delegate.updateStatusBarButtonIfNeeded()
        XCTAssertEqual(delegate.statusBarIconRenderCount, initialRenderCount)

        // 启动 2 个服务：展示运行数 2，无异常红点
        XCTAssertEqual(coordinator.run(api), .started)
        XCTAssertEqual(coordinator.run(web), .started)
        delegate.updateStatusBarButtonIfNeeded()
        XCTAssertEqual(delegate.statusBarIconState, StatusBarIconState(runningCount: 2, readyCount: 0, exceptionalCount: 0))
        XCTAssertTrue(delegate.statusBarIconState.showsRunningCount)
        XCTAssertFalse(delegate.statusBarIconState.showsFailureDot)
        XCTAssertEqual(delegate.statusBarIconState.compactSummaryText, "2 个运行中")

        // 1 个进入就绪、1 个非零异常退出：摘要同时体现就绪与异常，红点激活
        factory.engines[0].prompt(exitCode: 0)
        factory.engines[1].prompt(exitCode: 1)
        delegate.updateStatusBarButtonIfNeeded()
        XCTAssertEqual(delegate.statusBarIconState, StatusBarIconState(runningCount: 0, readyCount: 1, exceptionalCount: 1))
        XCTAssertFalse(delegate.statusBarIconState.showsRunningCount)
        XCTAssertTrue(delegate.statusBarIconState.showsFailureDot)
        XCTAssertEqual(delegate.statusBarIconState.compactSummaryText, "1 个就绪 · 1 个异常")
        XCTAssertEqual(delegate.statusBarIconState.toolTip, "DevEnv · 1 个就绪 · 1 个异常")

        // 右键菜单懒构建：之前始终为 0，调用后才展示完整摘要与退出项
        XCTAssertEqual(delegate.statusMenuRebuildCount, 0)
        delegate.rebuildStatusMenu()
        XCTAssertEqual(delegate.statusMenuRebuildCount, 1)
        XCTAssertNotNil(delegate.statusMenu.item(withTitle: "1 个就绪 · 1 个异常"))
        XCTAssertEqual(delegate.statusMenu.item(withTitle: "退出 DevEnv…")?.keyEquivalent, "q")
    }

    // MARK: - DEC-003: 跨工作区默认视图、异常置顶、独立筛选与多词搜索

    @MainActor
    func testCrossWorkspaceDefaultViewPrioritizesFailuresAndDoesNotMutateMainWorkspace() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, coordinator, factory, _, delegate) = try makeFixture(in: directory)

        let wsB = try XCTUnwrap(model.createWorkspace(name: "工作区 B"))
        XCTAssertTrue(model.selectWorkspace(Workspace.defaultWorkspace.id))
        let apiA = try XCTUnwrap(model.createRunConfiguration(workspaceID: Workspace.defaultWorkspace.id, name: "API-A", command: "go run .", workingDirectory: directory.path))
        let idleA = try XCTUnwrap(model.createRunConfiguration(workspaceID: Workspace.defaultWorkspace.id, name: "Worker-A", command: "python worker.py", workingDirectory: directory.path))
        let webB = try XCTUnwrap(model.createRunConfiguration(workspaceID: wsB.id, name: "Web-B", command: "pnpm dev", workingDirectory: directory.path))
        let disabledB = try XCTUnwrap(model.createRunConfiguration(workspaceID: wsB.id, name: "Disabled-B", command: "ruby app.rb", workingDirectory: directory.path))
        XCTAssertTrue(model.setRunConfigurationEnabled(disabledB, isEnabled: false))

        let panel = delegate.statusBarPanelModel
        XCTAssertEqual(model.document.selectedWorkspaceID, Workspace.defaultWorkspace.id)

        // 0 个活跃服务时：默认 .allActive 自动回退展示全部可启动配置（禁用项排最后）
        let idleSnapshot = panel.snapshot()
        XCTAssertEqual(idleSnapshot.effectiveScope, .allActive)
        XCTAssertTrue(idleSnapshot.isShowingIdleFallbackInAllActive)
        XCTAssertEqual(idleSnapshot.entries.count, 4)
        XCTAssertEqual(idleSnapshot.entries.last?.id, disabledB.id)
        XCTAssertEqual(idleSnapshot.entries.last?.primaryAction, .disabled)

        // 启动 A 的 API 和 B 的 Web，让 B 的 Web 异常退出
        XCTAssertEqual(coordinator.run(apiA), .started)
        XCTAssertEqual(coordinator.run(webB), .started)
        factory.engines[1].prompt(exitCode: 2)

        // .allActive 只展示跨工作区活跃与异常服务，且异常置顶于运行中之前
        let activeSnapshot = panel.snapshot()
        XCTAssertFalse(activeSnapshot.isShowingIdleFallbackInAllActive)
        XCTAssertEqual(activeSnapshot.entries.map(\.id), [webB.id, apiA.id])
        XCTAssertTrue(activeSnapshot.entries[0].hasFailure)
        XCTAssertEqual(activeSnapshot.entries[1].state, .running)

        // 在 .allActive 中输入搜索词可跨全部工作区搜出未启动配置
        panel.searchText = "worker"
        XCTAssertEqual(panel.snapshot().entries.map(\.id), [idleA.id])
        panel.searchText = ""

        // 切换到工作区 B 胶囊：只看工作区 B 全部配置，且绝不改写主窗口 selectedWorkspaceID
        panel.selectScope(.workspace(wsB.id))
        XCTAssertEqual(model.document.selectedWorkspaceID, Workspace.defaultWorkspace.id)
        XCTAssertEqual(panel.snapshot().entries.map(\.id), [webB.id, disabledB.id])

        // 选中工作区被删除后，effectiveScope 自动回退到 .allActive
        XCTAssertTrue(model.deleteSavedContent(configurationIDs: [webB.id, disabledB.id], workspaceID: wsB.id))
        XCTAssertEqual(panel.snapshot().effectiveScope, .allActive)
    }

    // MARK: - DEC-001 & DEC-004: 单行一键操作与聚焦终端（不拉空 Shell）

    @MainActor
    func testRowFocusTerminalUsesUnifiedFocusContractWithoutSpawningShell() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, coordinator, _, _, delegate) = try makeFixture(in: directory)
        let config = try XCTUnwrap(model.createRunConfiguration(name: "API", command: "go run .", workingDirectory: directory.path))

        var openCount = 0
        delegate.connectMainWindow { openCount += 1 }
        var received: [Notification] = []
        let cancellable = NotificationCenter.default.publisher(for: .devEnvStatusBarAction)
            .sink { received.append($0) }
        defer { cancellable.cancel() }

        delegate.statusBarPanelModel.focusTerminal(config.id, openInspector: true)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }

        XCTAssertEqual(openCount, 1)
        XCTAssertNil(coordinator.session(for: config.id), "聚焦未启动配置时不得隐式拉起空 Shell（DEC-001）")
        let note = try XCTUnwrap(received.last)
        XCTAssertEqual(note.userInfo?["action"] as? String, DevEnvStatusBarAction.focusTerminal.rawValue)
        XCTAssertEqual(note.userInfo?["configurationID"] as? String, config.id)
        XCTAssertEqual(note.userInfo?["openInspector"] as? Bool, true)

        // 跳转到关联账号/端口占用管理页走 .openRoute 契约
        delegate.statusBarPanelModel.openMainRoute(.accounts, workspaceID: Workspace.defaultWorkspace.id)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        let routeNote = try XCTUnwrap(received.last)
        XCTAssertEqual(routeNote.userInfo?["action"] as? String, DevEnvStatusBarAction.openRoute.rawValue)
        XCTAssertEqual(routeNote.userInfo?["route"] as? String, MainRoute.accounts.rawValue)
        XCTAssertEqual(routeNote.userInfo?["workspaceID"] as? String, Workspace.defaultWorkspace.id)
    }

    @MainActor
    func testSingleServiceOneClickStartRestartStopCloseAndDisabledGuard() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, coordinator, factory, scheduler, delegate) = try makeFixture(in: directory)
        let api = try XCTUnwrap(model.createRunConfiguration(
            name: "API",
            command: "go run .",
            workingDirectory: directory.path,
            webURL: "http://localhost:8080"
        ))
        let panel = delegate.statusBarPanelModel

        var copied: [String] = []
        panel.copyToPasteboard = { copied.append($0) }

        // 未运行时不可打开网页，但可一键复制网页地址与启动
        let idleEntry = try XCTUnwrap(panel.snapshot().entries.first { $0.id == api.id })
        XCTAssertTrue(idleEntry.hasWebURL)
        XCTAssertFalse(idleEntry.canOpenWebPage)
        XCTAssertEqual(idleEntry.primaryAction, .start)
        panel.copyWebURL(api.id)
        XCTAssertEqual(copied, ["http://localhost:8080"])

        // 一键启动
        panel.startConfiguration(api.id)
        XCTAssertEqual(coordinator.session(for: api.id)?.state, .running)
        let runningEntry = try XCTUnwrap(panel.snapshot().entries.first { $0.id == api.id })
        XCTAssertTrue(runningEntry.canOpenWebPage)
        XCTAssertTrue(runningEntry.canRestart)
        XCTAssertEqual(runningEntry.primaryAction, .stop)

        // 一键重启
        panel.restartConfiguration(api.id)
        XCTAssertEqual(coordinator.session(for: api.id)?.state, .restarting)
        factory.engines[0].prompt(exitCode: 0)
        XCTAssertEqual(coordinator.session(for: api.id)?.state, .running)
        XCTAssertEqual(factory.engines[0].commands.count, 2)

        // 一键停止 → 就绪后可关闭终端
        panel.stopConfiguration(api.id)
        XCTAssertEqual(coordinator.session(for: api.id)?.state, .stopping)
        factory.engines[0].prompt(exitCode: 0)
        let readyEntry = try XCTUnwrap(panel.snapshot().entries.first { $0.id == api.id })
        XCTAssertTrue(readyEntry.canCloseTerminal)
        XCTAssertEqual(readyEntry.primaryAction, .start, "就绪态主按钮应支持一键重新运行")
        panel.closeReadyTerminal(api.id)
        scheduler.runAll()
        XCTAssertNil(coordinator.session(for: api.id))
    }

    // MARK: - DEC-005: 内联 >5 批量启动确认与关闭清理

    @MainActor
    func testInlineBatchStartConfirmationCancelsOnCloseAndScopeSwitch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, coordinator, factory, _, delegate) = try makeFixture(in: directory)
        let wsB = try XCTUnwrap(model.createWorkspace(name: "其他"))
        for idx in 1 ... 6 {
            _ = try XCTUnwrap(model.createRunConfiguration(name: "Svc \(idx)", command: "echo \(idx)", workingDirectory: directory.path))
        }
        let panel = delegate.statusBarPanelModel

        panel.requestBatchStart(workspaceID: nil)
        XCTAssertEqual(panel.pendingInlineBatchStart?.startRequests.count, 6)
        XCTAssertEqual(panel.pendingInlineBatchStartSummary?.totalCount, 6)
        XCTAssertNil(coordinator.pendingBatchStart)
        XCTAssertTrue(factory.engines.isEmpty)

        // 切换工作区胶囊应取消待确认意图
        panel.selectScope(.workspace(wsB.id))
        XCTAssertNil(panel.pendingInlineBatchStart)

        // 再次触发后关闭 Popover 也应取消待确认意图
        panel.selectScope(.allActive)
        panel.requestBatchStart(workspaceID: nil)
        XCTAssertNotNil(panel.pendingInlineBatchStart)
        panel.handlePopoverDidClose()
        XCTAssertNil(panel.pendingInlineBatchStart)
    }

    // MARK: - DEC-007: 确证监听端口、按需零轮询扫描、工作区账号速查与密码收起清零

    @MainActor
    func testPortsOnDemandRefreshAndCopyOpenActions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let scanCounter = PortScanCounter()
        let listener = PortListenerProcess(
            processName: "node",
            pid: 4200,
            bindings: [ListenerBinding(address: "127.0.0.1", port: 3000, family: .ipv4)]
        )
        let (model, coordinator, _, _, delegate) = try makeFixture(in: directory) {
            scanCounter.increment()
            return .success([listener])
        }
        let web = try XCTUnwrap(model.createRunConfiguration(name: "Web", command: "pnpm dev", workingDirectory: directory.path))
        let panel = delegate.statusBarPanelModel

        // 空闲态打开 Popover 绝不触发端口扫描（零轮询护栏）
        panel.handlePopoverDidOpen()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(scanCounter.value, 0, "无活动会话时打开状态栏不得触发端口扫描")

        // 启动服务后打开 Popover 按需触发一次扫描并呈现确证端口
        XCTAssertEqual(coordinator.run(web), .started)
        panel.handlePopoverDidOpen()
        for _ in 0 ..< 40 where coordinator.listeningPorts(for: web.id).isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(scanCounter.value, 1)
        let entry = try XCTUnwrap(panel.snapshot().entries.first { $0.id == web.id })
        XCTAssertEqual(entry.ports, [3000])

        var copied: [String] = []
        var openedURLs: [URL] = []
        var closedCount = 0
        panel.copyToPasteboard = { copied.append($0) }
        panel.openURL = { openedURLs.append($0); return true }
        panel.onClosePopover = { closedCount += 1 }

        panel.copyPort(3000)
        panel.copyLocalURL(forPort: 3000)
        XCTAssertEqual(copied, ["3000", "http://localhost:3000"])
        XCTAssertEqual(closedCount, 0)

        panel.openLocalPort(3000)
        XCTAssertEqual(openedURLs.map(\.absoluteString), ["http://localhost:3000"])
        XCTAssertEqual(closedCount, 1)
    }

    @MainActor
    func testAccountsQuickLookupMasksPasswordsByDefaultAndClearsOnClose() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, _, _, _, delegate) = try makeFixture(in: directory)

        let wsB = try XCTUnwrap(model.createWorkspace(name: "后台"))
        let accA = try XCTUnwrap(model.upsertWorkspaceAccount(
            WorkspaceAccount(
                label: "管理员",
                username: "admin@example.com",
                password: "secret-a",
                loginURL: "http://localhost:3000/login",
                note: "本地测试号",
                isDefault: true
            ),
            in: Workspace.defaultWorkspace.id
        ))
        _ = try XCTUnwrap(model.upsertWorkspaceAccount(
            WorkspaceAccount(
                label: "运营",
                username: "ops@example.com",
                password: "secret-b",
                loginURL: nil,
                note: nil,
                isDefault: true
            ),
            in: wsB.id
        ))

        let panel = delegate.statusBarPanelModel
        var copied: [String] = []
        var openedURLs: [URL] = []
        panel.copyToPasteboard = { copied.append($0) }
        panel.openURL = { openedURLs.append($0); return true }

        // .allActive 聚合全部工作区账号
        let allSnap = panel.snapshot()
        XCTAssertEqual(allSnap.accountGroups.count, 2)
        XCTAssertEqual(allSnap.totalAccountCountInScope, 2)

        // 切到指定工作区只看该工作区账号
        panel.selectScope(.workspace(Workspace.defaultWorkspace.id))
        let wsSnap = panel.snapshot()
        XCTAssertEqual(wsSnap.accountGroups.count, 1)
        XCTAssertEqual(wsSnap.accountGroups.first?.accounts.map(\.id), [accA.id])

        // 默认掩码；复制密码不展开明文
        panel.toggleAccountsView()
        XCTAssertTrue(panel.isShowingAccounts)
        XCTAssertTrue(panel.revealedAccountIDs.isEmpty)
        panel.copySecret("secret-a", feedback: "已复制密码")
        XCTAssertEqual(copied, ["secret-a"])
        XCTAssertTrue(panel.revealedAccountIDs.isEmpty)

        // 手动显隐后，关闭账号视图或关闭 Popover 必须强制清空明文态（DEC-007）
        panel.toggleRevealAccountPassword(accA.id)
        XCTAssertTrue(panel.revealedAccountIDs.contains(accA.id))
        panel.toggleAccountsView()
        XCTAssertFalse(panel.isShowingAccounts)
        XCTAssertTrue(panel.revealedAccountIDs.isEmpty)

        panel.toggleAccountsView()
        panel.toggleRevealAccountPassword(accA.id)
        XCTAssertTrue(panel.revealedAccountIDs.contains(accA.id))
        panel.handlePopoverDidClose()
        XCTAssertFalse(panel.isShowingAccounts)
        XCTAssertTrue(panel.revealedAccountIDs.isEmpty, "Popover 关闭时必须强制清空明文密码显隐状态")

        // 登录页一键直开
        panel.openAccountLoginURL("http://localhost:3000/login")
        XCTAssertEqual(openedURLs.map(\.absoluteString), ["http://localhost:3000/login"])
    }

    @MainActor
    func testPopoverDidCloseTearsDownContentViewControllerAndClearsSensitiveState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, _, _, _, delegate) = try makeFixture(in: directory)
        let acc = try XCTUnwrap(model.upsertWorkspaceAccount(
            WorkspaceAccount(label: "测试", username: "dev", password: "pw", isDefault: true),
            in: Workspace.defaultWorkspace.id
        ))
        for idx in 1 ... 6 {
            _ = try XCTUnwrap(model.createRunConfiguration(name: "Svc \(idx)", command: "echo \(idx)", workingDirectory: directory.path))
        }

        // 模拟 Popover 挂载与展开态操作
        delegate.statusPopover.contentViewController = NSViewController()
        let panel = delegate.statusBarPanelModel
        panel.toggleAccountsView()
        panel.toggleRevealAccountPassword(acc.id)
        panel.requestBatchStart(workspaceID: nil)
        panel.searchText = "svc"

        XCTAssertNotNil(delegate.statusPopover.contentViewController)
        XCTAssertFalse(panel.revealedAccountIDs.isEmpty)
        XCTAssertNotNil(panel.pendingInlineBatchStart)

        // 模拟 Popover 关闭回调：必须卸载宿主视图控制器并清空敏感明文态、未确认批量意图与搜索词
        delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: delegate.statusPopover))
        XCTAssertNil(delegate.statusPopover.contentViewController, "关闭 Popover 后必须卸载 SwiftUI 宿主实现关闭态零渲染")
        XCTAssertTrue(panel.revealedAccountIDs.isEmpty)
        XCTAssertFalse(panel.isShowingAccounts)
        XCTAssertNil(panel.pendingInlineBatchStart)
        XCTAssertEqual(panel.searchText, "")
    }

    // MARK: - REV-001: 状态栏左右键与 `.transient` 关闭防重入

    @MainActor
    func testStatusBarClickPolicyPreventsTransientReopenAndSupportsRightClickContextMenu() throws {
        // 纯状态机：展开态左键收起；刚被 `.transient` 同事件或极短时间内自动关闭的左键忽略不重开；右键恒弹精简菜单
        XCTAssertEqual(
            StatusBarClickActionPolicy.decide(
                isSecondaryClick: false,
                isPopoverShown: true,
                eventNumber: 10,
                lastAutoDismissEventNumber: nil,
                elapsedSinceAutoDismiss: nil
            ),
            .closePopover
        )
        XCTAssertEqual(
            StatusBarClickActionPolicy.decide(
                isSecondaryClick: false,
                isPopoverShown: false,
                eventNumber: 42,
                lastAutoDismissEventNumber: 42,
                elapsedSinceAutoDismiss: 1.0
            ),
            .ignoreReentry
        )
        XCTAssertEqual(
            StatusBarClickActionPolicy.decide(
                isSecondaryClick: false,
                isPopoverShown: false,
                eventNumber: 43,
                lastAutoDismissEventNumber: 42,
                elapsedSinceAutoDismiss: 0.05
            ),
            .ignoreReentry
        )
        XCTAssertEqual(
            StatusBarClickActionPolicy.decide(
                isSecondaryClick: false,
                isPopoverShown: false,
                eventNumber: 44,
                lastAutoDismissEventNumber: 42,
                elapsedSinceAutoDismiss: 0.3
            ),
            .openPopover
        )
        XCTAssertEqual(
            StatusBarClickActionPolicy.decide(
                isSecondaryClick: true,
                isPopoverShown: true,
                eventNumber: 45,
                lastAutoDismissEventNumber: 45,
                elapsedSinceAutoDismiss: 0.01
            ),
            .showContextMenu
        )

        // 端到端检验 DevEnvAppDelegate.handleStatusItemAction 防重入与右键菜单懒构建
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (_, _, _, _, delegate) = try makeFixture(in: directory)
        let now = Date()
        delegate.recordPopoverAutoDismissIfNeeded(eventNumber: 77, now: now)

        let suppressed = delegate.handleStatusItemAction(
            isSecondaryClick: false,
            eventNumber: 77,
            now: now.addingTimeInterval(0.02),
            relativeTo: nil
        )
        XCTAssertEqual(suppressed, .ignoreReentry)
        XCTAssertFalse(delegate.isPopoverContentMounted)

        let nextClick = delegate.handleStatusItemAction(
            isSecondaryClick: false,
            eventNumber: 78,
            now: now.addingTimeInterval(0.5),
            relativeTo: nil
        )
        XCTAssertEqual(nextClick, .openPopover)

        let rightClick = delegate.handleStatusItemAction(
            isSecondaryClick: true,
            eventNumber: 79,
            now: now.addingTimeInterval(0.6),
            relativeTo: nil
        )
        XCTAssertEqual(rightClick, .showContextMenu)
        XCTAssertEqual(delegate.statusMenuRebuildCount, 1)
    }

    @MainActor
    func testMouseEventNumberSafelyHandlesMouseClickAndNonMouseEvents() throws {
        XCTAssertNil(StatusBarClickActionPolicy.mouseEventNumber(from: nil))

        let mouseClickTypes: [NSEvent.EventType] = [
            .leftMouseDown,
            .leftMouseUp,
            .rightMouseDown,
            .rightMouseUp,
            .otherMouseDown,
            .otherMouseUp,
        ]
        for (offset, type) in mouseClickTypes.enumerated() {
            let expectedNumber = 100 + offset
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    eventNumber: expectedNumber,
                    clickCount: 1,
                    pressure: 1
                )
            )
            XCTAssertEqual(
                StatusBarClickActionPolicy.mouseEventNumber(from: event),
                expectedNumber,
                "合法鼠标点击事件 \(type.rawValue) 应返回原始 eventNumber"
            )
        }

        var nonClickEvents: [NSEvent] = []
        for type in [NSEvent.EventType.keyDown, .keyUp, .flagsChanged] {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    characters: "\u{1b}",
                    charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false,
                    keyCode: 53
                )
            )
            nonClickEvents.append(event)
        }
        for type in [NSEvent.EventType.appKitDefined, .systemDefined, .applicationDefined, .periodic] {
            let event = try XCTUnwrap(
                NSEvent.otherEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    subtype: 0,
                    data1: 0,
                    data2: 0
                )
            )
            nonClickEvents.append(event)
        }
        for type in [NSEvent.EventType.mouseEntered, .mouseExited, .cursorUpdate] {
            let event = try XCTUnwrap(
                NSEvent.enterExitEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    eventNumber: 42,
                    trackingNumber: 1,
                    userData: nil
                )
            )
            nonClickEvents.append(event)
        }
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged] {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    eventNumber: 42,
                    clickCount: 0,
                    pressure: 0
                )
            )
            nonClickEvents.append(event)
        }
        if let cgScroll = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 1,
            wheel1: 1,
            wheel2: 0,
            wheel3: 0
        ), let scrollEvent = NSEvent(cgEvent: cgScroll) {
            nonClickEvents.append(scrollEvent)
        } else {
            XCTFail("应能构造真实 scrollWheel NSEvent")
        }

        for event in nonClickEvents {
            XCTAssertNil(
                StatusBarClickActionPolicy.mouseEventNumber(from: event),
                "非鼠标点击事件 \(event.type.rawValue) 必须安全返回 nil，不得触发 -[NSEvent eventNumber] 异常"
            )
        }
    }

    @MainActor
    func testPopoverDidCloseCompletesTeardownWhenCurrentEventIsNonMouseEvent() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, coordinator, _, _, delegate) = try makeFixture(in: directory)

        let app = NSApplication.shared
        let nonMouseEvents: [NSEvent] = [
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    characters: "\u{1b}",
                    charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false,
                    keyCode: 53
                )
            ),
            try XCTUnwrap(
                NSEvent.otherEvent(
                    with: .appKitDefined,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    subtype: 0,
                    data1: 0,
                    data2: 0
                )
            ),
        ]

        // 分别验证 .transient 自动关闭与显式 closeStatusPopover 后触发 popoverDidClose 在非鼠标 currentEvent 下均安全卸载
        for (index, event) in nonMouseEvents.enumerated() {
            let hostingController = NSHostingController(
                rootView: StatusBarPopoverView(
                    panelModel: delegate.statusBarPanelModel,
                    projectsModel: model,
                    runCoordinator: coordinator
                )
            )
            delegate.statusPopover.contentViewController = hostingController
            delegate.installPopoverMonitorsForMountedPopover()
            XCTAssertTrue(delegate.isPopoverContentMounted)

            app.postEvent(event, atStart: true)
            _ = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true)
            XCTAssertEqual(app.currentEvent?.type, event.type)

            if index == 1 {
                delegate.closeStatusPopover()
            }
            delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: delegate.statusPopover))

            XCTAssertFalse(delegate.isPopoverContentMounted)
            XCTAssertNil(delegate.statusPopover.contentViewController)
            XCTAssertFalse(delegate.hasActivePopoverMonitors)
            XCTAssertEqual(delegate.popoverCloseTeardownCount, index + 1)
        }
    }

    // MARK: - REV-002 & REV-005: 外部点击/Esc 监听成对安装移除、无主窗误拉起与单次卸载

    @MainActor
    func testPopoverEventMonitorsArePairedAcrossOpenCloseAndApplicationExit() throws {
        XCTAssertFalse(StatusBarClickActionPolicy.shouldActivateApplicationForPopover(hasVisibleMainWindow: true))
        XCTAssertTrue(StatusBarClickActionPolicy.shouldActivateApplicationForPopover(hasVisibleMainWindow: false))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler
        )

        var nextToken = 0
        var activeTokens: Set<Int> = []
        var capturedGlobalHandler: (@MainActor (Int?) -> Void)?
        let monitorFactory = DevEnvAppDelegate.PopoverEventMonitorFactory(
            addGlobalMouseDown: { handler in
                nextToken += 1
                activeTokens.insert(nextToken)
                capturedGlobalHandler = handler
                return nextToken
            },
            addLocalEscapeKeyDown: { _ in
                nextToken += 1
                activeTokens.insert(nextToken)
                return nextToken
            },
            removeMonitor: { token in
                if let id = token as? Int {
                    activeTokens.remove(id)
                }
            }
        )

        let delegate = DevEnvAppDelegate(
            projectsModel: model,
            runCoordinator: coordinator,
            popoverMonitorFactory: monitorFactory
        )

        XCTAssertFalse(delegate.hasActivePopoverMonitors)
        XCTAssertTrue(activeTokens.isEmpty)

        // 模拟挂载并安装监控（1 全局 + 1 本地 Esc）
        delegate.statusPopover.contentViewController = NSViewController()
        delegate.installPopoverMonitorsForMountedPopover()
        XCTAssertTrue(delegate.hasActivePopoverMonitors)
        XCTAssertEqual(activeTokens.count, 2)

        // 模拟点击外部应用触发全局 monitor → 自动关闭并移除所有 monitor，且仅执行单次卸载
        capturedGlobalHandler?(nil)
        XCTAssertFalse(delegate.hasActivePopoverMonitors)
        XCTAssertTrue(activeTokens.isEmpty, "关闭 Popover 后不得残留任何外部事件监听")
        XCTAssertNil(delegate.statusPopover.contentViewController)
        XCTAssertEqual(delegate.popoverCloseTeardownCount, 1)

        // 随后再次收到 popoverDidClose 不得重复卸载
        delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: delegate.statusPopover))
        XCTAssertEqual(delegate.popoverCloseTeardownCount, 1)

        // 退出应用时必须强制移除残留 monitor 与内容
        delegate.statusPopover.contentViewController = NSViewController()
        delegate.installPopoverMonitorsForMountedPopover()
        XCTAssertEqual(activeTokens.count, 2)
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateNow)
        XCTAssertFalse(delegate.hasActivePopoverMonitors)
        XCTAssertTrue(activeTokens.isEmpty)
        XCTAssertNil(delegate.statusPopover.contentViewController)
    }

    // MARK: - REV-003: 切换工作区胶囊强制清空已展开明文密码

    @MainActor
    func testSelectScopeClearsRevealedAccountPasswords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, _, _, _, delegate) = try makeFixture(in: directory)
        let wsB = try XCTUnwrap(model.createWorkspace(name: "工作区 B"))
        let acc = try XCTUnwrap(model.upsertWorkspaceAccount(
            WorkspaceAccount(label: "管理员", username: "admin", password: "secret", isDefault: true),
            in: Workspace.defaultWorkspace.id
        ))

        let panel = delegate.statusBarPanelModel
        panel.toggleAccountsView()
        panel.toggleRevealAccountPassword(acc.id)
        XCTAssertTrue(panel.revealedAccountIDs.contains(acc.id))

        panel.selectScope(.workspace(wsB.id))
        XCTAssertTrue(panel.revealedAccountIDs.isEmpty, "切换工作区胶囊时必须清空明文密码显隐态（REV-003）")

        panel.selectScope(.allActive)
        XCTAssertTrue(panel.revealedAccountIDs.isEmpty)
    }

    // MARK: - REV-004: 删除期间禁用启/重启 + 设置页脏草稿不提前改写工作区

    @MainActor
    func testActiveDeletionDisablesStartAndRestartInProjectionAndActions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, coordinator, factory, _, delegate) = try makeFixture(in: directory)
        let config = try XCTUnwrap(model.createRunConfiguration(name: "API", command: "go run .", workingDirectory: directory.path))
        XCTAssertEqual(coordinator.run(config), .started)

        // 进入 activeDeletion（引擎尚未退出，删除停在等待会话结束阶段）
        coordinator.requestDeletion(configurationID: config.id)
        coordinator.confirmDeletion()
        XCTAssertNotNil(coordinator.activeDeletion)

        let panel = delegate.statusBarPanelModel
        let entry = try XCTUnwrap(panel.snapshot().entries.first { $0.id == config.id })
        XCTAssertFalse(entry.canStart, "处于 activeDeletion 的配置不得允许启动")
        XCTAssertFalse(entry.canRestart, "处于 activeDeletion 的配置不得允许重启")

        let commandCountBefore = factory.engines[0].commands.count
        panel.startConfiguration(config.id)
        panel.restartConfiguration(config.id)
        XCTAssertEqual(factory.engines[0].commands.count, commandCountBefore)
    }

    func testOpenRouteTransitionDefersWorkspaceSwitchWhenSettingsHasUnsavedDraft() {
        // 设置页存在未保存修改：离开设置页前必须拦截确认，绝不提前改写工作区
        XCTAssertEqual(
            RouteWorkspaceTransition.resolve(
                currentRoute: .settings,
                hasUnsavedSettings: true,
                targetRoute: .accounts,
                targetWorkspaceID: "ws-b"
            ),
            .promptUnsavedSettings(pendingRoute: .accounts, pendingWorkspaceID: "ws-b")
        )

        // 设置页无未保存修改：立即切换工作区并跳转路由
        XCTAssertEqual(
            RouteWorkspaceTransition.resolve(
                currentRoute: .settings,
                hasUnsavedSettings: false,
                targetRoute: .accounts,
                targetWorkspaceID: "ws-b"
            ),
            .applyImmediately(route: .accounts, workspaceID: "ws-b", routeChanged: true)
        )

        // 已在目标页（如关联账号页）：仅更新工作区不重复触发路由切换
        XCTAssertEqual(
            RouteWorkspaceTransition.resolve(
                currentRoute: .accounts,
                hasUnsavedSettings: false,
                targetRoute: .accounts,
                targetWorkspaceID: "ws-b"
            ),
            .applyImmediately(route: .accounts, workspaceID: "ws-b", routeChanged: false)
        )
    }

    // MARK: - REV-005: 跨工作区名 + 服务关键词/端口多词 AND 搜索

    @MainActor
    func testCrossWorkspaceMultiTokenSearchMatchesWorkspaceAndServiceOrPort() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = PortListenerProcess(
            processName: "node",
            pid: 4200,
            bindings: [ListenerBinding(address: "127.0.0.1", port: 3000, family: .ipv4)]
        )
        let (model, coordinator, _, _, delegate) = try makeFixture(in: directory) {
            .success([listener])
        }
        let wsB = try XCTUnwrap(model.createWorkspace(name: "工作区B"))
        _ = try XCTUnwrap(model.createRunConfiguration(workspaceID: Workspace.defaultWorkspace.id, name: "API", command: "go run .", workingDirectory: directory.path))
        let apiB = try XCTUnwrap(model.createRunConfiguration(workspaceID: wsB.id, name: "API", command: "node server.js", workingDirectory: directory.path))
        let webB = try XCTUnwrap(model.createRunConfiguration(workspaceID: wsB.id, name: "Web", command: "pnpm dev", workingDirectory: directory.path))

        XCTAssertEqual(coordinator.run(apiB), .started)
        coordinator.refreshListeningPorts(force: true)
        for _ in 0 ..< 40 where coordinator.listeningPorts(for: apiB.id).isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        let panel = delegate.statusBarPanelModel
        panel.searchText = "工作区B api"
        XCTAssertEqual(panel.snapshot().entries.map(\.id), [apiB.id])

        panel.searchText = "工作区B :3000"
        XCTAssertEqual(panel.snapshot().entries.map(\.id), [apiB.id])

        panel.searchText = "工作区B web"
        XCTAssertEqual(panel.snapshot().entries.map(\.id), [webB.id])

        panel.searchText = "工作区B nonexistent"
        XCTAssertTrue(panel.snapshot().entries.isEmpty)
    }

    // MARK: - Task-BarScroll-001: 顶部筛选胶囊栏溢出判定、左键拖动平移、滚轮横滚与监听成对释放

    func testScopeScrollMetricsDetectsOverflowAndEdgeFadeBoundaries() {
        // 未溢出：左右均不显示渐隐
        let fits = StatusBarScopeScrollMetrics(offsetX: 0, contentWidth: 360, containerWidth: 396)
        XCTAssertFalse(fits.isScrollable)
        XCTAssertFalse(fits.canScrollLeading)
        XCTAssertFalse(fits.canScrollTrailing)
        XCTAssertEqual(fits.clampedOffsetX(50), 0)

        // 溢出且位于最左侧：仅右侧显示渐隐
        let atStart = StatusBarScopeScrollMetrics(offsetX: 0, contentWidth: 720, containerWidth: 396)
        XCTAssertTrue(atStart.isScrollable)
        XCTAssertFalse(atStart.canScrollLeading)
        XCTAssertTrue(atStart.canScrollTrailing)
        XCTAssertEqual(atStart.maxOffsetX, 324)

        // 位于中间：左右两侧均显示渐隐
        let inMiddle = StatusBarScopeScrollMetrics(offsetX: 120, contentWidth: 720, containerWidth: 396)
        XCTAssertTrue(inMiddle.canScrollLeading)
        XCTAssertTrue(inMiddle.canScrollTrailing)

        // 抵达最右侧（允许 1pt 浮点容差）：仅左侧显示渐隐
        let atEnd = StatusBarScopeScrollMetrics(offsetX: 323.5, contentWidth: 720, containerWidth: 396)
        XCTAssertTrue(atEnd.canScrollLeading)
        XCTAssertFalse(atEnd.canScrollTrailing)
        XCTAssertEqual(atEnd.clampedOffsetX(999), 324)
        XCTAssertEqual(atEnd.clampedOffsetX(-20), 0)
    }

    func testScopeWheelScrollPolicyMapsVerticalWheelAndPassesThroughTrackpadHorizontal() {
        // 未溢出时不拦截
        XCTAssertNil(
            StatusBarScopeWheelScrollPolicy.horizontalOriginDelta(
                scrollingDeltaX: 0,
                scrollingDeltaY: -3,
                hasPreciseScrollingDeltas: false,
                maxOffsetX: 0
            )
        )

        // 普通鼠标向下滚轮（deltaY < 0）应向右滚动内容（origin.x 增加）
        XCTAssertEqual(
            StatusBarScopeWheelScrollPolicy.horizontalOriginDelta(
                scrollingDeltaX: 0,
                scrollingDeltaY: -3,
                hasPreciseScrollingDeltas: false,
                maxOffsetX: 200
            ),
            36
        )

        // 普通鼠标向上滚轮（deltaY > 0）应向左滚动内容（origin.x 减少）
        XCTAssertEqual(
            StatusBarScopeWheelScrollPolicy.horizontalOriginDelta(
                scrollingDeltaX: 0,
                scrollingDeltaY: 2,
                hasPreciseScrollingDeltas: false,
                maxOffsetX: 200
            ),
            -24
        )

        // 平滑鼠标纯垂直滚轮（hasPrecise = true, deltaX == 0）按点值直接映射
        XCTAssertEqual(
            StatusBarScopeWheelScrollPolicy.horizontalOriginDelta(
                scrollingDeltaX: 0,
                scrollingDeltaY: -18,
                hasPreciseScrollingDeltas: true,
                maxOffsetX: 200
            ),
            18
        )

        // 触控板双指横滑 / 横向滚轮（deltaX != 0）返回 nil，交由原生 NSScrollView 直通
        XCTAssertNil(
            StatusBarScopeWheelScrollPolicy.horizontalOriginDelta(
                scrollingDeltaX: -12,
                scrollingDeltaY: -4,
                hasPreciseScrollingDeltas: true,
                maxOffsetX: 200
            )
        )
    }

    func testScopeDragPanStateRespectsThresholdClampsAndCancelsButtonClickAfterDrag() {
        var state = StatusBarScopeDragPanState()

        // 未溢出时不进入追踪，保持点击透传
        state.beginTracking(pointerX: 100, currentOriginX: 0, maxOffsetX: 0)
        XCTAssertFalse(state.isTracking)
        XCTAssertEqual(state.handleDrag(pointerX: 60, maxOffsetX: 0), .passThrough)
        XCTAssertEqual(state.endTracking(), .passThrough)

        // 轻微抖动（< 4pt）视为普通点击，不触发拖动也不取消点击
        state.beginTracking(pointerX: 100, currentOriginX: 20, maxOffsetX: 300)
        XCTAssertTrue(state.isTracking)
        XCTAssertEqual(state.handleDrag(pointerX: 97, maxOffsetX: 300), .passThrough)
        XCTAssertFalse(state.isDragging)
        XCTAssertEqual(state.endTracking(), .passThrough)
        XCTAssertFalse(state.isTracking)

        // 超过阈值后进入平移，拖出边界正确 clamp，即使拖回起点松手也必须取消按钮点击防误触
        state.beginTracking(pointerX: 100, currentOriginX: 50, maxOffsetX: 300)
        XCTAssertEqual(state.handleDrag(pointerX: 60, maxOffsetX: 300), .pan(targetOriginX: 90))
        XCTAssertTrue(state.isDragging)
        XCTAssertEqual(state.handleDrag(pointerX: -500, maxOffsetX: 300), .pan(targetOriginX: 300))
        XCTAssertEqual(state.handleDrag(pointerX: 500, maxOffsetX: 300), .pan(targetOriginX: 0))
        // 拖回原按压位置松手仍须返回 .cancelButtonClick
        XCTAssertEqual(state.handleDrag(pointerX: 100, maxOffsetX: 300), .pan(targetOriginX: 50))
        XCTAssertEqual(state.endTracking(), .cancelButtonClick)
        XCTAssertFalse(state.isTracking)
        XCTAssertFalse(state.isDragging)
    }

    @MainActor
    func testScopeScrollInteractionControllerDragsWheelsAndPairsMonitorsCleanly() throws {
        var nextToken = 0
        var activeTokens: Set<Int> = []
        var cursorStates: [Bool] = []

        let factory = StatusBarScopeScrollInteractionController.MonitorFactory(
            addLocalMonitor: { _, _ in
                nextToken += 1
                activeTokens.insert(nextToken)
                return nextToken
            },
            removeMonitor: { token in
                if let id = token as? Int {
                    activeTokens.remove(id)
                }
            }
        )
        let controller = StatusBarScopeScrollInteractionController(
            monitorFactory: factory,
            setDraggingCursor: { cursorStates.append($0) }
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 396, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 120, width: 396, height: 40))
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        let documentView = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 40))
        scrollView.documentView = documentView
        window.contentView?.addSubview(scrollView)

        XCTAssertFalse(controller.hasActiveMonitor)
        controller.attach(to: documentView, scrollView: scrollView)
        XCTAssertTrue(controller.hasActiveMonitor)
        XCTAssertEqual(activeTokens.count, 1)

        // 重复 attach 必须先卸载旧监听，避免泄漏
        controller.attach(to: documentView, scrollView: scrollView)
        XCTAssertEqual(activeTokens.count, 1)

        func makeMouseEvent(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type,
                    location: NSPoint(x: x, y: y),
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: type == .leftMouseUp ? 0 : 1
                )
            )
        }

        // 1. 胶囊栏内轻点（位移 < 4pt）：透传给按钮，不改变滚动偏移
        let clickDown = try makeMouseEvent(.leftMouseDown, x: 100, y: 140)
        let clickUp = try makeMouseEvent(.leftMouseUp, x: 101, y: 140)
        XCTAssertEqual(controller.handleEvent(clickDown), .passThrough)
        XCTAssertEqual(controller.handleEvent(clickUp), .passThrough)
        XCTAssertEqual(scrollView.contentView.bounds.origin.x, 0)
        XCTAssertTrue(cursorStates.isEmpty)

        // 2. 胶囊栏内按住左键向左拖动 60pt，再松手：滚动至 60pt、消费拖动事件、松手取消按钮点击防误触
        let dragDown = try makeMouseEvent(.leftMouseDown, x: 180, y: 140)
        let dragMove = try makeMouseEvent(.leftMouseDragged, x: 120, y: 140)
        let dragUp = try makeMouseEvent(.leftMouseUp, x: 120, y: 140)
        XCTAssertEqual(controller.handleEvent(dragDown), .passThrough)
        XCTAssertEqual(controller.handleEvent(dragMove), .consume)
        XCTAssertEqual(scrollView.contentView.bounds.origin.x, 60)
        XCTAssertEqual(cursorStates, [true])
        XCTAssertEqual(controller.handleEvent(dragUp), .cancelLeftMouseUp(windowNumber: window.windowNumber))
        XCTAssertEqual(cursorStates, [true, false])

        // 3. 胶囊栏外（下方服务列表区 y=40）拖动：完全透传不影响胶囊栏
        let outsideDown = try makeMouseEvent(.leftMouseDown, x: 180, y: 40)
        let outsideDrag = try makeMouseEvent(.leftMouseDragged, x: 100, y: 40)
        XCTAssertEqual(controller.handleEvent(outsideDown), .passThrough)
        XCTAssertEqual(controller.handleEvent(outsideDrag), .passThrough)
        XCTAssertEqual(scrollView.contentView.bounds.origin.x, 60)

        // 4. 胶囊栏内纯垂直鼠标滚轮映射为横滚；栏外滚轮放行；带水平位移的触控板事件放行
        XCTAssertTrue(
            controller.handleScrollWheel(
                at: NSPoint(x: 150, y: 140),
                scrollingDeltaX: 0,
                scrollingDeltaY: -3,
                hasPreciseScrollingDeltas: false
            )
        )
        XCTAssertEqual(scrollView.contentView.bounds.origin.x, 96)

        XCTAssertFalse(
            controller.handleScrollWheel(
                at: NSPoint(x: 150, y: 40),
                scrollingDeltaX: 0,
                scrollingDeltaY: -3,
                hasPreciseScrollingDeltas: false
            )
        )
        XCTAssertEqual(scrollView.contentView.bounds.origin.x, 96)

        XCTAssertFalse(
            controller.handleScrollWheel(
                at: NSPoint(x: 150, y: 140),
                scrollingDeltaX: -20,
                scrollingDeltaY: 0,
                hasPreciseScrollingDeltas: true
            )
        )
        XCTAssertEqual(scrollView.contentView.bounds.origin.x, 96)

        // 5. 拖动中途卸载（如 Popover 关闭）：必须成对移除监听并恢复光标
        let midDragDown = try makeMouseEvent(.leftMouseDown, x: 200, y: 140)
        let midDragMove = try makeMouseEvent(.leftMouseDragged, x: 170, y: 140)
        XCTAssertEqual(controller.handleEvent(midDragDown), .passThrough)
        XCTAssertEqual(controller.handleEvent(midDragMove), .consume)
        XCTAssertEqual(cursorStates.last, true)

        controller.detach()
        XCTAssertFalse(controller.hasActiveMonitor)
        XCTAssertTrue(activeTokens.isEmpty, "关闭或卸载后不得残留本地事件监听")
        XCTAssertEqual(cursorStates.last, false, "拖动中途卸载必须恢复光标")
    }

    @MainActor
    func testMountedStatusBarPopoverMountsHorizontalBridgeWithoutHorizontalScroller() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, coordinator, _, _, delegate) = try makeFixture(in: directory)
        var lastWorkspace: Workspace?
        for index in 1 ... 9 {
            lastWorkspace = try XCTUnwrap(model.createWorkspace(name: "工作区\(index)"))
        }
        let targetWorkspace = try XCTUnwrap(lastWorkspace)

        _ = NSApplication.shared
        let rootView = StatusBarPopoverView(
            panelModel: delegate.statusBarPanelModel,
            projectsModel: model,
            runCoordinator: coordinator
        )
        let hostingController = NSHostingController(rootView: rootView)
        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 200, y: 400, width: 80, height: 40),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        anchorWindow.isReleasedWhenClosed = false
        let anchorView = NSView(frame: NSRect(x: 10, y: 10, width: 30, height: 22))
        anchorWindow.contentView?.addSubview(anchorView)
        anchorWindow.orderFront(nil)
        defer { anchorWindow.close() }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = hostingController
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        func findBridgeView(in view: NSView) -> StatusBarHorizontalScrollBridge.BridgeNSView? {
            if let bridge = view as? StatusBarHorizontalScrollBridge.BridgeNSView {
                return bridge
            }
            for subview in view.subviews {
                if let match = findBridgeView(in: subview) {
                    return match
                }
            }
            return nil
        }

        let bridgeView = try XCTUnwrap(
            findBridgeView(in: hostingController.view),
            "StatusBarPopoverView 顶部胶囊栏必须挂载 StatusBarHorizontalScrollBridge"
        )
        let scrollView = try XCTUnwrap(
            bridgeView.enclosingScrollView,
            "横向滚动桥接视图必须位于胶囊栏 NSScrollView 内以便 O(1) 精准绑定"
        )
        XCTAssertFalse(scrollView.hasHorizontalScroller, "DEC-001: 顶部胶囊栏不得显示原生水平滚动条")
        XCTAssertGreaterThan(
            scrollView.documentView?.frame.width ?? 0,
            scrollView.contentView.bounds.width,
            "多工作区场景下文档宽度应超出 396pt 可视宽度"
        )

        // 切换到最右侧工作区：自动滚入视野（DEC-003）
        delegate.statusBarPanelModel.selectScope(.workspace(targetWorkspace.id))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertGreaterThan(
            scrollView.contentView.bounds.origin.x,
            0,
            "切换至右侧工作区胶囊时应自动向右滚入视野"
        )

        popover.close()
        popover.contentViewController = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNil(bridgeView.window, "Popover 关闭卸载后桥接视图必须脱离窗口并清理监听")

        // 重新打开 Popover：保留右侧选中工作区时也应自动滚入视野（DEC-003）
        let reopenedHost = NSHostingController(
            rootView: StatusBarPopoverView(
                panelModel: delegate.statusBarPanelModel,
                projectsModel: model,
                runCoordinator: coordinator
            )
        )
        popover.contentViewController = reopenedHost
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let reopenedBridge = try XCTUnwrap(findBridgeView(in: reopenedHost.view))
        let reopenedScrollView = try XCTUnwrap(reopenedBridge.enclosingScrollView)
        XCTAssertGreaterThan(
            reopenedScrollView.contentView.bounds.origin.x,
            0,
            "重开 Popover 时若已选右侧工作区，应自动滚入视野"
        )
        popover.close()
        popover.contentViewController = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNil(reopenedBridge.window)
    }

    // MARK: - Task-BarClick-003: 消除 533ms 隐形关闭死区、延迟防重入偏移与异步监听代次竞态

    @MainActor
    func testRealPopoverRapidToggleCyclesRespondSynchronouslyWithoutDeadZone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler
        )

        var nextToken = 0
        var activeTokens: Set<Int> = []
        let monitorFactory = DevEnvAppDelegate.PopoverEventMonitorFactory(
            addGlobalMouseDown: { _ in
                nextToken += 1
                activeTokens.insert(nextToken)
                return nextToken
            },
            addLocalEscapeKeyDown: { _ in
                nextToken += 1
                activeTokens.insert(nextToken)
                return nextToken
            },
            removeMonitor: { token in
                if let id = token as? Int {
                    activeTokens.remove(id)
                }
            }
        )
        let delegate = DevEnvAppDelegate(
            projectsModel: model,
            runCoordinator: coordinator,
            popoverMonitorFactory: monitorFactory
        )

        XCTAssertEqual(delegate.statusPopover.behavior, .transient)
        XCTAssertFalse(
            delegate.statusPopover.animates,
            "Task-BarClick-003: 必须禁用 Popover 淡出动画，避免 macOS 26/27 下 ~533ms 隐形 isShown==true 死区"
        )

        _ = NSApplication.shared
        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 240, y: 420, width: 80, height: 40),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        anchorWindow.isReleasedWhenClosed = false
        let anchorButton = NSStatusBarButton(frame: NSRect(x: 10, y: 10, width: 30, height: 22))
        anchorWindow.contentView?.addSubview(anchorButton)
        anchorWindow.orderFront(nil)
        defer {
            delegate.closeStatusPopover(forceImmediateTeardown: true)
            anchorWindow.close()
        }

        // 连续开 → 关 → 开循环，分别模拟 50ms / 150ms / 300ms 快速重开，均必须同步切换且 0 漏击
        let reopenIntervals: [TimeInterval] = [0.05, 0.15, 0.30]
        var eventNumber = 100
        var clock = Date()
        for (cycleIndex, interval) in reopenIntervals.enumerated() {
            eventNumber += 1
            let openDecision = delegate.handleStatusItemAction(
                isSecondaryClick: false,
                eventNumber: eventNumber,
                now: clock,
                relativeTo: anchorButton
            )
            XCTAssertEqual(openDecision, .openPopover, "第 \(cycleIndex + 1) 轮打开应立即响应")
            XCTAssertTrue(delegate.statusPopover.isShown)
            XCTAssertTrue(delegate.isStatusPopoverPresented)
            XCTAssertTrue(delegate.isPopoverContentMounted)
            XCTAssertNotNil(delegate.statusPopover.contentViewController)
            XCTAssertEqual(activeTokens.count, 2)

            clock = clock.addingTimeInterval(0.05)
            eventNumber += 1
            let closeDecision = delegate.handleStatusItemAction(
                isSecondaryClick: false,
                eventNumber: eventNumber,
                now: clock,
                relativeTo: anchorButton
            )
            XCTAssertEqual(closeDecision, .closePopover, "第 \(cycleIndex + 1) 轮关闭应立即响应")
            XCTAssertFalse(delegate.statusPopover.isShown, "关闭后 isShown 必须同步立即变为 false，不得滞留 533ms")
            XCTAssertFalse(delegate.isStatusPopoverPresented)
            XCTAssertFalse(delegate.isPopoverContentMounted)
            XCTAssertNil(delegate.statusPopover.contentViewController)
            XCTAssertTrue(activeTokens.isEmpty)
            XCTAssertEqual(delegate.popoverCloseTeardownCount, cycleIndex + 1)

            // 等待真实间隔并推进逻辑时钟，验证下一轮立刻重开
            RunLoop.main.run(until: Date().addingTimeInterval(min(interval, 0.06)))
            clock = clock.addingTimeInterval(interval)
        }
    }

    @MainActor
    func testPopoverWillCloseAnchorsAutoDismissTimestampSoDelayedDidCloseDoesNotExtendDeadZone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, _, _, _, delegate) = try makeFixture(in: directory)
        let acc = try XCTUnwrap(model.upsertWorkspaceAccount(
            WorkspaceAccount(label: "管理员", username: "admin", password: "secret", isDefault: true),
            in: Workspace.defaultWorkspace.id
        ))

        delegate.statusPopover.contentViewController = NSViewController()
        delegate.installPopoverMonitorsForMountedPopover()
        delegate.statusBarPanelModel.toggleAccountsView()
        delegate.statusBarPanelModel.toggleRevealAccountPassword(acc.id)
        XCTAssertTrue(delegate.isStatusPopoverPresented)
        XCTAssertTrue(delegate.hasActivePopoverMonitors)
        XCTAssertFalse(delegate.statusBarPanelModel.revealedAccountIDs.isEmpty)

        // 1. t0 时刻 .transient 自动关闭触发 popoverWillClose：逻辑展示态、监听与明文密码必须立刻清理
        let t0 = Date()
        delegate.popoverWillClose(Notification(name: NSPopover.willCloseNotification, object: delegate.statusPopover))
        XCTAssertFalse(delegate.isStatusPopoverPresented)
        XCTAssertFalse(delegate.hasActivePopoverMonitors)
        XCTAssertTrue(delegate.statusBarPanelModel.revealedAccountIDs.isEmpty)

        // 2. 模拟 200ms 后才到达的延迟 popoverDidClose（复现 15:39:45.904 场景）
        RunLoop.main.run(until: Date().addingTimeInterval(0.20))
        delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: delegate.statusPopover))
        XCTAssertFalse(delegate.isPopoverContentMounted)
        XCTAssertNil(delegate.statusPopover.contentViewController)
        XCTAssertEqual(delegate.popoverCloseTeardownCount, 1)

        // 3. 在 popoverDidClose 后仅 40ms（距 popoverWillClose 已 240ms >= 150ms）点击状态栏图标：
        //    popoverDidClose 不得后移 lastPopoverAutoDismissTime，本次点击必须直接打开而非被 .ignoreReentry 吞掉
        let decision = delegate.handleStatusItemAction(
            isSecondaryClick: false,
            eventNumber: 501,
            now: t0.addingTimeInterval(0.24),
            relativeTo: nil
        )
        XCTAssertEqual(decision, .openPopover)
    }

    @MainActor
    func testStaleGlobalMouseDownCallbackFromPreviousPresentationCannotCloseReopenedPopover() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler
        )

        var nextToken = 0
        var activeTokens: Set<Int> = []
        var capturedHandlers: [@MainActor (Int?) -> Void] = []
        let monitorFactory = DevEnvAppDelegate.PopoverEventMonitorFactory(
            addGlobalMouseDown: { handler in
                nextToken += 1
                activeTokens.insert(nextToken)
                capturedHandlers.append(handler)
                return nextToken
            },
            addLocalEscapeKeyDown: { _ in
                nextToken += 1
                activeTokens.insert(nextToken)
                return nextToken
            },
            removeMonitor: { token in
                if let id = token as? Int {
                    activeTokens.remove(id)
                }
            }
        )
        let delegate = DevEnvAppDelegate(
            projectsModel: model,
            runCoordinator: coordinator,
            popoverMonitorFactory: monitorFactory
        )

        // 会话 1 打开并注册全局监听
        delegate.statusPopover.contentViewController = NSViewController()
        delegate.installPopoverMonitorsForMountedPopover()
        let session1Handler = try XCTUnwrap(capturedHandlers.last)
        XCTAssertTrue(delegate.isStatusPopoverPresented)

        // 会话 1 关闭后立即开启会话 2
        delegate.closeStatusPopover()
        XCTAssertFalse(delegate.isStatusPopoverPresented)
        XCTAssertEqual(delegate.popoverCloseTeardownCount, 1)

        delegate.statusPopover.contentViewController = NSViewController()
        delegate.installPopoverMonitorsForMountedPopover()
        let session2Handler = try XCTUnwrap(capturedHandlers.last)
        XCTAssertTrue(delegate.isStatusPopoverPresented)
        XCTAssertEqual(activeTokens.count, 2)

        // 会话 1 已入队主队列的旧异步闭包延迟执行：必须被代次校验拦截，绝不能误杀会话 2
        session1Handler(800)
        XCTAssertTrue(delegate.isStatusPopoverPresented)
        XCTAssertTrue(delegate.isPopoverContentMounted)
        XCTAssertNotNil(delegate.statusPopover.contentViewController)
        XCTAssertEqual(activeTokens.count, 2)
        XCTAssertEqual(delegate.popoverCloseTeardownCount, 1)

        // 会话 2 自己的外部点击监听正常工作
        session2Handler(801)
        XCTAssertFalse(delegate.isStatusPopoverPresented)
        XCTAssertFalse(delegate.isPopoverContentMounted)
        XCTAssertNil(delegate.statusPopover.contentViewController)
        XCTAssertTrue(activeTokens.isEmpty)
        XCTAssertEqual(delegate.popoverCloseTeardownCount, 2)
    }

    @MainActor
    func testInactiveExternalClickBeforeStatusButtonActionPreventsSameClickReopenAndAllowsNextClick() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler
        )

        var capturedGlobalHandler: (@MainActor (Int?) -> Void)?
        let monitorFactory = DevEnvAppDelegate.PopoverEventMonitorFactory(
            addGlobalMouseDown: { handler in
                capturedGlobalHandler = handler
                return 1
            },
            addLocalEscapeKeyDown: { _ in 2 },
            removeMonitor: { _ in }
        )
        let delegate = DevEnvAppDelegate(
            projectsModel: model,
            runCoordinator: coordinator,
            popoverMonitorFactory: monitorFactory
        )

        delegate.statusPopover.contentViewController = NSViewController()
        delegate.installPopoverMonitorsForMountedPopover()
        XCTAssertTrue(delegate.isStatusPopoverPresented)

        // 非激活态下全局监听先于按钮 action 收到同一次点击（eventNumber = 900）并关闭 Popover
        let clickTime = Date()
        capturedGlobalHandler?(900)
        XCTAssertFalse(delegate.isStatusPopoverPresented)
        XCTAssertNil(delegate.statusPopover.contentViewController)

        // 10ms 后同一次点击的按钮 action 到达：必须识别为防重入而非立即重开
        let sameClickDecision = delegate.handleStatusItemAction(
            isSecondaryClick: false,
            eventNumber: 900,
            now: clickTime.addingTimeInterval(0.01),
            relativeTo: nil
        )
        XCTAssertEqual(sameClickDecision, .ignoreReentry)
        XCTAssertFalse(delegate.isPopoverContentMounted)

        // 随后用户发起下一次点击（eventNumber = 901，200ms 后）：必须立即打开
        let nextClickDecision = delegate.handleStatusItemAction(
            isSecondaryClick: false,
            eventNumber: 901,
            now: clickTime.addingTimeInterval(0.20),
            relativeTo: nil
        )
        XCTAssertEqual(nextClickDecision, .openPopover)
    }

    @MainActor
    func testRightClickContextMenuSynchronouslyClosesOpenPopoverAndLeavesLeftClickUnblocked() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler
        )

        var nextToken = 0
        var activeTokens: Set<Int> = []
        let monitorFactory = DevEnvAppDelegate.PopoverEventMonitorFactory(
            addGlobalMouseDown: { _ in
                nextToken += 1
                activeTokens.insert(nextToken)
                return nextToken
            },
            addLocalEscapeKeyDown: { _ in
                nextToken += 1
                activeTokens.insert(nextToken)
                return nextToken
            },
            removeMonitor: { token in
                if let id = token as? Int {
                    activeTokens.remove(id)
                }
            }
        )
        let delegate = DevEnvAppDelegate(
            projectsModel: model,
            runCoordinator: coordinator,
            popoverMonitorFactory: monitorFactory
        )

        _ = NSApplication.shared
        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 240, y: 420, width: 80, height: 40),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        anchorWindow.isReleasedWhenClosed = false
        let anchorButton = NSStatusBarButton(frame: NSRect(x: 10, y: 10, width: 30, height: 22))
        anchorWindow.contentView?.addSubview(anchorButton)
        anchorWindow.orderFront(nil)
        defer {
            delegate.closeStatusPopover(forceImmediateTeardown: true)
            anchorWindow.close()
        }

        // 先左键展开真实 Popover
        let now = Date()
        XCTAssertEqual(
            delegate.handleStatusItemAction(isSecondaryClick: false, eventNumber: 300, now: now, relativeTo: anchorButton),
            .openPopover
        )
        XCTAssertTrue(delegate.statusPopover.isShown)
        XCTAssertEqual(activeTokens.count, 2)

        // 右键切换原生菜单（headless 路径避免阻塞事件循环）：必须同步卸载 Popover、清理监听并懒构建菜单
        XCTAssertEqual(
            delegate.handleStatusItemAction(
                isSecondaryClick: true,
                eventNumber: 301,
                now: now.addingTimeInterval(0.05),
                relativeTo: nil
            ),
            .showContextMenu
        )
        XCTAssertFalse(delegate.statusPopover.isShown)
        XCTAssertFalse(delegate.isStatusPopoverPresented)
        XCTAssertFalse(delegate.isPopoverContentMounted)
        XCTAssertNil(delegate.statusPopover.contentViewController)
        XCTAssertTrue(activeTokens.isEmpty)
        XCTAssertEqual(delegate.statusMenuRebuildCount, 1)

        // 菜单收起后立刻左键点击：必须立即重新展开 Popover，不被残留状态阻塞
        delegate.menuDidClose(delegate.statusMenu)
        XCTAssertNil(delegate.statusItem?.menu)
        XCTAssertEqual(
            delegate.handleStatusItemAction(
                isSecondaryClick: false,
                eventNumber: 302,
                now: now.addingTimeInterval(0.08),
                relativeTo: anchorButton
            ),
            .openPopover
        )
        XCTAssertTrue(delegate.statusPopover.isShown)
        XCTAssertTrue(delegate.isStatusPopoverPresented)
    }

    // MARK: - Task-BarFullScreen-004: 外部全屏 Space 弹出、Space 切换收起、最小化不误激活与未弹出回滚

    @MainActor
    func testPopoverWillShowAppliesFullScreenAuxiliaryAndTransientWithoutMoveToActiveSpace() throws {
        // 1. 纯策略：补齐 .fullScreenAuxiliary 与 .transient、保留既有位、强制剔除 .moveToActiveSpace
        let normalized = StatusBarClickActionPolicy.normalizedPopoverWindowCollectionBehavior([
            .ignoresCycle,
            .moveToActiveSpace,
        ])
        XCTAssertTrue(normalized.contains(.fullScreenAuxiliary))
        XCTAssertTrue(normalized.contains(.transient))
        XCTAssertTrue(normalized.contains(.ignoresCycle))
        XCTAssertFalse(normalized.contains(.moveToActiveSpace))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (_, _, _, _, delegate) = try makeFixture(in: directory)

        // 2. 直接触发 popoverWillShow：应规范化挂载窗口的 collectionBehavior
        let probeWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 200, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        probeWindow.isReleasedWhenClosed = false
        probeWindow.collectionBehavior = [.ignoresCycle, .moveToActiveSpace]
        let probeVC = NSViewController()
        let probeView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        probeVC.view = probeView
        probeWindow.contentView?.addSubview(probeView)
        delegate.statusPopover.contentViewController = probeVC
        delegate.popoverWillShow(Notification(name: NSPopover.willShowNotification, object: delegate.statusPopover))
        XCTAssertTrue(probeWindow.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(probeWindow.collectionBehavior.contains(.transient))
        XCTAssertTrue(probeWindow.collectionBehavior.contains(.ignoresCycle))
        XCTAssertFalse(probeWindow.collectionBehavior.contains(.moveToActiveSpace))
        delegate.statusPopover.contentViewController = nil
        probeWindow.close()

        // 3. 真实 NSPopover 弹出：实际 _NSPopoverWindow 必须带 .fullScreenAuxiliary + .transient 且绝不含 .moveToActiveSpace
        _ = NSApplication.shared
        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 240, y: 420, width: 80, height: 40),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        anchorWindow.isReleasedWhenClosed = false
        let anchorButton = NSStatusBarButton(frame: NSRect(x: 10, y: 10, width: 30, height: 22))
        anchorWindow.contentView?.addSubview(anchorButton)
        anchorWindow.orderFront(nil)
        defer {
            delegate.closeStatusPopover(forceImmediateTeardown: true)
            anchorWindow.close()
        }

        delegate.openStatusPopover(relativeTo: anchorButton)
        XCTAssertTrue(delegate.statusPopover.isShown)
        let popoverWindow = try XCTUnwrap(delegate.statusPopover.contentViewController?.view.window)
        XCTAssertTrue(
            popoverWindow.collectionBehavior.contains(.fullScreenAuxiliary),
            "Task-BarFullScreen-004: _NSPopoverWindow 必须包含 .fullScreenAuxiliary 以在外部原生全屏 Space 上可见"
        )
        XCTAssertTrue(
            popoverWindow.collectionBehavior.contains(.transient),
            "Task-BarFullScreen-004: _NSPopoverWindow 应包含 .transient"
        )
        XCTAssertFalse(
            popoverWindow.collectionBehavior.contains(.moveToActiveSpace),
            "Task-BarFullScreen-004: 严禁加入 .moveToActiveSpace，避免 macOS 26/27 下 _NSPopoverWindow 不可见"
        )
    }

    @MainActor
    func testActiveSpaceDidChangeObserverIsPairedAndClosesMountedPopoverWithSensitiveCleanup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let account = try XCTUnwrap(model.upsertWorkspaceAccount(
            WorkspaceAccount(label: "管理员", username: "admin", password: "secret", isDefault: true),
            in: Workspace.defaultWorkspace.id
        ))
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler
        )

        var nextMonitorToken = 0
        var activeMonitorTokens: Set<Int> = []
        var activeWorkspaceTokens: [ObjectIdentifier] = []
        var capturedSpaceHandlers: [@MainActor () -> Void] = []

        let monitorFactory = DevEnvAppDelegate.PopoverEventMonitorFactory(
            addGlobalMouseDown: { _ in
                nextMonitorToken += 1
                activeMonitorTokens.insert(nextMonitorToken)
                return nextMonitorToken
            },
            addLocalEscapeKeyDown: { _ in
                nextMonitorToken += 1
                activeMonitorTokens.insert(nextMonitorToken)
                return nextMonitorToken
            },
            removeMonitor: { token in
                if let id = token as? Int {
                    activeMonitorTokens.remove(id)
                }
            },
            addActiveSpaceDidChange: { handler in
                let token = NSObject()
                activeWorkspaceTokens.append(ObjectIdentifier(token))
                capturedSpaceHandlers.append(handler)
                return token
            },
            removeWorkspaceObserver: { observer in
                activeWorkspaceTokens.removeAll { $0 == ObjectIdentifier(observer) }
            }
        )

        let delegate = DevEnvAppDelegate(
            projectsModel: model,
            runCoordinator: coordinator,
            popoverMonitorFactory: monitorFactory
        )

        // 会话 1 挂载并安装监听（含 activeSpaceDidChange）
        delegate.statusPopover.contentViewController = NSViewController()
        delegate.installPopoverMonitorsForMountedPopover()
        let session1SpaceHandler = try XCTUnwrap(capturedSpaceHandlers.last)
        XCTAssertTrue(delegate.hasActivePopoverMonitors)
        XCTAssertEqual(activeMonitorTokens.count, 2)
        XCTAssertEqual(activeWorkspaceTokens.count, 1)

        // 关闭会话 1 后立刻重新挂载会话 2 并展开明文密码
        delegate.closeStatusPopover()
        XCTAssertFalse(delegate.hasActivePopoverMonitors)
        XCTAssertTrue(activeMonitorTokens.isEmpty)
        XCTAssertTrue(activeWorkspaceTokens.isEmpty)

        delegate.statusPopover.contentViewController = NSViewController()
        delegate.installPopoverMonitorsForMountedPopover()
        let session2SpaceHandler = try XCTUnwrap(capturedSpaceHandlers.last)
        delegate.statusBarPanelModel.toggleAccountsView()
        delegate.statusBarPanelModel.toggleRevealAccountPassword(account.id)
        XCTAssertTrue(delegate.isStatusPopoverPresented)
        XCTAssertEqual(activeMonitorTokens.count, 2)
        XCTAssertEqual(activeWorkspaceTokens.count, 1)
        XCTAssertFalse(delegate.statusBarPanelModel.revealedAccountIDs.isEmpty)

        // 会话 1 的旧 Space 切换回调不得误关会话 2（代次隔离）
        session1SpaceHandler()
        XCTAssertTrue(delegate.isStatusPopoverPresented)
        XCTAssertEqual(activeWorkspaceTokens.count, 1)
        XCTAssertFalse(delegate.statusBarPanelModel.revealedAccountIDs.isEmpty)

        // 会话 2 收到 activeSpaceDidChangeNotification：必须立刻关闭卸载、清理所有监听并清空敏感明文态
        session2SpaceHandler()
        XCTAssertFalse(delegate.isStatusPopoverPresented)
        XCTAssertFalse(delegate.isPopoverContentMounted)
        XCTAssertNil(delegate.statusPopover.contentViewController)
        XCTAssertFalse(delegate.hasActivePopoverMonitors)
        XCTAssertTrue(activeMonitorTokens.isEmpty)
        XCTAssertTrue(activeWorkspaceTokens.isEmpty)
        XCTAssertFalse(delegate.statusBarPanelModel.isShowingAccounts)
        XCTAssertTrue(delegate.statusBarPanelModel.revealedAccountIDs.isEmpty)
        XCTAssertEqual(delegate.popoverCloseTeardownCount, 2)
    }

    func testShouldActivateApplicationForPopoverSkipsActivationForVisibleOrMiniaturizedMainWindow() {
        XCTAssertTrue(
            StatusBarClickActionPolicy.shouldActivateApplicationForPopover(
                hasVisibleMainWindow: false,
                hasMiniaturizedMainWindow: false
            ),
            "无可见且无最小化主窗（.accessory 常驻态）时应激活应用赋予键盘焦点"
        )
        XCTAssertFalse(
            StatusBarClickActionPolicy.shouldActivateApplicationForPopover(
                hasVisibleMainWindow: true,
                hasMiniaturizedMainWindow: false
            ),
            "主窗可见时不得激活应用"
        )
        XCTAssertFalse(
            StatusBarClickActionPolicy.shouldActivateApplicationForPopover(
                hasVisibleMainWindow: false,
                hasMiniaturizedMainWindow: true
            ),
            "主窗最小化时仍处于 .regular 策略，不得激活应用以免全屏 Space 异常切换"
        )
        XCTAssertFalse(
            StatusBarClickActionPolicy.shouldActivateApplicationForPopover(
                hasVisibleMainWindow: true,
                hasMiniaturizedMainWindow: true
            )
        )
    }

    @MainActor
    func testOpenStatusPopoverRollsBackContentAndMonitorsWhenPopoverFailsToShow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler
        )

        var nextMonitorToken = 0
        var activeMonitorTokens: Set<Int> = []
        var activeWorkspaceTokens: [ObjectIdentifier] = []

        let monitorFactory = DevEnvAppDelegate.PopoverEventMonitorFactory(
            addGlobalMouseDown: { _ in
                nextMonitorToken += 1
                activeMonitorTokens.insert(nextMonitorToken)
                return nextMonitorToken
            },
            addLocalEscapeKeyDown: { _ in
                nextMonitorToken += 1
                activeMonitorTokens.insert(nextMonitorToken)
                return nextMonitorToken
            },
            removeMonitor: { token in
                if let id = token as? Int {
                    activeMonitorTokens.remove(id)
                }
            },
            addActiveSpaceDidChange: { _ in
                let token = NSObject()
                activeWorkspaceTokens.append(ObjectIdentifier(token))
                return token
            },
            removeWorkspaceObserver: { observer in
                activeWorkspaceTokens.removeAll { $0 == ObjectIdentifier(observer) }
            }
        )
        let delegate = DevEnvAppDelegate(
            projectsModel: model,
            runCoordinator: coordinator,
            popoverMonitorFactory: monitorFactory
        )

        // 模拟全屏菜单栏折叠态（anchorWindow 高度为 0），NSPopover.show 静默未弹出时必须立即回滚卸载
        _ = NSApplication.shared
        let collapsedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 32, height: 0),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        collapsedWindow.isReleasedWhenClosed = false
        let collapsedButton = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 32, height: 22))
        collapsedWindow.contentView?.addSubview(collapsedButton)
        defer { collapsedWindow.close() }

        delegate.openStatusPopover(relativeTo: collapsedButton)
        XCTAssertFalse(delegate.statusPopover.isShown)
        XCTAssertFalse(delegate.isStatusPopoverPresented)
        XCTAssertFalse(delegate.isPopoverContentMounted)
        XCTAssertNil(delegate.statusPopover.contentViewController)
        XCTAssertFalse(delegate.hasActivePopoverMonitors)
        XCTAssertTrue(activeMonitorTokens.isEmpty)
        XCTAssertTrue(activeWorkspaceTokens.isEmpty)
        XCTAssertEqual(delegate.popoverCloseTeardownCount, 1)
    }

    // MARK: - Task-BarRightClick-006: 外部全屏 Space 下右键菜单宿主面板纳管与成对清理

    func testStatusContextMenuPolicyCollectionBehaviorFrameOriginAndWindowSelection() {
        // 1. 宿主面板集合行为：补齐 .fullScreenAuxiliary / .transient / .ignoresCycle 且强剔 .moveToActiveSpace
        let hostBehavior = StatusBarClickActionPolicy.normalizedContextMenuHostPanelCollectionBehavior([
            .moveToActiveSpace,
        ])
        XCTAssertTrue(hostBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(hostBehavior.contains(.transient))
        XCTAssertTrue(hostBehavior.contains(.ignoresCycle))
        XCTAssertFalse(hostBehavior.contains(.moveToActiveSpace))

        // 2. 顶层菜单窗口集合行为：保留 .canJoinAllSpaces/.stationary/.ignoresCycle、补 .fullScreenAuxiliary、剔 .moveToActiveSpace
        let menuBehavior = StatusBarClickActionPolicy.normalizedContextMenuWindowCollectionBehavior([
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .moveToActiveSpace,
        ])
        XCTAssertTrue(menuBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(menuBehavior.contains(.stationary))
        XCTAssertTrue(menuBehavior.contains(.ignoresCycle))
        XCTAssertTrue(menuBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(menuBehavior.contains(.moveToActiveSpace))

        // 3. 折叠态拦截与弹出锚点偏移
        XCTAssertFalse(StatusBarClickActionPolicy.canPresentContextMenu(anchorWindowFrame: nil))
        XCTAssertFalse(StatusBarClickActionPolicy.canPresentContextMenu(anchorWindowFrame: NSRect(x: 0, y: 0, width: 40, height: 0)))
        XCTAssertTrue(StatusBarClickActionPolicy.canPresentContextMenu(anchorWindowFrame: NSRect(x: 2400, y: 1050, width: 40, height: 30)))

        XCTAssertEqual(
            StatusBarClickActionPolicy.contextMenuPopUpOrigin(buttonBounds: NSRect(x: 0, y: 0, width: 32, height: 22), isFlipped: true),
            NSPoint(x: 0, y: 26)
        )
        XCTAssertEqual(
            StatusBarClickActionPolicy.contextMenuPopUpOrigin(buttonBounds: NSRect(x: 0, y: 0, width: 32, height: 22), isFlipped: false),
            NSPoint(x: 0, y: -4)
        )

        // 4. 宿主面板坐标落在目标屏幕内（支持副屏 X 偏移与无交集兜底）
        let secondaryScreen = NSRect(x: 1512, y: 0, width: 1920, height: 1080)
        let intersected = StatusBarClickActionPolicy.contextMenuHostPanelFrame(
            anchorWindowFrame: NSRect(x: 2500, y: 1050, width: 48, height: 30),
            screenFrame: secondaryScreen,
            mouseLocation: NSPoint(x: 2520, y: 1065)
        )
        XCTAssertEqual(intersected, NSRect(x: 2524, y: 1048, width: 1, height: 1))

        let fallback = StatusBarClickActionPolicy.contextMenuHostPanelFrame(
            anchorWindowFrame: NSRect(x: 0, y: -33, width: 48, height: 33),
            screenFrame: secondaryScreen,
            mouseLocation: NSPoint(x: 2600, y: 1060)
        )
        XCTAssertEqual(fallback, NSRect(x: 2600, y: 1044, width: 1, height: 1))

        // 5. 纯公开特征筛选顶层菜单窗口：优先新建顶层无标题非面板窗，忽略宿主/按钮/主窗/NSPanel/子窗口与残留旧窗
        let descriptors: [StatusBarMenuWindowDescriptor] = [
            // 0: 宿主面板
            StatusBarMenuWindowDescriptor(isNewlyCreated: false, isHostPanel: true, isAnchorButtonWindow: false, hasParent: false, isPanel: true, isTitled: false, collectionBehavior: [.fullScreenAuxiliary, .transient, .ignoresCycle]),
            // 1: 状态栏按钮窗
            StatusBarMenuWindowDescriptor(isNewlyCreated: false, isHostPanel: false, isAnchorButtonWindow: true, hasParent: false, isPanel: false, isTitled: false, collectionBehavior: [.fullScreenAuxiliary]),
            // 2: 主窗
            StatusBarMenuWindowDescriptor(isNewlyCreated: false, isHostPanel: false, isAnchorButtonWindow: false, hasParent: false, isPanel: false, isTitled: true, collectionBehavior: []),
            // 3: 上一轮未释放的旧顶层菜单窗
            StatusBarMenuWindowDescriptor(isNewlyCreated: false, isHostPanel: false, isAnchorButtonWindow: false, hasParent: false, isPanel: false, isTitled: false, collectionBehavior: [.canJoinAllSpaces, .stationary, .ignoresCycle]),
            // 4: 新创建的子窗口（如 _NSGlassEffectWindow，hasParent = true）
            StatusBarMenuWindowDescriptor(isNewlyCreated: true, isHostPanel: false, isAnchorButtonWindow: false, hasParent: true, isPanel: false, isTitled: false, collectionBehavior: [.ignoresCycle]),
            // 5: 新创建的顶层原生菜单窗（命中目标）
            StatusBarMenuWindowDescriptor(isNewlyCreated: true, isHostPanel: false, isAnchorButtonWindow: false, hasParent: false, isPanel: false, isTitled: false, collectionBehavior: [.canJoinAllSpaces, .stationary, .ignoresCycle]),
        ]
        XCTAssertEqual(StatusBarClickActionPolicy.selectTopLevelContextMenuWindowIndex(from: descriptors), 5)

        // 6. 若系统复用了缓存顶层菜单窗（无 isNewlyCreated），回退匹配 canJoinAllSpaces + ignoresCycle 顶层无标题非面板窗
        let reusedDescriptors = Array(descriptors.prefix(4))
        XCTAssertEqual(StatusBarClickActionPolicy.selectTopLevelContextMenuWindowIndex(from: reusedDescriptors), 3)
    }

    @MainActor
    func testContextMenuCollapsedAnchorSkipsPresentationWithoutLeakingHostPanelOrHighlight() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler
        )

        var activeWorkspaceTokens: [ObjectIdentifier] = []
        let monitorFactory = DevEnvAppDelegate.PopoverEventMonitorFactory(
            addGlobalMouseDown: { _ in 1 },
            addLocalEscapeKeyDown: { _ in 2 },
            removeMonitor: { _ in },
            addActiveSpaceDidChange: { _ in
                let token = NSObject()
                activeWorkspaceTokens.append(ObjectIdentifier(token))
                return token
            },
            removeWorkspaceObserver: { observer in
                activeWorkspaceTokens.removeAll { $0 == ObjectIdentifier(observer) }
            }
        )
        let delegate = DevEnvAppDelegate(
            projectsModel: model,
            runCoordinator: coordinator,
            popoverMonitorFactory: monitorFactory
        )

        // 先挂载 Popover，验证折叠态右键会同步卸载 Popover、重建菜单但拦截弹出且零资源泄漏
        delegate.statusPopover.contentViewController = NSViewController()
        delegate.installPopoverMonitorsForMountedPopover()
        XCTAssertTrue(delegate.isStatusPopoverPresented)

        _ = NSApplication.shared
        let collapsedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 32, height: 0),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        collapsedWindow.isReleasedWhenClosed = false
        let collapsedButton = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 32, height: 22))
        collapsedWindow.contentView?.addSubview(collapsedButton)
        defer { collapsedWindow.close() }

        let decision = delegate.handleStatusItemAction(
            isSecondaryClick: true,
            eventNumber: 610,
            now: Date(),
            relativeTo: collapsedButton
        )
        XCTAssertEqual(decision, .showContextMenu)
        XCTAssertFalse(delegate.isStatusPopoverPresented)
        XCTAssertNil(delegate.statusPopover.contentViewController)
        XCTAssertEqual(delegate.statusMenuRebuildCount, 1)
        XCTAssertNil(delegate.statusContextMenuHostPanel)
        XCTAssertFalse(delegate.hasActiveStatusContextMenuResources)
        XCTAssertTrue(activeWorkspaceTokens.isEmpty)
        XCTAssertNil(delegate.statusItem?.menu)
    }

    @MainActor
    func testContextMenuHostPanelAdoptsTopLevelWindowAndTearsDownCleanlyOnCloseAndSpaceChange() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let factory = StubEngineFactory()
        let scheduler = StubScheduler()
        let coordinator = ProjectRunCoordinator(
            projectsModel: model,
            makeEngine: factory.makeEngine,
            shellProvider: StubShellProvider(),
            scheduler: scheduler
        )

        var activeWorkspaceTokens: [ObjectIdentifier] = []
        var capturedSpaceHandlers: [@MainActor () -> Void] = []
        let monitorFactory = DevEnvAppDelegate.PopoverEventMonitorFactory(
            addGlobalMouseDown: { _ in 1 },
            addLocalEscapeKeyDown: { _ in 2 },
            removeMonitor: { _ in },
            addActiveSpaceDidChange: { handler in
                let token = NSObject()
                activeWorkspaceTokens.append(ObjectIdentifier(token))
                capturedSpaceHandlers.append(handler)
                return token
            },
            removeWorkspaceObserver: { observer in
                activeWorkspaceTokens.removeAll { $0 == ObjectIdentifier(observer) }
            }
        )
        let delegate = DevEnvAppDelegate(
            projectsModel: model,
            runCoordinator: coordinator,
            popoverMonitorFactory: monitorFactory
        )

        _ = NSApplication.shared
        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 240, y: 420, width: 80, height: 30),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        anchorWindow.isReleasedWhenClosed = false
        let anchorButton = NSStatusBarButton(frame: NSRect(x: 10, y: 4, width: 32, height: 22))
        anchorWindow.contentView?.addSubview(anchorButton)
        anchorWindow.orderFront(nil)

        let fakeMainWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 300, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        fakeMainWindow.isReleasedWhenClosed = false

        let simulatedTopMenuWindow = NSWindow(
            contentRect: NSRect(x: 240, y: 300, width: 228, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        simulatedTopMenuWindow.isReleasedWhenClosed = false
        simulatedTopMenuWindow.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let simulatedGlassChildWindow = NSWindow(
            contentRect: NSRect(x: 200, y: 260, width: 308, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        simulatedGlassChildWindow.isReleasedWhenClosed = false
        simulatedGlassChildWindow.collectionBehavior = [.ignoresCycle]
        simulatedTopMenuWindow.addChildWindow(simulatedGlassChildWindow, ordered: .below)

        defer {
            delegate.closeStatusPopover(forceImmediateTeardown: true)
            delegate.tearDownStatusContextMenuPresentation()
            simulatedTopMenuWindow.removeChildWindow(simulatedGlassChildWindow)
            simulatedGlassChildWindow.close()
            simulatedTopMenuWindow.close()
            fakeMainWindow.close()
            anchorWindow.close()
        }

        // 1. 准备宿主面板：必须为透明非激活 NSPanel + [.fullScreenAuxiliary, .transient, .ignoresCycle]（禁 .moveToActiveSpace）
        delegate.prepareStatusContextMenuHost(for: anchorButton)
        let hostPanel = try XCTUnwrap(delegate.statusContextMenuHostPanel)
        XCTAssertTrue(hostPanel.styleMask.contains(.borderless))
        XCTAssertTrue(hostPanel.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(hostPanel.level, .popUpMenu)
        XCTAssertTrue(hostPanel.ignoresMouseEvents)
        XCTAssertFalse(hostPanel.isOpaque)
        XCTAssertFalse(hostPanel.hasShadow)
        XCTAssertTrue(hostPanel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(hostPanel.collectionBehavior.contains(.transient))
        XCTAssertTrue(hostPanel.collectionBehavior.contains(.ignoresCycle))
        XCTAssertFalse(hostPanel.collectionBehavior.contains(.moveToActiveSpace))
        XCTAssertEqual(activeWorkspaceTokens.count, 1)

        // 2. 模拟 menuWillOpen 纳管：传入主窗、按钮窗、宿主面板、子 Glass 窗与顶层菜单窗，必须精准纳管顶层菜单窗
        let adopted = delegate.adoptStatusContextMenuWindowIfNeeded(
            in: [fakeMainWindow, anchorWindow, hostPanel, simulatedGlassChildWindow, simulatedTopMenuWindow]
        )
        XCTAssertTrue(adopted === simulatedTopMenuWindow)
        XCTAssertTrue(simulatedTopMenuWindow.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(simulatedTopMenuWindow.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(simulatedTopMenuWindow.collectionBehavior.contains(.moveToActiveSpace))
        XCTAssertTrue(hostPanel.childWindows?.contains(where: { $0 === simulatedTopMenuWindow }) == true)

        // 3. menuDidClose 成对解绑 childWindow、释放宿主面板、移除 Space 监听并保持 statusItem.menu == nil
        delegate.menuDidClose(delegate.statusMenu)
        XCTAssertFalse(hostPanel.childWindows?.contains(where: { $0 === simulatedTopMenuWindow }) == true)
        XCTAssertNil(delegate.statusContextMenuHostPanel)
        XCTAssertFalse(delegate.hasActiveStatusContextMenuResources)
        XCTAssertTrue(activeWorkspaceTokens.isEmpty)
        XCTAssertNil(delegate.statusItem?.menu)

        // 4. 菜单打开期间发生 Space 切换：必须立即清理宿主面板与 Space 监听
        delegate.prepareStatusContextMenuHost(for: anchorButton)
        XCTAssertNotNil(delegate.statusContextMenuHostPanel)
        XCTAssertEqual(activeWorkspaceTokens.count, 1)
        let spaceHandler = try XCTUnwrap(capturedSpaceHandlers.last)
        spaceHandler()
        XCTAssertNil(delegate.statusContextMenuHostPanel)
        XCTAssertFalse(delegate.hasActiveStatusContextMenuResources)
        XCTAssertTrue(activeWorkspaceTokens.isEmpty)

        // 5. 菜单收起后立刻左键点击：必须立即正常展开 Popover
        let reopenDecision = delegate.handleStatusItemAction(
            isSecondaryClick: false,
            eventNumber: 620,
            now: Date(),
            relativeTo: anchorButton
        )
        XCTAssertEqual(reopenDecision, .openPopover)
        XCTAssertTrue(delegate.statusPopover.isShown)
        XCTAssertTrue(delegate.isStatusPopoverPresented)
    }
}
