import AppKit
import Foundation
import XCTest
@testable import DevEnv

final class WorkspaceNavigationTests: XCTestCase {
    func testTerminalStageLayoutDefaultsToSingleAndPersistsPreference() throws {
        let suiteName = "TerminalStageLayoutTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(TerminalStageLayout.load(from: defaults), .single)

        TerminalStageLayout.grid.save(to: defaults)
        XCTAssertEqual(TerminalStageLayout.load(from: defaults), .grid)

        defaults.set("unsupported_future_mode", forKey: TerminalStageLayout.storageKey)
        XCTAssertEqual(TerminalStageLayout.load(from: defaults), .single)
    }

    func testAIControlBadgeStateCoversReadyAttentionAndDisabledStates() {
        XCTAssertEqual(
            AIControlBadgeState.evaluate(
                localControlEnabled: true,
                localControlListening: true,
                localControlError: nil,
                skillPrimaryState: .upToDate,
                skillHasAnyConflict: false,
                linkedAgentCount: 3
            ),
            .ready(summary: "Local Control 监听中 · 已同步 3 个 Agent，点击管理 AI 技能与控制面设置。")
        )

        let conflictState = AIControlBadgeState.evaluate(
            localControlEnabled: true,
            localControlListening: true,
            localControlError: nil,
            skillPrimaryState: .locallyModified,
            skillHasAnyConflict: true,
            linkedAgentCount: 2
        )
        XCTAssertEqual(conflictState.title, "SKILL 冲突")

        let errorState = AIControlBadgeState.evaluate(
            localControlEnabled: true,
            localControlListening: false,
            localControlError: "bind failed",
            skillPrimaryState: .upToDate,
            skillHasAnyConflict: false,
            linkedAgentCount: 0
        )
        XCTAssertEqual(errorState.title, "AI 异常")

        let disabledState = AIControlBadgeState.evaluate(
            localControlEnabled: false,
            localControlListening: false,
            localControlError: nil,
            skillPrimaryState: .upToDate,
            skillHasAnyConflict: false,
            linkedAgentCount: 0
        )
        XCTAssertEqual(disabledState.title, "AI 已停用")
    }

    func testWorkspaceTreeProjectionFiltersActiveAndSortsFailuresBeforeRunningBeforeInactive() {
        let wsA = Workspace(id: "ws-a", name: "巨航")
        let wsB = Workspace(id: "ws-b", name: "默认")
        let wsEmpty = Workspace(id: "ws-empty", name: "空工作区")

        let web = ProjectRunConfiguration(
            id: "cfg-web",
            projectID: nil,
            name: "Web Dev",
            command: "pnpm dev --port 5173",
            workingDirectory: "/tmp/web",
            workspaceID: wsA.id
        )
        let pay = ProjectRunConfiguration(
            id: "cfg-pay",
            projectID: nil,
            name: "Payment Sync",
            command: "cargo run",
            workingDirectory: "/tmp/pay",
            workspaceID: wsA.id
        )
        let admin = ProjectRunConfiguration(
            id: "cfg-admin",
            projectID: nil,
            name: "Admin Web",
            command: "pnpm dev --port 5174",
            workingDirectory: "/tmp/admin",
            workspaceID: wsA.id
        )
        let gateway = ProjectRunConfiguration(
            id: "cfg-gw",
            projectID: nil,
            name: "Local Gateway",
            command: "go run .",
            workingDirectory: "/tmp/gw",
            workspaceID: wsB.id
        )

        let states: [String: ProjectRunSessionState] = [
            web.id: .running,
            pay.id: .exited(1),
            admin.id: .inactive,
            gateway.id: .ready,
        ]
        let failures: Set<String> = [pay.id]
        let ports: [String: [Int]] = [web.id: [5173]]

        let activeSnapshot = WorkspaceTreeProjection.build(
            workspaces: [wsA, wsB, wsEmpty],
            configurations: [admin, web, pay, gateway],
            projectsByID: [:],
            stateForConfig: { states[$0] ?? .inactive },
            hasFailureForConfig: { failures.contains($0) },
            portsForConfig: { ports[$0] ?? [] },
            filter: .active,
            query: ""
        )

        XCTAssertEqual(activeSnapshot.activeTotalCount, 3)
        XCTAssertEqual(activeSnapshot.allTotalCount, 4)
        XCTAssertEqual(activeSnapshot.totalRunningCount, 1)
        XCTAssertEqual(activeSnapshot.totalReadyCount, 1)
        XCTAssertEqual(activeSnapshot.totalFailedCount, 1)
        // 空工作区在「活跃终端」筛选下不占用侧栏高度
        XCTAssertEqual(activeSnapshot.sections.map(\.workspace.id), [wsA.id, wsB.id])
        // 异常项置顶于运行中之前，未启动项被过滤
        XCTAssertEqual(activeSnapshot.sections[0].entries.map(\.id), [pay.id, web.id])
        XCTAssertEqual(activeSnapshot.sections[1].entries.map(\.id), [gateway.id])

        // 「全部」模式下无搜索词保留空工作区
        let allSnapshot = WorkspaceTreeProjection.build(
            workspaces: [wsA, wsB, wsEmpty],
            configurations: [admin, web, pay, gateway],
            projectsByID: [:],
            stateForConfig: { states[$0] ?? .inactive },
            hasFailureForConfig: { failures.contains($0) },
            portsForConfig: { ports[$0] ?? [] },
            filter: .all,
            query: ""
        )
        XCTAssertEqual(allSnapshot.sections.map(\.workspace.id), [wsA.id, wsB.id, wsEmpty.id])
        XCTAssertEqual(allSnapshot.sections[0].entries.map(\.id), [pay.id, web.id, admin.id])

        // 关键词按端口号精准命中跨工作区条目
        let portSearch = WorkspaceTreeProjection.build(
            workspaces: [wsA, wsB, wsEmpty],
            configurations: [admin, web, pay, gateway],
            projectsByID: [:],
            stateForConfig: { states[$0] ?? .inactive },
            hasFailureForConfig: { failures.contains($0) },
            portsForConfig: { ports[$0] ?? [] },
            filter: .all,
            query: "5173"
        )
        XCTAssertEqual(portSearch.sections.map(\.workspace.id), [wsA.id])
        XCTAssertEqual(portSearch.sections[0].entries.map(\.id), [web.id])
    }

    func testResolveFocusedConfigurationIDPrefersValidSelectionThenLiveSessionThenFallback() {
        let wsA = Workspace(id: "ws-a", name: "巨航")
        let wsB = Workspace(id: "ws-b", name: "默认")

        let idleA = ProjectRunConfiguration(
            id: "idle-a",
            projectID: nil,
            name: "Idle A",
            command: "echo a",
            workingDirectory: "/tmp",
            workspaceID: wsA.id
        )
        let liveB = ProjectRunConfiguration(
            id: "live-b",
            projectID: nil,
            name: "Live B",
            command: "echo b",
            workingDirectory: "/tmp",
            workspaceID: wsB.id
        )
        let liveA = ProjectRunConfiguration(
            id: "live-a",
            projectID: nil,
            name: "Live A",
            command: "echo c",
            workingDirectory: "/tmp",
            workspaceID: wsA.id
        )

        // 1. 已有合法选中项时原样保持
        XCTAssertEqual(
            WorkspaceTreeProjection.resolveFocusedConfigurationID(
                currentSelection: idleA.id,
                currentWorkspaceID: wsA.id,
                allConfigurations: [idleA, liveB, liveA],
                isLiveOrFailed: { $0 == liveA.id || $0 == liveB.id }
            ),
            idleA.id
        )

        // 2. 无选中项时优先取当前工作区内的活跃会话
        XCTAssertEqual(
            WorkspaceTreeProjection.resolveFocusedConfigurationID(
                currentSelection: nil,
                currentWorkspaceID: wsA.id,
                allConfigurations: [idleA, liveB, liveA],
                isLiveOrFailed: { $0 == liveA.id || $0 == liveB.id }
            ),
            liveA.id
        )

        // 3. 当前工作区无活跃会话时回退跨工作区活跃会话
        XCTAssertEqual(
            WorkspaceTreeProjection.resolveFocusedConfigurationID(
                currentSelection: "deleted-id",
                currentWorkspaceID: wsA.id,
                allConfigurations: [idleA, liveB],
                isLiveOrFailed: { $0 == liveB.id }
            ),
            liveB.id
        )

        // 4. 全局无活跃会话时回退当前工作区首个配置
        XCTAssertEqual(
            WorkspaceTreeProjection.resolveFocusedConfigurationID(
                currentSelection: nil,
                currentWorkspaceID: wsA.id,
                allConfigurations: [liveB, idleA],
                isLiveOrFailed: { _ in false }
            ),
            idleA.id
        )
    }

    func testMainRouteWorkspaceScopeClassification() {
        XCTAssertFalse(MainRoute.terminalStage.isWorkspaceScoped)
        XCTAssertTrue(MainRoute.configurations.isWorkspaceScoped)
        XCTAssertTrue(MainRoute.projects.isWorkspaceScoped)
        XCTAssertTrue(MainRoute.accounts.isWorkspaceScoped)
        XCTAssertFalse(MainRoute.activeRuns.isWorkspaceScoped)
        XCTAssertFalse(MainRoute.portOccupancy.isWorkspaceScoped)
        XCTAssertFalse(MainRoute.settings.isWorkspaceScoped)
    }

    func testWindowChromeLayoutReservesTrafficLightsClearanceOnlyWhenCollapsedAndNotFullScreen() {
        // 侧栏折叠且非全屏时必须预留交通灯安全边距
        XCTAssertEqual(
            WindowChromeLayout.topBarLeadingPadding(isDetailOnly: true, isFullScreen: false, baseLeading: 14),
            WindowChromeLayout.trafficLightsClearance
        )
        XCTAssertEqual(
            WindowChromeLayout.topBarLeadingPadding(isDetailOnly: true, isFullScreen: false, baseLeading: 24),
            WindowChromeLayout.trafficLightsClearance
        )
        // 原生全屏时取消多余交通灯留白
        XCTAssertEqual(
            WindowChromeLayout.topBarLeadingPadding(isDetailOnly: true, isFullScreen: true, baseLeading: 14),
            14
        )
        // 侧栏展开时保持基础内边距
        XCTAssertEqual(
            WindowChromeLayout.topBarLeadingPadding(isDetailOnly: false, isFullScreen: false, baseLeading: 24),
            24
        )
    }

    func testWorkspaceTileOrderHelperPreservesHiddenConfigurationsWhenFiltered() {
        // 全量工作区顺序为 [a, b, c, d]，配置页筛选后仅可见 [a, c, d]
        let reordered = WorkspaceTileOrderHelper.reordering(
            "d",
            onto: "a",
            after: false,
            visibleOrder: ["a", "c", "d"],
            storedOrder: ["a", "b", "c", "d"],
            allWorkspaceIDs: ["a", "b", "c", "d"]
        )
        XCTAssertEqual(reordered, ["d", "a", "b", "c"])

        // 终端舞台网格全量拖拽不受配置页筛选影响
        let stageReordered = WorkspaceTileOrderHelper.reordering(
            "b",
            onto: "d",
            after: true,
            visibleOrder: ["a", "b", "c", "d"],
            storedOrder: [],
            allWorkspaceIDs: ["a", "b", "c", "d"]
        )
        XCTAssertEqual(stageReordered, ["a", "c", "d", "b"])
    }

    func testCurrentWorkspaceConfigurationCountMatchesCurrentWorkspaceOnly() {
        let wsA = Workspace(id: "ws-a", name: "巨航")
        let wsB = Workspace(id: "ws-b", name: "默认")
        let configs = [
            ProjectRunConfiguration(id: "c1", projectID: nil, name: "Web", command: "pnpm dev", workingDirectory: "/tmp", workspaceID: wsA.id),
            ProjectRunConfiguration(id: "c2", projectID: nil, name: "API", command: "go run .", workingDirectory: "/tmp", workspaceID: wsA.id),
            ProjectRunConfiguration(id: "c3", projectID: nil, name: "GW", command: "cargo run", workingDirectory: "/tmp", workspaceID: wsB.id),
        ]
        XCTAssertEqual(
            WorkspaceTreeProjection.currentWorkspaceConfigurationCount(in: configs, workspaceID: wsA.id),
            2
        )
        XCTAssertEqual(
            WorkspaceTreeProjection.currentWorkspaceConfigurationCount(in: configs, workspaceID: wsB.id),
            1
        )
    }

    @MainActor
    func testWindowFillToggleIgnoresDoubleClicksInsideMarkedInteractiveRegionsAndAllowsEmptyArea() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        let splitView = NSSplitView(frame: root.bounds)
        splitView.isVertical = true
        let sidebar = NSView(frame: NSRect(x: 0, y: 0, width: 236, height: 700))
        let detail = NSView(frame: NSRect(x: 236, y: 0, width: 764, height: 700))
        let rowMarker = WindowFillInteractiveRegionView(frame: NSRect(x: 10, y: 500, width: 216, height: 34))
        sidebar.addSubview(rowMarker)
        splitView.addSubview(sidebar)
        splitView.addSubview(detail)
        root.addSubview(splitView)
        window.contentView = root

        // 命中侧栏交互行标记区域：绝不触发窗口缩放
        XCTAssertFalse(WindowFillToggle.shouldToggle(at: NSPoint(x: 100, y: 515), in: window))
        // 命中侧栏真正空白处：允许双击铺满还原
        XCTAssertTrue(WindowFillToggle.shouldToggle(at: NSPoint(x: 100, y: 200), in: window))
        // WindowFillInteractiveRegionView 自身不拦截点击事件
        XCTAssertNil(rowMarker.hitTest(NSPoint(x: 50, y: 15)))
    }
}
