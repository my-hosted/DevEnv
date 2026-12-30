import AppKit
import Foundation
import SwiftUI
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

        TerminalStageLayout.split.save(to: defaults)
        XCTAssertEqual(TerminalStageLayout.load(from: defaults), .split)

        TerminalStageLayout.director.save(to: defaults)
        XCTAssertEqual(TerminalStageLayout.load(from: defaults), .director)

        defaults.set("unsupported_future_mode", forKey: TerminalStageLayout.storageKey)
        XCTAssertEqual(TerminalStageLayout.load(from: defaults), .single)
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
        // 展开态侧栏首行与折叠态右侧顶栏共用同一交通灯安全距，保证 [◫] 按钮原地切换零跳动
        XCTAssertEqual(
            WindowChromeLayout.sidebarHeaderLeadingPadding(isFullScreen: false),
            WindowChromeLayout.topBarLeadingPadding(isDetailOnly: true, isFullScreen: false, baseLeading: 14)
        )
        XCTAssertEqual(WindowChromeLayout.sidebarHeaderLeadingPadding(isFullScreen: false), 78)
        // 原生全屏无交通灯时，侧栏首行平滑回退基础边距
        XCTAssertEqual(WindowChromeLayout.sidebarHeaderLeadingPadding(isFullScreen: true), 12)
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
        // 命中 46pt 顶栏下半区（yFromTop = 36，x > 88）空白处：即使隐藏系统 toolbar 仍支持双击铺满
        XCTAssertTrue(WindowFillToggle.shouldToggle(at: NSPoint(x: 500, y: 700 - 36), in: window))
        // 命中 46pt 顶栏内已标记交互区域：绝不误触发窗口缩放
        let topBarButtonMarker = WindowFillInteractiveRegionView(frame: NSRect(x: 600, y: 700 - 44, width: 90, height: 32))
        detail.addSubview(topBarButtonMarker)
        XCTAssertFalse(WindowFillToggle.shouldToggle(at: NSPoint(x: 860, y: 700 - 36), in: window))
        // WindowFillInteractiveRegionView 自身不拦截点击事件
        XCTAssertNil(rowMarker.hitTest(NSPoint(x: 50, y: 15)))
    }

    // MARK: - 阶段 2：四态槽位单宿主去重、主副互换、日志搜索与自动滚动锁

    func testTerminalStageSlotsSplitDeduplicatesAutoFillsAndSwapsAtomically() {
        let wsA = "ws-a"
        let wsB = "ws-b"
        let configs = [
            ProjectRunConfiguration(id: "a1", projectID: nil, name: "Web", command: "pnpm dev", workingDirectory: "/tmp", workspaceID: wsA),
            ProjectRunConfiguration(id: "a2", projectID: nil, name: "API", command: "go run .", workingDirectory: "/tmp", workspaceID: wsA),
            ProjectRunConfiguration(id: "b1", projectID: nil, name: "Worker", command: "python worker.py", workingDirectory: "/tmp", workspaceID: wsB),
        ]

        // 1. primary 与 secondary 相同 ID 时必须去重并自动补选次活跃服务
        let deduped = TerminalStageSlots.resolveSplit(
            primaryID: "a1",
            secondaryID: "a1",
            currentWorkspaceID: wsA,
            allConfigurations: configs,
            isLiveOrFailed: { $0 == "b1" }
        )
        XCTAssertEqual(deduped, TerminalSplitAssignment(primaryID: "a1", secondaryID: "b1"))

        // 2. 合法的不同 secondary 被保留
        let preserved = TerminalStageSlots.resolveSplit(
            primaryID: "a1",
            secondaryID: "a2",
            currentWorkspaceID: wsA,
            allConfigurations: configs,
            isLiveOrFailed: { $0 == "b1" }
        )
        XCTAssertEqual(preserved, TerminalSplitAssignment(primaryID: "a1", secondaryID: "a2"))

        // 3. 左右原子互换
        XCTAssertEqual(
            TerminalStageSlots.swapSplit(preserved),
            TerminalSplitAssignment(primaryID: "a2", secondaryID: "a1")
        )

        // 4. 在左槽位选择右槽位当前配置时原子互换，杜绝双挂载
        XCTAssertEqual(
            TerminalStageSlots.assignSplitSlot(.primary, configurationID: "a2", current: preserved),
            TerminalSplitAssignment(primaryID: "a2", secondaryID: "a1")
        )
        XCTAssertEqual(
            TerminalStageSlots.assignSplitSlot(.secondary, configurationID: "a1", current: preserved),
            TerminalSplitAssignment(primaryID: "a2", secondaryID: "a1")
        )

        // 5. 仅 1 个配置时 secondary 为 nil，绝不重复挂载 primary
        let singleOnly = TerminalStageSlots.resolveSplit(
            primaryID: "a1",
            secondaryID: "a1",
            currentWorkspaceID: wsA,
            allConfigurations: [configs[0]],
            isLiveOrFailed: { _ in true }
        )
        XCTAssertEqual(singleOnly, TerminalSplitAssignment(primaryID: "a1", secondaryID: nil))

        // 6. secondary 配置被删除后自动回退到其余可用配置
        let afterDelete = TerminalStageSlots.resolveSplit(
            primaryID: "a1",
            secondaryID: "deleted-id",
            currentWorkspaceID: wsA,
            allConfigurations: [configs[0], configs[1]],
            isLiveOrFailed: { _ in false }
        )
        XCTAssertEqual(afterDelete, TerminalSplitAssignment(primaryID: "a1", secondaryID: "a2"))
    }

    func testTerminalStageSlotsDirectorCapsStackDeduplicatesAndPromotesAtomically() {
        let wsA = "ws-a"
        let configs = (1...5).map { idx in
            ProjectRunConfiguration(
                id: "c\(idx)",
                projectID: nil,
                name: "Service \(idx)",
                command: "echo \(idx)",
                workingDirectory: "/tmp",
                workspaceID: wsA
            )
        }

        // 1. 副屏最多 3 路、严格去重（含忽略主屏 ID 与已删除 ID）
        let initial = TerminalStageSlots.resolveDirector(
            masterID: "c1",
            preferredStackIDs: ["c1", "deleted", "c3", "c3", "c2"],
            currentWorkspaceID: wsA,
            allConfigurations: configs,
            isLiveOrFailed: { $0 == "c5" },
            maxStackCount: 3
        )
        XCTAssertEqual(initial.masterID, "c1")
        XCTAssertEqual(initial.stackIDs, ["c3", "c2", "c5"])
        XCTAssertFalse(initial.stackIDs.contains("c1"))
        XCTAssertEqual(Set(initial.stackIDs).count, initial.stackIDs.count)

        // 2. 导播台「⇄ 推入主屏」：副屏第 1 项 c2 推入主屏，原主屏 c1 精准落回原槽位
        let promoted = TerminalStageSlots.promoteToMaster("c2", current: initial)
        XCTAssertEqual(promoted.masterID, "c2")
        XCTAssertEqual(promoted.stackIDs, ["c3", "c1", "c5"])
        XCTAssertFalse(promoted.stackIDs.contains("c2"))

        // 3. 从侧栏点击非副屏配置 c4 切为主屏：原主屏 c2 插入副屏首位，且再次 resolve 自动裁剪回最多 3 路
        let promotedExternal = TerminalStageSlots.promoteToMaster("c4", current: promoted)
        XCTAssertEqual(promotedExternal.masterID, "c4")
        XCTAssertEqual(promotedExternal.stackIDs.first, "c2")
        let resolvedAfterExternal = TerminalStageSlots.resolveDirector(
            masterID: promotedExternal.masterID,
            preferredStackIDs: promotedExternal.stackIDs,
            currentWorkspaceID: wsA,
            allConfigurations: configs,
            isLiveOrFailed: { _ in false },
            maxStackCount: 3
        )
        XCTAssertEqual(resolvedAfterExternal.masterID, "c4")
        XCTAssertEqual(resolvedAfterExternal.stackIDs, ["c2", "c3", "c1"])

        // 4. 仅 1 个配置时副屏为空数组
        let singleOnly = TerminalStageSlots.resolveDirector(
            masterID: "c1",
            preferredStackIDs: ["c1"],
            currentWorkspaceID: wsA,
            allConfigurations: [configs[0]],
            isLiveOrFailed: { _ in true }
        )
        XCTAssertEqual(singleOnly, TerminalDirectorAssignment(masterID: "c1", stackIDs: []))
    }

    func testTerminalBufferSearchHelperCountsMatchesAndStepsIndicesWithWrapAround() {
        let log = """
        [INFO] server started on :8080
        [ERROR] payment timeout
        [error] retry payment failed
        """

        XCTAssertEqual(TerminalBufferSearchHelper.matchCount(in: log, query: "", caseSensitive: false), 0)
        XCTAssertEqual(TerminalBufferSearchHelper.matchCount(in: "", query: "error", caseSensitive: false), 0)
        XCTAssertEqual(TerminalBufferSearchHelper.matchCount(in: log, query: "error", caseSensitive: false), 2)
        XCTAssertEqual(TerminalBufferSearchHelper.matchCount(in: log, query: "ERROR", caseSensitive: true), 1)
        XCTAssertEqual(TerminalBufferSearchHelper.matchCount(in: log, query: "payment", caseSensitive: false), 2)

        XCTAssertEqual(TerminalBufferSearchHelper.stepIndex(current: 0, total: 0, forward: true), 0)
        XCTAssertEqual(TerminalBufferSearchHelper.stepIndex(current: 0, total: 3, forward: true), 1)
        XCTAssertEqual(TerminalBufferSearchHelper.stepIndex(current: 0, total: 3, forward: false), 3)
        XCTAssertEqual(TerminalBufferSearchHelper.stepIndex(current: 3, total: 3, forward: true), 1)
        XCTAssertEqual(TerminalBufferSearchHelper.stepIndex(current: 1, total: 3, forward: false), 3)
        XCTAssertEqual(TerminalBufferSearchHelper.stepIndex(current: 2, total: 3, forward: true), 3)
        XCTAssertEqual(TerminalBufferSearchHelper.stepIndex(current: 2, total: 3, forward: false), 1)
    }

    @MainActor
    func testAdaptiveTerminalSearchAndAutoScrollLockStateTransitions() {
        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        var lockEvents: [Bool] = []
        terminal.onAutoScrollLockChange = { lockEvents.append($0) }

        // 灌入多行日志触发滚动历史
        let lines = (1...80).map { idx in
            idx == 15 || idx == 60
                ? "line-\(idx) ERROR payment failed\r\n"
                : "line-\(idx) info ok\r\n"
        }.joined()
        terminal.feed(text: lines)

        // 1. SwiftTerm 公开搜索 API：大小写不敏感命中 & 上/下跳转 & 未命中返回 false
        XCTAssertTrue(terminal.searchNext("error", caseSensitive: false))
        XCTAssertTrue(terminal.searchPrevious("error", caseSensitive: false))
        XCTAssertFalse(terminal.searchNext("NON_EXISTENT_TOKEN_XYZ", caseSensitive: false))
        terminal.clearLogSearch()

        // 2. 自动滚动锁显式切换与回调通知
        terminal.setAutoScrollLocked(true, scrollToBottomIfUnlocked: false)
        XCTAssertTrue(terminal.isAutoScrollLocked)
        XCTAssertEqual(lockEvents.last, true)

        // 锁定态下重置历史自动解除锁定
        terminal.resetHistory()
        XCTAssertFalse(terminal.isAutoScrollLocked)
        XCTAssertEqual(lockEvents.last, false)

        // 手动解锁并滚回底部
        terminal.setAutoScrollLocked(true)
        terminal.setAutoScrollLocked(false, scrollToBottomIfUnlocked: true)
        XCTAssertFalse(terminal.isAutoScrollLocked)
    }

    @MainActor
    func testAdaptiveTerminalAutoScrollLockPinsContentWithoutDriftAtFullScrollback() {
        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 200))
        terminal.configureHistoryCapacity(initialLines: 30, maximumLines: 30)

        func streamLines(_ range: ClosedRange<Int>) {
            let chunk = range.map { "LOG_ROW_\($0)\r\n" }.joined()
            terminal.dataReceived(slice: Array(chunk.utf8)[...])
        }

        func topVisibleLineText() -> String {
            terminal.terminal.getLine(row: 0)?.translateToString(trimRight: true) ?? ""
        }

        // 1. 灌满 30 行 scrollback 并触发顶部裁剪
        streamLines(1...90)
        XCTAssertTrue(terminal.canScroll)
        XCTAssertFalse(terminal.isAutoScrollLocked)

        // 2. 满缓冲状态下向上滚 12 行自动锁定，继续写入 8 行新日志（触发 8 行顶部裁剪）：视口首行文案必须零漂移
        terminal.scrollUp(lines: 12)
        XCTAssertTrue(terminal.isAutoScrollLocked)
        let pinnedUpText = topVisibleLineText()
        XCTAssertTrue(pinnedUpText.hasPrefix("LOG_ROW_"), "unexpected top line: \(pinnedUpText)")

        streamLines(91...98)
        XCTAssertTrue(terminal.isAutoScrollLocked)
        XCTAssertEqual(topVisibleLineText(), pinnedUpText)

        // 3. 满缓冲状态下滚回底部并手动锁定，再写入 6 行新日志：必须停在手动锁定时冻结的精确行，而非随底部冲走
        terminal.setAutoScrollLocked(false, scrollToBottomIfUnlocked: true)
        XCTAssertFalse(terminal.isAutoScrollLocked)
        XCTAssertEqual(terminal.scrollPosition, 1.0, accuracy: 1e-9)

        let lockedBottomText = topVisibleLineText()
        XCTAssertTrue(lockedBottomText.hasPrefix("LOG_ROW_"), "unexpected bottom line: \(lockedBottomText)")

        terminal.setAutoScrollLocked(true, scrollToBottomIfUnlocked: false)
        XCTAssertTrue(terminal.isAutoScrollLocked)

        streamLines(99...104)
        XCTAssertTrue(terminal.isAutoScrollLocked)
        XCTAssertEqual(topVisibleLineText(), lockedBottomText)
        XCTAssertLessThan(terminal.scrollPosition, 1.0)
    }

    @MainActor
    func testAdaptiveTerminalAutoScrollLockUsesExactBottomDetectionInLargeHistory() {
        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 200))
        terminal.configureHistoryCapacity(initialLines: 3_000, maximumLines: 3_000)

        let chunk = (1...2_500).map { "BIG_HISTORY_\($0)\r\n" }.joined()
        terminal.dataReceived(slice: Array(chunk.utf8)[...])
        XCTAssertTrue(terminal.canScroll)
        XCTAssertFalse(terminal.isAutoScrollLocked)

        // 1. 大历史缓冲下仅向上滚 1 行（position > 0.999）：必须立即自动锁定，无盲区
        terminal.scrollUp(lines: 1)
        XCTAssertGreaterThan(terminal.scrollPosition, 0.999)
        XCTAssertLessThan(terminal.scrollPosition, 1.0)
        XCTAssertTrue(terminal.isAutoScrollLocked)

        // 2. 滚回最底行（position == 1.0）：自动解锁恢复跟随
        terminal.scrollDown(lines: 1)
        XCTAssertEqual(terminal.scrollPosition, 1.0, accuracy: 1e-9)
        XCTAssertFalse(terminal.isAutoScrollLocked)

        // 3. 在底部手动锁定后再微幅向上滚 1 行（position > 0.999）：绝不能误解除手动锁
        terminal.setAutoScrollLocked(true, scrollToBottomIfUnlocked: false)
        terminal.scrollUp(lines: 1)
        XCTAssertGreaterThan(terminal.scrollPosition, 0.999)
        XCTAssertTrue(terminal.isAutoScrollLocked)
    }

    // MARK: - DEC-018：浅色终端色板、终端外观偏好与 SwiftTerm 零重启热切换

    func testTerminalColorSchemePreferenceDefaultsToFollowAppAndResolvesCorrectly() throws {
        let suiteName = "TerminalColorSchemePreferenceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(TerminalColorSchemePreference.load(from: defaults), .followApp)

        defaults.set("invalid", forKey: TerminalColorSchemePreference.storageKey)
        XCTAssertEqual(TerminalColorSchemePreference.load(from: defaults), .followApp)

        defaults.set(TerminalColorSchemePreference.alwaysDark.rawValue, forKey: TerminalColorSchemePreference.storageKey)
        XCTAssertEqual(TerminalColorSchemePreference.load(from: defaults), .alwaysDark)

        XCTAssertEqual(TerminalColorSchemePreference.followApp.resolvedColorScheme(appColorScheme: .light), .light)
        XCTAssertEqual(TerminalColorSchemePreference.followApp.resolvedColorScheme(appColorScheme: .dark), .dark)
        XCTAssertEqual(TerminalColorSchemePreference.alwaysDark.resolvedColorScheme(appColorScheme: .light), .dark)
        XCTAssertEqual(TerminalColorSchemePreference.alwaysDark.resolvedColorScheme(appColorScheme: .dark), .dark)

        let aqua = NSAppearance(named: .aqua)
        let darkAqua = NSAppearance(named: .darkAqua)
        XCTAssertFalse(TerminalColorSchemePreference.followApp.resolvesToDark(appearance: aqua))
        XCTAssertTrue(TerminalColorSchemePreference.followApp.resolvesToDark(appearance: darkAqua))
        XCTAssertTrue(TerminalColorSchemePreference.alwaysDark.resolvesToDark(appearance: aqua))
        XCTAssertTrue(TerminalColorSchemePreference.alwaysDark.resolvesToDark(appearance: darkAqua))
    }

    func testAppThemePresetDefaultsToGraphiteStudioAndPersists() throws {
        let suiteName = "AppThemePresetTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AppThemePreset.allCases.count, 5)
        XCTAssertEqual(AppThemePreset.load(from: defaults), .graphiteStudio)

        defaults.set("unknown-preset", forKey: AppThemePreset.storageKey)
        XCTAssertEqual(AppThemePreset.load(from: defaults), .graphiteStudio)

        for preset in AppThemePreset.allCases {
            defaults.set(preset.rawValue, forKey: AppThemePreset.storageKey)
            XCTAssertEqual(AppThemePreset.load(from: defaults), preset)
            XCTAssertEqual(preset.previewSwatches(for: .light).count, 4)
            XCTAssertEqual(preset.previewSwatches(for: .dark).count, 4)
        }
    }

    func testTerminalPalettesProvide16AnsiColorsAndHighContrastOnLightCanvas() throws {
        func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
            func linearize(_ c: Double) -> Double {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
        }

        func contrastRatio(_ l1: Double, _ l2: Double) -> Double {
            let lighter = max(l1, l2)
            let darker = min(l1, l2)
            return (lighter + 0.05) / (darker + 0.05)
        }

        func srgbComponents(_ color: NSColor) throws -> (Double, Double, Double) {
            let converted = try XCTUnwrap(color.usingColorSpace(.sRGB))
            return (Double(converted.redComponent), Double(converted.greenComponent), Double(converted.blueComponent))
        }

        for preset in AppThemePreset.allCases {
            let lightPalette = TerminalPalette.palette(preset: preset, style: .light)
            let darkPalette = TerminalPalette.palette(preset: preset, style: .dark)
            XCTAssertEqual(lightPalette.ansiRGB.count, 16)
            XCTAssertEqual(darkPalette.ansiRGB.count, 16)

            // 1. 浅色画布本身高亮柔和、前景与全部 16 色 ANSI 在浅底均满足 WCAG AA (>= 4.5:1)
            let lightBgRGB = try srgbComponents(lightPalette.background)
            let lightFgRGB = try srgbComponents(lightPalette.foreground)
            let lightBgL = relativeLuminance(r: lightBgRGB.0, g: lightBgRGB.1, b: lightBgRGB.2)
            let lightFgL = relativeLuminance(r: lightFgRGB.0, g: lightFgRGB.1, b: lightFgRGB.2)
            XCTAssertGreaterThan(lightBgL, 0.90, "[\(preset)] Light background too dark")
            XCTAssertGreaterThanOrEqual(contrastRatio(lightBgL, lightFgL), 10.0, "[\(preset)] Light foreground contrast too low")

            for (index, ansi) in lightPalette.ansiRGB.enumerated() {
                let ansiL = relativeLuminance(
                    r: Double(ansi.red) / 255.0,
                    g: Double(ansi.green) / 255.0,
                    b: Double(ansi.blue) / 255.0
                )
                XCTAssertGreaterThanOrEqual(
                    contrastRatio(lightBgL, ansiL),
                    4.5,
                    "[\(preset)] Light ANSI[\(index)] contrast too low on light canvas"
                )
            }

            // 2. 深色画布非纯黑 #000000，前景对比度 >= 10:1
            let darkBgRGB = try srgbComponents(darkPalette.background)
            let darkFgRGB = try srgbComponents(darkPalette.foreground)
            XCTAssertGreaterThan(
                max(darkBgRGB.0, darkBgRGB.1, darkBgRGB.2),
                0.05,
                "[\(preset)] Dark terminal background should not be pitch black"
            )
            let darkBgL = relativeLuminance(r: darkBgRGB.0, g: darkBgRGB.1, b: darkBgRGB.2)
            let darkFgL = relativeLuminance(r: darkFgRGB.0, g: darkFgRGB.1, b: darkFgRGB.2)
            XCTAssertGreaterThanOrEqual(contrastRatio(darkBgL, darkFgL), 10.0, "[\(preset)] Dark foreground contrast too low")
        }
    }

    @MainActor
    func testAdaptiveTerminalHotSwitchesThemePresetsWithoutRestart() {
        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        let aqua = NSAppearance(named: .aqua)

        terminal.applyTerminalTheme(preference: .followApp, themePreset: .graphiteStudio, appearanceOverride: aqua, force: true)
        XCTAssertEqual(terminal.appliedTerminalPalette, TerminalPalette.palette(preset: .graphiteStudio, style: .light))

        terminal.applyTerminalTheme(preference: .followApp, themePreset: .warmPaper, appearanceOverride: aqua)
        XCTAssertEqual(terminal.appliedTerminalPalette, TerminalPalette.palette(preset: .warmPaper, style: .light))
        XCTAssertEqual(terminal.nativeBackgroundColor, TerminalPalette.palette(preset: .warmPaper, style: .light).background)
    }

    @MainActor
    func testAdaptiveTerminalHotSwitchesLightAndDarkPalettesWithoutRestart() {
        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        let aqua = NSAppearance(named: .aqua)
        let darkAqua = NSAppearance(named: .darkAqua)

        // 1. 浅色应用 + 跟随应用 -> 浅色画布 + 同步 layer 背景色 + 不锁死视图 appearance
        terminal.applyTerminalTheme(preference: .followApp, appearanceOverride: aqua, force: true)
        XCTAssertEqual(terminal.appliedTerminalPalette, .light)
        XCTAssertEqual(terminal.nativeBackgroundColor, TerminalPalette.light.background)
        XCTAssertEqual(terminal.nativeForegroundColor, TerminalPalette.light.foreground)
        XCTAssertEqual(terminal.layer?.backgroundColor, TerminalPalette.light.background.cgColor)
        XCTAssertNil(terminal.appearance)

        // 2. 浅色应用 + 始终深色 -> 热切为深色画布 + 同步 layer 背景色 + darkAqua 滚动条
        terminal.applyTerminalTheme(preference: .alwaysDark, appearanceOverride: aqua)
        XCTAssertEqual(terminal.appliedTerminalPalette, .dark)
        XCTAssertEqual(terminal.nativeBackgroundColor, TerminalPalette.dark.background)
        XCTAssertEqual(terminal.nativeForegroundColor, TerminalPalette.dark.foreground)
        XCTAssertEqual(terminal.layer?.backgroundColor, TerminalPalette.dark.background.cgColor)
        XCTAssertEqual(terminal.appearance?.name, .darkAqua)

        // 3. 切回跟随应用（仍处于浅色）-> 立即还原浅色画布与默认 appearance
        terminal.applyTerminalTheme(preference: .followApp, appearanceOverride: aqua)
        XCTAssertEqual(terminal.appliedTerminalPalette, .light)
        XCTAssertEqual(terminal.nativeBackgroundColor, TerminalPalette.light.background)
        XCTAssertEqual(terminal.layer?.backgroundColor, TerminalPalette.light.background.cgColor)
        XCTAssertNil(terminal.appearance)

        // 4. 系统/应用切深色 + 跟随应用 -> 自动切换为协调深色矿物炭蓝画布
        terminal.applyTerminalTheme(preference: .followApp, appearanceOverride: darkAqua)
        XCTAssertEqual(terminal.appliedTerminalPalette, .dark)
        XCTAssertEqual(terminal.nativeBackgroundColor, TerminalPalette.dark.background)
        XCTAssertEqual(terminal.layer?.backgroundColor, TerminalPalette.dark.background.cgColor)
        XCTAssertNil(terminal.appearance)
    }

    // MARK: - Task-TrafficLightsFix-006：交通灯可见性与窗口缩放同步回归单测

    @MainActor
    func testWindowTrafficLightsAlignerKeepsButtonsVisibleAndCenteredAcrossResizes() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        defer { window.close() }
        DevEnvAppDelegate.configureMainWindow(window)

        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let minimizeButton = try XCTUnwrap(window.standardWindowButton(.miniaturizeButton))
        let zoomButton = try XCTUnwrap(window.standardWindowButton(.zoomButton))
        let titlebarView = try XCTUnwrap(closeButton.superview)
        let titlebarContainer = try XCTUnwrap(titlebarView.superview)
        let themeFrame = try XCTUnwrap(titlebarContainer.superview)

        func assertAligned(expectedSize: NSSize, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertFalse(titlebarContainer.isHidden, file: file, line: line)
            XCTAssertEqual(titlebarContainer.alphaValue, 1.0, accuracy: 0.01, file: file, line: line)
            XCTAssertFalse(titlebarView.isHidden, file: file, line: line)
            XCTAssertEqual(titlebarView.alphaValue, 1.0, accuracy: 0.01, file: file, line: line)

            let expectedOriginY = themeFrame.isFlipped ? 0 : (expectedSize.height - WindowChromeLayout.topBarHeight)
            XCTAssertEqual(titlebarContainer.frame.origin.x, 0, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(titlebarContainer.frame.origin.y, expectedOriginY, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(titlebarContainer.frame.width, expectedSize.width, accuracy: 0.5, file: file, line: line)
            XCTAssertEqual(titlebarContainer.frame.height, WindowChromeLayout.topBarHeight, accuracy: 0.5, file: file, line: line)

            for (index, button) in [closeButton, minimizeButton, zoomButton].enumerated() {
                XCTAssertFalse(button.isHidden, file: file, line: line)
                XCTAssertEqual(button.alphaValue, 1.0, accuracy: 0.01, file: file, line: line)
                let rectInWindow = button.convert(button.bounds, to: nil)
                let centerYFromTop = expectedSize.height - rectInWindow.midY
                XCTAssertEqual(rectInWindow.origin.x, 14.0 + CGFloat(index) * 20.0, accuracy: 0.5, file: file, line: line)
                XCTAssertEqual(centerYFromTop, WindowChromeLayout.topBarHeight / 2.0, accuracy: 1.0, file: file, line: line)
            }
        }

        // 1. 初始 1280×800 对齐
        WindowTrafficLightsAligner.align(in: window)
        assertAligned(expectedSize: NSSize(width: 1280, height: 800))

        // 2. 模拟 SwiftUI 隐藏标题栏容器缺陷（isHidden = true / alphaValue = 0），验证防御性恢复
        titlebarContainer.isHidden = true
        titlebarView.alphaValue = 0.0
        closeButton.isHidden = true
        WindowTrafficLightsAligner.align(in: window)
        assertAligned(expectedSize: NSSize(width: 1280, height: 800))

        // 3. 窗口调高与调窄（1280×800 -> 1237×949），即便 titlebarContainer.height 已为 46 也必须同步 origin.y 与 width
        window.setContentSize(NSSize(width: 1237, height: 949))
        titlebarContainer.frame.origin.y = 800 - WindowChromeLayout.topBarHeight
        titlebarContainer.frame.size.width = 1280
        WindowTrafficLightsAligner.align(in: window)
        assertAligned(expectedSize: NSSize(width: 1237, height: 949))

        // 4. 窗口调矮（1237×949 -> 1020×700）同样不漂移
        window.setContentSize(NSSize(width: 1020, height: 700))
        WindowTrafficLightsAligner.align(in: window)
        assertAligned(expectedSize: NSSize(width: 1020, height: 700))
    }

    // MARK: - Task-TerminalPadding-001：终端两档内边距、右缘滚动条贴边、聚焦与热切换护栏

    func testTerminalContentPaddingStyleValuesMatchTwoTierSpec() {
        XCTAssertEqual(
            TerminalContentPaddingStyle.regular.edgeInsets,
            EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 0)
        )
        XCTAssertEqual(
            TerminalContentPaddingStyle.compact.edgeInsets,
            EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 0)
        )
    }

    @MainActor
    func testProjectTerminalViewAppliesInsetsResizeAndDoubleClickIsolation() throws {
        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        let host = NSHostingController(
            rootView: AnyView(
                ProjectTerminalView(terminalView: terminal, autoFocus: false, paddingStyle: .regular)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.colorScheme, .dark)
            )
        )
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 600, height: 400))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        let contentView = try XCTUnwrap(window.contentView)
        let initialContainer = try XCTUnwrap(terminal.superview as? ProjectTerminalContainerView)

        // 1. regular 档位：左 12 / 上 10 / 下 10 / 右 0（滚动条紧贴右缘）
        let regularRect = terminal.convert(terminal.bounds, to: contentView)
        XCTAssertEqual(regularRect.minX, 12, accuracy: 0.5)
        XCTAssertEqual(regularRect.maxX, 600, accuracy: 0.5)
        XCTAssertEqual(regularRect.minY, 10, accuracy: 0.5)
        XCTAssertEqual(regularRect.maxY, 390, accuracy: 0.5)

        // 2. 顶部与左侧留白区双击不可误触发窗口铺满
        let topMarginPoint = NSPoint(x: 160, y: 396)
        XCTAssertFalse(
            WindowFillToggle.shouldToggle(at: topMarginPoint, in: window),
            "双击终端顶部留白区不得触发窗口铺满"
        )

        // 3. 窗口缩放后正常重算终端尺寸与 PTY 行列
        let initialCols = terminal.terminal.cols
        let initialRows = terminal.terminal.rows
        window.setContentSize(NSSize(width: 840, height: 560))
        window.contentView?.layoutSubtreeIfNeeded()
        let resizedRect = terminal.convert(terminal.bounds, to: contentView)
        XCTAssertEqual(resizedRect.minX, 12, accuracy: 0.5)
        XCTAssertEqual(resizedRect.maxX, 840, accuracy: 0.5)
        XCTAssertEqual(resizedRect.minY, 10, accuracy: 0.5)
        XCTAssertEqual(resizedRect.maxY, 550, accuracy: 0.5)
        XCTAssertGreaterThan(terminal.terminal.cols, initialCols)
        XCTAssertGreaterThan(terminal.terminal.rows, initialRows)

        // 4. 切换 compact 档位：左 8 / 上 6 / 下 6 / 右 0，且保持同一宿主容器实例不重建
        host.rootView = AnyView(
            ProjectTerminalView(terminalView: terminal, autoFocus: false, paddingStyle: .compact)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.colorScheme, .light)
        )
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(
            terminal.superview === initialContainer,
            "热切换外观与内边距档位时不得卸载重建终端容器（DEC-018）"
        )
        let compactRect = terminal.convert(terminal.bounds, to: contentView)
        XCTAssertEqual(compactRect.minX, 8, accuracy: 0.5)
        XCTAssertEqual(compactRect.maxX, 840, accuracy: 0.5)
        XCTAssertEqual(compactRect.minY, 6, accuracy: 0.5)
        XCTAssertEqual(compactRect.maxY, 554, accuracy: 0.5)
    }

    @MainActor
    func testProjectTerminalViewPaddingTapFocusRespectsActiveTextInput() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let rootView = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        window.contentView = rootView

        let searchField = NSTextField(frame: NSRect(x: 12, y: 270, width: 200, height: 28))
        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 12, y: 10, width: 480, height: 240))
        rootView.addSubview(searchField)
        rootView.addSubview(terminal)

        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        // 场景 1：无文本输入焦点时，点击留白区应聚焦终端
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(ProjectTerminalView.focusTerminalIfAllowed(terminal))
        XCTAssertTrue(window.firstResponder === terminal)

        // 场景 2：搜索框正在输入（NSText 字段编辑器持有焦点）时，不得抢占焦点
        XCTAssertTrue(window.makeFirstResponder(searchField))
        let fieldEditor = window.firstResponder
        XCTAssertTrue(fieldEditor is NSText)
        XCTAssertFalse(ProjectTerminalView.focusTerminalIfAllowed(terminal))
        XCTAssertTrue(window.firstResponder === fieldEditor)
    }

    // MARK: - Task-NavDedup-002：管理页顶栏去重、折叠态分组标题下拉与双击铺满隔离

    func testManagementTopBarNavigationRouteGroupsCoverAllManagementRoutesCleanly() {
        let groups = ManagementTopBarNavigation.routeGroups
        XCTAssertEqual(groups.count, 2)

        let workspaceGroup = groups[0]
        XCTAssertEqual(workspaceGroup.id, "workspace")
        XCTAssertEqual(workspaceGroup.title, "工作区管理")
        XCTAssertTrue(workspaceGroup.isWorkspaceScoped)
        XCTAssertEqual(workspaceGroup.routes, [.configurations, .projects, .accounts])
        XCTAssertTrue(workspaceGroup.routes.allSatisfy(\.isWorkspaceScoped))

        let globalGroup = groups[1]
        XCTAssertEqual(globalGroup.id, "global")
        XCTAssertEqual(globalGroup.title, "全局视图")
        XCTAssertFalse(globalGroup.isWorkspaceScoped)
        XCTAssertEqual(globalGroup.routes, [.activeRuns, .portOccupancy, .settings])
        XCTAssertTrue(globalGroup.routes.allSatisfy { !$0.isWorkspaceScoped })

        let flattened = groups.flatMap(\.routes)
        XCTAssertEqual(Set(flattened).count, flattened.count, "管理页路由分组不得出现重复项")
        XCTAssertFalse(flattened.contains(.terminalStage), "终端舞台已由顶栏「返回终端」承载，不得混入管理页分组")
        XCTAssertEqual(
            Set(flattened),
            Set(MainRoute.allCases.filter(\.isManagementRoute)),
            "分组并集必须完整覆盖全部 6 个全幅管理页"
        )
    }

    func testManagementTopBarNavigationCollapsedSwitcherAndWorkspaceContextPolicy() {
        // 展开态（侧栏可见）：所有路由均不显示顶栏下拉切换器，彻底消除与侧栏 2×2 的重复导航
        for route in MainRoute.allCases {
            XCTAssertFalse(
                ManagementTopBarNavigation.showsCollapsedRouteSwitcher(for: route, isSidebarCollapsed: false),
                "侧栏展开态下 \(route) 不应显示顶栏路由下拉切换器"
            )
        }

        // 折叠态（.detailOnly）：仅 6 个管理页升级为分组下拉切换器，终端舞台除外
        XCTAssertFalse(ManagementTopBarNavigation.showsCollapsedRouteSwitcher(for: .terminalStage, isSidebarCollapsed: true))
        for route in MainRoute.allCases where route.isManagementRoute {
            XCTAssertTrue(
                ManagementTopBarNavigation.showsCollapsedRouteSwitcher(for: route, isSidebarCollapsed: true),
                "侧栏折叠态下 \(route) 应显示顶栏分组下拉切换器"
            )
        }

        // 工作区上下文仅出现在 3 个工作区级管理页，全局 3 页与终端舞台不显示工作区切换器
        XCTAssertTrue(ManagementTopBarNavigation.showsWorkspaceContext(for: .configurations))
        XCTAssertTrue(ManagementTopBarNavigation.showsWorkspaceContext(for: .projects))
        XCTAssertTrue(ManagementTopBarNavigation.showsWorkspaceContext(for: .accounts))
        XCTAssertFalse(ManagementTopBarNavigation.showsWorkspaceContext(for: .activeRuns))
        XCTAssertFalse(ManagementTopBarNavigation.showsWorkspaceContext(for: .portOccupancy))
        XCTAssertFalse(ManagementTopBarNavigation.showsWorkspaceContext(for: .settings))
        XCTAssertFalse(ManagementTopBarNavigation.showsWorkspaceContext(for: .terminalStage))
    }

    @MainActor
    func testManagementTopBarInteractiveZonesBlockDoubleClickFillWhileBlankSpacerAllowsIt() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DevEnvNavDedup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectRecordStore(fileURL: tempDir.appendingPathComponent("project-records.json"))
        let projectsModel = ProjectsViewModel(store: store)
        let runCoordinator = ProjectRunCoordinator(projectsModel: projectsModel)
        let content = ContentView(projectsModel: projectsModel, runCoordinator: runCoordinator)

        let host = NSHostingController(
            rootView: VStack(spacing: 0) {
                content.workspaceNavigation
                Spacer()
            }
            .frame(width: 1020, height: 680)
            .ignoresSafeArea(.container, edges: .top)
        )
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1020, height: 680))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        let contentHeight = try XCTUnwrap(window.contentView).bounds.height
        let barMidY: CGFloat = contentHeight - WindowChromeLayout.topBarHeight / 2

        // 左侧标题 / 工作区切换区（已标记 blocksWindowFillDoubleClick）：双击不得触发窗口铺满
        XCTAssertFalse(
            WindowFillToggle.shouldToggle(at: NSPoint(x: 130, y: barMidY), in: window),
            "双击顶栏左侧工作区切换区域不得误触发窗口铺满"
        )
        // 右侧主操作与「返回终端」区：双击不得触发窗口铺满
        XCTAssertFalse(
            WindowFillToggle.shouldToggle(at: NSPoint(x: 960, y: barMidY), in: window),
            "双击顶栏右侧返回终端按钮区域不得误触发窗口铺满"
        )
        // 顶栏中段空白区（移除分段 Tab 后释放的充裕留白）：双击应允许铺满/还原
        XCTAssertTrue(
            WindowFillToggle.shouldToggle(at: NSPoint(x: 520, y: barMidY), in: window),
            "双击 46pt 管理页顶栏空白区应保留双击铺满能力"
        )
    }

    // MARK: - Task-UIDedupAudit-003：同屏去重策略与运行口径对齐回归单测

    func testTerminalCloseButtonPolicyHidesStandaloneCloseInReadyStateAndWhenNoTerminal() {
        let allStates: [ProjectRunSessionState] = [
            .inactive, .starting, .running, .ready, .stopping,
            .stopFailed("err"), .restarting, .restartFailed("err"),
            .stopped(0), .exited(1), .launchFailed("err"),
        ]
        for state in allStates {
            XCTAssertFalse(
                TerminalCloseButtonPolicy.showsStandaloneCloseButton(hasTerminal: false, state: state),
                "无终端会话时不应展示独立关闭按钮（state=\(state)）"
            )
        }

        // .ready 态主操作按钮本身已切换为「✕ 关闭」，不得重复展示第二个「✕」
        XCTAssertFalse(TerminalCloseButtonPolicy.showsStandaloneCloseButton(hasTerminal: true, state: .ready))

        // 其余有终端画布的状态保留独立关闭终端入口
        for state in allStates where state != .ready {
            XCTAssertTrue(
                TerminalCloseButtonPolicy.showsStandaloneCloseButton(hasTerminal: true, state: state),
                "非 .ready 态且存在终端时应保留独立关闭终端按钮（state=\(state)）"
            )
        }
    }

    func testTerminalInspectorPolicyHidesDuplicateMoreMenuOnlyInSingleLayout() {
        XCTAssertFalse(
            TerminalInspectorPolicy.showsMoreMenu(for: .single),
            "单屏顶栏已有完整 ⋯ 菜单，抽屉底部不得重复展示"
        )
        XCTAssertTrue(TerminalInspectorPolicy.showsMoreMenu(for: .split))
        XCTAssertTrue(TerminalInspectorPolicy.showsMoreMenu(for: .director))
        XCTAssertTrue(TerminalInspectorPolicy.showsMoreMenu(for: .grid))
    }

    // MARK: - Task-GUITerminal-001：终端查看增强、三端聚焦契约与布局收口单测

    @MainActor
    func testTerminalFontSettingsClampZoomPersistAndHotApplyPreservingScrollLock() throws {
        let suiteName = "TerminalFontSettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(TerminalFontSettings.load(from: defaults), TerminalFontSettings.defaultSize)
        XCTAssertEqual(TerminalFontSettings.clamped(5), TerminalFontSettings.minSize)
        XCTAssertEqual(TerminalFontSettings.clamped(48), TerminalFontSettings.maxSize)
        XCTAssertEqual(TerminalFontSettings.clamped(.nan), TerminalFontSettings.defaultSize)
        XCTAssertEqual(TerminalFontSettings.zoomedIn(from: 13), 14)
        XCTAssertEqual(TerminalFontSettings.zoomedOut(from: 13), 12)
        XCTAssertEqual(TerminalFontSettings.zoomedIn(from: TerminalFontSettings.maxSize), TerminalFontSettings.maxSize)
        XCTAssertEqual(TerminalFontSettings.zoomedOut(from: TerminalFontSettings.minSize), TerminalFontSettings.minSize)

        TerminalFontSettings.save(17, to: defaults)
        XCTAssertEqual(TerminalFontSettings.load(from: defaults), 17)

        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        terminal.feed(text: (1...60).map { "line-\($0)\r\n" }.joined())
        terminal.setAutoScrollLocked(true, scrollToBottomIfUnlocked: false)
        XCTAssertTrue(terminal.isAutoScrollLocked)

        terminal.applyTerminalFontSize(16)
        XCTAssertEqual(terminal.appliedFontSize, 16)
        XCTAssertEqual(Double(terminal.font.pointSize), 16, accuracy: 0.01)
        XCTAssertTrue(terminal.isAutoScrollLocked, "热缩放字号不得破坏已有自动滚动锁状态")

        terminal.scrollToBottomAndUnlock()
        XCTAssertFalse(terminal.isAutoScrollLocked)
    }

    @MainActor
    func testTerminalBufferSearchSupportsRegexWholeWordInvalidRegexAndNewestFirstMatch() {
        let log = """
        [INFO] errorCode=200 ok
        [ERROR] failed to connect port 5173
        [WARN] error retry #1
        [ERROR] failed to connect port 5174
        """

        // 1. 整词匹配排除 errorCode
        let wholeWord = TerminalBufferSearchHelper.evaluateMatches(
            in: log,
            query: "error",
            caseSensitive: false,
            regex: false,
            wholeWord: true
        )
        XCTAssertFalse(wholeWord.hasInvalidRegex)
        XCTAssertEqual(wholeWord.count, 3)

        // 2. 正则匹配端口 5173 / 5174
        let regexMatch = TerminalBufferSearchHelper.evaluateMatches(
            in: log,
            query: "port\\s+517[34]",
            caseSensitive: false,
            regex: true,
            wholeWord: false
        )
        XCTAssertFalse(regexMatch.hasInvalidRegex)
        XCTAssertEqual(regexMatch.count, 2)

        // 3. 非法正则安全降级不崩溃
        let invalidRegex = TerminalBufferSearchHelper.evaluateMatches(
            in: log,
            query: "[unclosed(",
            caseSensitive: false,
            regex: true,
            wholeWord: false
        )
        XCTAssertTrue(invalidRegex.hasInvalidRegex)
        XCTAssertEqual(invalidRegex.count, 0)

        // 4. 最新优先初始索引定位到末尾匹配 N/N
        XCTAssertEqual(TerminalBufferSearchHelper.initialIndex(total: 0, newestFirst: true), 0)
        XCTAssertEqual(TerminalBufferSearchHelper.initialIndex(total: 4, newestFirst: true), 4)
        XCTAssertEqual(TerminalBufferSearchHelper.initialIndex(total: 4, newestFirst: false), 1)

        // 5. SwiftTerm 原生正则/整词反向搜索命中最新日志行
        let terminal = AdaptiveProjectRunTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        terminal.feed(text: log.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertTrue(terminal.searchPrevious("port\\s+517[34]", caseSensitive: false, regex: true, wholeWord: false))
        XCTAssertTrue(terminal.searchNext("error", caseSensitive: false, regex: false, wholeWord: true))
        terminal.clearLogSearch()
    }

    func testTerminalStageSlotsDirectorStackSlotAssignmentDeduplicatesAndSwapsAtomically() {
        let initial = TerminalDirectorAssignment(masterID: "c1", stackIDs: ["c2", "c3", "c4"])

        // 1. 副屏第 0 槽替换为外部配置 c5
        let replaced = TerminalStageSlots.assignDirectorStackSlot(at: 0, configurationID: "c5", current: initial)
        XCTAssertEqual(replaced, TerminalDirectorAssignment(masterID: "c1", stackIDs: ["c5", "c3", "c4"]))

        // 2. 副屏第 0 槽选择另一副屏 c4 -> 原子互换，零重复
        let swappedStack = TerminalStageSlots.assignDirectorStackSlot(at: 0, configurationID: "c4", current: initial)
        XCTAssertEqual(swappedStack, TerminalDirectorAssignment(masterID: "c1", stackIDs: ["c4", "c3", "c2"]))

        // 3. 副屏第 1 槽选择当前主屏 c1 -> 与主屏原子互换，原副屏 c3 升为主屏
        let swappedWithMaster = TerminalStageSlots.assignDirectorStackSlot(at: 1, configurationID: "c1", current: initial)
        XCTAssertEqual(swappedWithMaster, TerminalDirectorAssignment(masterID: "c3", stackIDs: ["c2", "c1", "c4"]))
    }

    func testTerminalSplitRatioGridScopeAndSidebarFilterPersistence() throws {
        XCTAssertEqual(TerminalSplitRatio.clamped(0.1), TerminalSplitRatio.minRatio)
        XCTAssertEqual(TerminalSplitRatio.clamped(0.9), TerminalSplitRatio.maxRatio)
        XCTAssertEqual(TerminalSplitRatio.clamped(.nan), TerminalSplitRatio.defaultRatio)
        XCTAssertEqual(TerminalSplitRatio.clamped(0.6), 0.6)

        let suiteName = "GridScopeSidebarFilterTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 网格模式默认跨工作区活跃，并持久化切换偏好
        XCTAssertEqual(TerminalGridScope.load(from: defaults), .crossWorkspaceActive)
        TerminalGridScope.currentWorkspaceAll.save(to: defaults)
        XCTAssertEqual(TerminalGridScope.load(from: defaults), .currentWorkspaceAll)

        // 侧栏筛选持久化
        XCTAssertEqual(SidebarTreeFilter.load(from: defaults), .all)
        SidebarTreeFilter.active.save(to: defaults)
        XCTAssertEqual(SidebarTreeFilter.load(from: defaults), .active)
    }

    func testSidebarKeyboardNavigatorStepsAndResolvesEnterTarget() {
        let ids = ["c1", "c2", "c3"]
        XCTAssertNil(SidebarKeyboardNavigator.stepSelection(currentID: nil, in: [], delta: 1))
        XCTAssertEqual(SidebarKeyboardNavigator.stepSelection(currentID: nil, in: ids, delta: 1), "c1")
        XCTAssertEqual(SidebarKeyboardNavigator.stepSelection(currentID: nil, in: ids, delta: -1), "c3")
        XCTAssertEqual(SidebarKeyboardNavigator.stepSelection(currentID: "c1", in: ids, delta: 1), "c2")
        XCTAssertEqual(SidebarKeyboardNavigator.stepSelection(currentID: "c3", in: ids, delta: 1), "c1")
        XCTAssertEqual(SidebarKeyboardNavigator.stepSelection(currentID: "c1", in: ids, delta: -1), "c3")

        XCTAssertEqual(SidebarKeyboardNavigator.resolvedEnterTarget(highlightedID: "c2", in: ids), "c2")
        XCTAssertEqual(SidebarKeyboardNavigator.resolvedEnterTarget(highlightedID: "stale", in: ids), "c1")
        XCTAssertEqual(SidebarKeyboardNavigator.resolvedEnterTarget(highlightedID: nil, in: ids), "c1")
        XCTAssertNil(SidebarKeyboardNavigator.resolvedEnterTarget(highlightedID: nil, in: []))
    }

    func testTerminalAutoFocusOnLaunchPolicySilentlyFocusesOnlyOnIdleTerminalCanvas() {
        // 1. 单屏空选中 / 单屏未启动非异常 -> 静默切入
        XCTAssertTrue(
            TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
                selectedRoute: .terminalStage,
                terminalStageLayout: .single,
                visibleStageConfigurationIDs: [],
                hasAnyLiveOrFailedVisibleTerminal: false,
                fullscreenConfigurationID: nil,
                fullscreenIsLiveOrFailed: false,
                launchedConfigurationID: "cfg-new"
            )
        )
        XCTAssertTrue(
            TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
                selectedRoute: .terminalStage,
                terminalStageLayout: .single,
                visibleStageConfigurationIDs: ["cfg-idle"],
                hasAnyLiveOrFailedVisibleTerminal: false,
                fullscreenConfigurationID: nil,
                fullscreenIsLiveOrFailed: false,
                launchedConfigurationID: "cfg-new"
            )
        )
        // 2. 单屏已在查看活跃或异常终端 -> 绝不打断
        XCTAssertFalse(
            TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
                selectedRoute: .terminalStage,
                terminalStageLayout: .single,
                visibleStageConfigurationIDs: ["cfg-live"],
                hasAnyLiveOrFailedVisibleTerminal: true,
                fullscreenConfigurationID: nil,
                fullscreenIsLiveOrFailed: false,
                launchedConfigurationID: "cfg-new"
            )
        )
        // 3. REV-001：双屏主槽未启动但副槽正在活跃 -> 绝不顶替副槽
        XCTAssertFalse(
            TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
                selectedRoute: .terminalStage,
                terminalStageLayout: .split,
                visibleStageConfigurationIDs: ["cfg-idle-primary", "cfg-live-secondary"],
                hasAnyLiveOrFailedVisibleTerminal: true,
                fullscreenConfigurationID: nil,
                fullscreenIsLiveOrFailed: false,
                launchedConfigurationID: "cfg-new"
            )
        )
        // 双屏两槽皆未启动且非异常 -> 允许静默切入
        XCTAssertTrue(
            TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
                selectedRoute: .terminalStage,
                terminalStageLayout: .split,
                visibleStageConfigurationIDs: ["cfg-idle-primary", "cfg-idle-secondary"],
                hasAnyLiveOrFailedVisibleTerminal: false,
                fullscreenConfigurationID: nil,
                fullscreenIsLiveOrFailed: false,
                launchedConfigurationID: "cfg-new"
            )
        )
        // 4. REV-001：导播台主槽空闲但副屏存在活跃终端 -> 绝不打断
        XCTAssertFalse(
            TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
                selectedRoute: .terminalStage,
                terminalStageLayout: .director,
                visibleStageConfigurationIDs: ["cfg-idle-master", "cfg-live-stack"],
                hasAnyLiveOrFailedVisibleTerminal: true,
                fullscreenConfigurationID: nil,
                fullscreenIsLiveOrFailed: false,
                launchedConfigurationID: "cfg-new"
            )
        )
        // 5. REV-001：网格态存在活跃卡片或已全屏活跃卡片 -> 绝不清空全屏或切工作区
        XCTAssertFalse(
            TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
                selectedRoute: .terminalStage,
                terminalStageLayout: .grid,
                visibleStageConfigurationIDs: ["cfg-live-a", "cfg-new"],
                hasAnyLiveOrFailedVisibleTerminal: true,
                fullscreenConfigurationID: nil,
                fullscreenIsLiveOrFailed: false,
                launchedConfigurationID: "cfg-new"
            )
        )
        XCTAssertFalse(
            TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
                selectedRoute: .terminalStage,
                terminalStageLayout: .grid,
                visibleStageConfigurationIDs: ["cfg-live-a"],
                hasAnyLiveOrFailedVisibleTerminal: true,
                fullscreenConfigurationID: "cfg-live-a",
                fullscreenIsLiveOrFailed: true,
                launchedConfigurationID: "cfg-new"
            )
        )
        // 6. 停在管理页 -> 绝不打断
        XCTAssertFalse(
            TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
                selectedRoute: .configurations,
                terminalStageLayout: .single,
                visibleStageConfigurationIDs: [],
                hasAnyLiveOrFailedVisibleTerminal: false,
                fullscreenConfigurationID: nil,
                fullscreenIsLiveOrFailed: false,
                launchedConfigurationID: "cfg-new"
            )
        )
    }

    func testTerminalStageSearchAndGridFullscreenPoliciesPreventGhostSearchAndCrossWorkspaceKickout() {
        // REV-002 ①：未全屏网格态严格禁入日志搜索（防幽灵搜索态）
        XCTAssertFalse(
            TerminalStageSearchPolicy.canSearchTerminalLogs(
                layout: .grid,
                fullscreenConfigurationID: nil,
                hasTerminal: true
            )
        )
        // 网格单卡全屏且存在终端 -> 允许日志搜索
        XCTAssertTrue(
            TerminalStageSearchPolicy.canSearchTerminalLogs(
                layout: .grid,
                fullscreenConfigurationID: "cfg-ws-b",
                hasTerminal: true
            )
        )
        // 无终端画布时所有布局均不允许搜索
        XCTAssertFalse(
            TerminalStageSearchPolicy.canSearchTerminalLogs(
                layout: .single,
                fullscreenConfigurationID: nil,
                hasTerminal: false
            )
        )
        XCTAssertTrue(
            TerminalStageSearchPolicy.canSearchTerminalLogs(
                layout: .split,
                fullscreenConfigurationID: nil,
                hasTerminal: true
            )
        )

        // REV-002 ②：跨工作区全屏其他工作区卡片 cfg-ws-b，不因当前工作区配置变化而被误踢出
        XCTAssertEqual(
            TerminalGridFullscreenPolicy.validatedFullscreenID(
                "cfg-ws-b",
                layout: .grid,
                gridConfigurationIDs: ["cfg-ws-a", "cfg-ws-b"],
                allConfigurationIDs: Set(["cfg-ws-a", "cfg-ws-b"])
            ),
            "cfg-ws-b"
        )
        // REV-002 ③：跨工作区全屏卡片停止并移出当前网格列表后，立即返回 nil（由调用方同步清零搜索态）
        XCTAssertNil(
            TerminalGridFullscreenPolicy.validatedFullscreenID(
                "cfg-ws-b",
                layout: .grid,
                gridConfigurationIDs: ["cfg-ws-a"],
                allConfigurationIDs: Set(["cfg-ws-a", "cfg-ws-b"])
            )
        )
        // 配置被删除后同样清零
        XCTAssertNil(
            TerminalGridFullscreenPolicy.validatedFullscreenID(
                "cfg-deleted",
                layout: .split,
                gridConfigurationIDs: [],
                allConfigurationIDs: Set(["cfg-ws-a"])
            )
        )
    }

    @MainActor
    func testFocusedCommandTargetAndTerminalCmdDownDoNotHijackTextInputs() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let rootView = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        window.contentView = rootView

        let textField = NSTextField(frame: NSRect(x: 12, y: 310, width: 220, height: 26))
        let terminalA = AdaptiveProjectRunTerminalView(frame: NSRect(x: 12, y: 20, width: 290, height: 260))
        let terminalB = AdaptiveProjectRunTerminalView(frame: NSRect(x: 320, y: 20, width: 290, height: 260))
        rootView.addSubview(textField)
        rootView.addSubview(terminalA)
        rootView.addSubview(terminalB)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        let terminalMap: [String: NSView] = ["cfg-a": terminalA, "cfg-b": terminalB]

        // REV-003 ①：未全屏网格态焦点落在卡片 B 终端 -> 精准命中 cfg-b；焦点不在任何终端 -> 返回 nil，绝不误清旧 activeStageConfiguration
        XCTAssertEqual(
            TerminalFocusedCommandTarget.resolveConfigurationID(
                firstResponder: terminalB,
                terminalViewsByConfigurationID: terminalMap,
                layout: .grid,
                fullscreenConfigurationID: nil,
                activeStageConfigurationID: "cfg-a"
            ),
            "cfg-b"
        )
        XCTAssertNil(
            TerminalFocusedCommandTarget.resolveConfigurationID(
                firstResponder: rootView,
                terminalViewsByConfigurationID: terminalMap,
                layout: .grid,
                fullscreenConfigurationID: nil,
                activeStageConfigurationID: "cfg-a"
            )
        )
        // 双屏态优先命中 firstResponder 所在槽位，未命中具体终端时回退 activeStageConfiguration
        XCTAssertEqual(
            TerminalFocusedCommandTarget.resolveConfigurationID(
                firstResponder: terminalB,
                terminalViewsByConfigurationID: terminalMap,
                layout: .split,
                fullscreenConfigurationID: nil,
                activeStageConfigurationID: "cfg-a"
            ),
            "cfg-b"
        )
        XCTAssertEqual(
            TerminalFocusedCommandTarget.resolveConfigurationID(
                firstResponder: rootView,
                terminalViewsByConfigurationID: terminalMap,
                layout: .split,
                fullscreenConfigurationID: nil,
                activeStageConfigurationID: "cfg-a"
            ),
            "cfg-a"
        )

        // REV-003 ②：`⌘↓` 仅在终端本身为 firstResponder 时触发滚底解锁，绝不劫持文本框
        terminalA.feed(text: (1...60).map { "row-\($0)\r\n" }.joined())
        terminalA.setAutoScrollLocked(true, scrollToBottomIfUnlocked: false)
        XCTAssertTrue(terminalA.isAutoScrollLocked)

        let downArrow = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let cmdDownEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: downArrow,
                charactersIgnoringModifiers: downArrow,
                isARepeat: false,
                keyCode: 125
            )
        )

        // 文本框持有焦点时：终端不得拦截 ⌘↓，也不改变滚动锁
        XCTAssertTrue(window.makeFirstResponder(textField))
        XCTAssertFalse(terminalA.performKeyEquivalent(with: cmdDownEvent))
        XCTAssertTrue(terminalA.isAutoScrollLocked)

        // 终端本身持有焦点时：⌘↓ 立即滚至底部并解除自动滚动锁
        XCTAssertTrue(window.makeFirstResponder(terminalA))
        XCTAssertTrue(terminalA.performKeyEquivalent(with: cmdDownEvent))
        XCTAssertFalse(terminalA.isAutoScrollLocked)
    }

    @MainActor
    func testFocusTerminalInMainWindowDeliversUnifiedActionWithoutImplicitShellLaunch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DevEnvFocusContract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectRecordStore(fileURL: tempDir.appendingPathComponent("project-records.json"))
        let projectsModel = ProjectsViewModel(store: store)
        let runCoordinator = ProjectRunCoordinator(projectsModel: projectsModel)
        let config = try XCTUnwrap(
            runCoordinator.createRunConfiguration(
                projectID: nil,
                name: "API Server",
                command: "echo hello",
                workingDirectory: tempDir.path,
                webURL: nil
            )
        )
        let delegate = DevEnvAppDelegate(projectsModel: projectsModel, runCoordinator: runCoordinator)
        let activationPolicy = NSApplication.shared.activationPolicy()
        defer { NSApplication.shared.setActivationPolicy(activationPolicy) }

        var received: [Notification] = []
        let cancellable = NotificationCenter.default.publisher(for: .devEnvStatusBarAction)
            .filter { $0.userInfo?["configurationID"] as? String == config.id }
            .sink { received.append($0) }
        defer { cancellable.cancel() }

        delegate.connectMainWindow {}
        delegate.focusTerminalInMainWindow(configurationID: config.id, openInspector: true)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }

        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first?.userInfo?["action"] as? String, DevEnvStatusBarAction.focusTerminal.rawValue)
        XCTAssertEqual(received.first?.userInfo?["configurationID"] as? String, config.id)
        XCTAssertEqual(received.first?.userInfo?["openInspector"] as? Bool, true)
        XCTAssertNil(
            runCoordinator.session(for: config.id),
            "DEC-001: 聚焦未启动配置到终端舞台不得隐式拉起空闲 Shell"
        )
    }

    // MARK: - Task-ProjectSplit-005（DEC-019）：管理页左右分栏布局、独立持久化与分隔条护栏单测

    func testManagementSplitPaneLayoutDefaultsAndClampingAcrossNormalNarrowAndExtremeWidths() {
        let projects = ManagementSplitPaneLayout.projects
        let runs = ManagementSplitPaneLayout.runConfigurations

        // 1. 常规与宽屏默认宽度（项目页 44% 钳制 400..640；运行配置页 45% 钳制 420..680）
        XCTAssertEqual(projects.resolvedDetailWidth(storedWidth: nil, totalWidth: 1200), 528, accuracy: 0.001)
        XCTAssertEqual(projects.resolvedDetailWidth(storedWidth: nil, totalWidth: 2000), 640, accuracy: 0.001)
        XCTAssertEqual(runs.resolvedDetailWidth(storedWidth: nil, totalWidth: 1200), 540, accuracy: 0.001)
        XCTAssertEqual(runs.resolvedDetailWidth(storedWidth: nil, totalWidth: 2000), 680, accuracy: 0.001)

        // 2. 1020pt 窄窗（280pt 最大侧栏 -> 主区 740pt；244pt 理想侧栏 -> 主区 776pt）
        XCTAssertEqual(projects.resolvedDetailWidth(storedWidth: nil, totalWidth: 740), 400, accuracy: 0.001)
        XCTAssertEqual(projects.clampedDetailWidth(100, totalWidth: 740), 360, accuracy: 0.001)
        XCTAssertEqual(projects.clampedDetailWidth(900, totalWidth: 740), 414, accuracy: 0.001)
        XCTAssertEqual(740 - projects.clampedDetailWidth(900, totalWidth: 740) - projects.handleWidth, 320, accuracy: 0.001)

        XCTAssertEqual(runs.resolvedDetailWidth(storedWidth: nil, totalWidth: 776), 410, accuracy: 0.001)
        XCTAssertEqual(776 - runs.resolvedDetailWidth(storedWidth: nil, totalWidth: 776) - runs.handleWidth, 360, accuracy: 0.001)
        XCTAssertEqual(runs.resolvedDetailWidth(storedWidth: nil, totalWidth: 740), 380, accuracy: 0.001)
        XCTAssertEqual(runs.clampedDetailWidth(100, totalWidth: 740), 380, accuracy: 0.001)
        XCTAssertEqual(runs.clampedDetailWidth(900, totalWidth: 740), 380, accuracy: 0.001)

        // 3. 极端/退化容器宽度与非法输入：绝不越界或产出 NaN/负值
        for layout in [projects, runs] {
            XCTAssertEqual(layout.resolvedDetailWidth(storedWidth: 500, totalWidth: 0), 0)
            XCTAssertEqual(layout.resolvedDetailWidth(storedWidth: 500, totalWidth: -20), 0)
            XCTAssertEqual(layout.resolvedDetailWidth(storedWidth: 500, totalWidth: .nan), 0)
            XCTAssertEqual(layout.resolvedDetailWidth(storedWidth: 500, totalWidth: .infinity), 0)

            let tinyTotal: CGFloat = 200
            let tinyDetail = layout.resolvedDetailWidth(storedWidth: 500, totalWidth: tinyTotal)
            XCTAssertEqual(tinyDetail, tinyTotal - layout.handleWidth, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(tinyTotal - tinyDetail - layout.handleWidth, 0)

            XCTAssertEqual(
                layout.resolvedDetailWidth(storedWidth: .nan, totalWidth: 1200),
                layout.resolvedDetailWidth(storedWidth: nil, totalWidth: 1200),
                accuracy: 0.001
            )
            XCTAssertEqual(
                layout.resolvedDetailWidth(storedWidth: -50, totalWidth: 1200),
                layout.resolvedDetailWidth(storedWidth: nil, totalWidth: 1200),
                accuracy: 0.001
            )
            XCTAssertEqual(
                layout.resolvedDetailWidth(storedWidth: .infinity, totalWidth: 1200),
                layout.resolvedDetailWidth(storedWidth: nil, totalWidth: 1200),
                accuracy: 0.001
            )
        }
    }

    func testManagementSplitPaneLayoutPersistsAndClearsIndependentlyWithInvalidFallback() throws {
        let suiteName = "ManagementSplitPaneLayoutTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let projects = ManagementSplitPaneLayout.projects
        let runs = ManagementSplitPaneLayout.runConfigurations
        XCTAssertNotEqual(projects.storageKey, runs.storageKey)

        // 默认无记录
        XCTAssertNil(projects.loadStoredDetailWidth(from: defaults))
        XCTAssertNil(runs.loadStoredDetailWidth(from: defaults))

        // 独立写入互不干扰
        projects.saveDetailWidth(488, to: defaults)
        runs.saveDetailWidth(612, to: defaults)
        XCTAssertEqual(projects.loadStoredDetailWidth(from: defaults) ?? -1, 488, accuracy: 0.001)
        XCTAssertEqual(runs.loadStoredDetailWidth(from: defaults) ?? -1, 612, accuracy: 0.001)

        // 双击还原（保存 nil）仅清除对应页面记录，保留另一页面
        projects.saveDetailWidth(nil, to: defaults)
        XCTAssertNil(projects.loadStoredDetailWidth(from: defaults))
        XCTAssertEqual(runs.loadStoredDetailWidth(from: defaults) ?? -1, 612, accuracy: 0.001)

        // 非法持久化值（0、负数、非数字字符串、布尔、NaN、Infinity）均安全回退为 nil
        for invalidValue: Any in [0.0, -120.0, "not-a-width", true, Double.nan, Double.infinity] {
            defaults.set(invalidValue, forKey: projects.storageKey)
            XCTAssertNil(
                projects.loadStoredDetailWidth(from: defaults),
                "非法持久化值 \(invalidValue) 应安全回退为 nil"
            )
        }

        // 保存非正/非有限值也应清除 key
        runs.saveDetailWidth(0, to: defaults)
        XCTAssertNil(runs.loadStoredDetailWidth(from: defaults))
        runs.saveDetailWidth(520, to: defaults)
        runs.saveDetailWidth(.nan, to: defaults)
        XCTAssertNil(runs.loadStoredDetailWidth(from: defaults))
    }

    @MainActor
    func testManagementSplitHandleInstallsWindowFillDoubleClickGuard() throws {
        var committed: CGFloat? = 480
        let handle = ManagementSplitHandle(
            layout: .projects,
            totalWidth: 1000,
            storedDetailWidth: Binding(get: { committed }, set: { committed = $0 }),
            accessibilityLabelText: "调整项目列表与详情的宽度",
            helpText: "左右拖动调整项目列表与详情宽度，双击还原默认比例"
        ) { committed = $0 }
        .frame(width: ManagementSplitPaneLayout.projects.handleWidth, height: 400)

        let host = NSHostingController(rootView: handle)
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 20, height: 400))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        func containsExclusionMarker(in view: NSView) -> Bool {
            if view is WindowFillInteractiveRegionView { return true }
            return view.subviews.contains(where: containsExclusionMarker(in:))
        }

        let contentView = try XCTUnwrap(window.contentView)
        XCTAssertTrue(
            containsExclusionMarker(in: contentView),
            "ManagementSplitHandle 必须挂载 blocksWindowFillDoubleClick 护栏标记"
        )
    }

    func testTerminalStageHeaderDensityResolvesSingleAndDirectorMasterThresholds() {
        // 1. 单屏主顶栏（DEC-004: A）：宽幅全中文、中宽次要按钮收纯图标、极窄账号一并收纯图标
        XCTAssertEqual(TerminalStageHeaderDensity.singleHeader(for: 1200), .regular)
        XCTAssertEqual(TerminalStageHeaderDensity.singleHeader(for: 1036), .regular)
        XCTAssertEqual(TerminalStageHeaderDensity.singleHeader(for: 1000), .regular)
        XCTAssertTrue(TerminalStageHeaderDensity.singleHeader(for: 1000).showsSecondaryLabels)
        XCTAssertTrue(TerminalStageHeaderDensity.singleHeader(for: 1000).showsAccountLabel)
        XCTAssertTrue(TerminalStageHeaderDensity.singleHeaderShowsPrimaryRunLabel(for: 1000))

        XCTAssertEqual(TerminalStageHeaderDensity.singleHeader(for: 999), .compact)
        XCTAssertEqual(TerminalStageHeaderDensity.singleHeader(for: 780), .compact)
        XCTAssertFalse(TerminalStageHeaderDensity.singleHeader(for: 840).showsSecondaryLabels)
        XCTAssertTrue(TerminalStageHeaderDensity.singleHeader(for: 840).showsAccountLabel)
        XCTAssertTrue(TerminalStageHeaderDensity.singleHeaderShowsPrimaryRunLabel(for: 780))

        // 1020pt 最小窗口 + 244pt 侧栏 -> 776pt 落入 minimal，账号收为图标但主启停仍保留文字
        XCTAssertEqual(TerminalStageHeaderDensity.singleHeader(for: 776), .minimal)
        XCTAssertFalse(TerminalStageHeaderDensity.singleHeader(for: 776).showsSecondaryLabels)
        XCTAssertFalse(TerminalStageHeaderDensity.singleHeader(for: 776).showsAccountLabel)
        XCTAssertTrue(TerminalStageHeaderDensity.singleHeaderShowsPrimaryRunLabel(for: 680))
        XCTAssertFalse(TerminalStageHeaderDensity.singleHeaderShowsPrimaryRunLabel(for: 679))

        // 非法或极端宽度安全回退
        XCTAssertEqual(TerminalStageHeaderDensity.singleHeader(for: .infinity), .regular)
        XCTAssertTrue(TerminalStageHeaderDensity.singleHeaderShowsPrimaryRunLabel(for: .infinity))
        for degenerate: CGFloat in [0, -10, .nan, -.infinity] {
            XCTAssertEqual(TerminalStageHeaderDensity.singleHeader(for: degenerate), .minimal)
            XCTAssertFalse(TerminalStageHeaderDensity.singleHeaderShowsPrimaryRunLabel(for: degenerate))
        }

        // 2. 导播台主屏卡片头（DEC-004: A）：四档严格单调分级
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 800), .regular)
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 680), .regular)
        XCTAssertTrue(TerminalStageHeaderDensity.directorMaster(for: 680).showsSecondaryLabels)
        XCTAssertTrue(TerminalStageHeaderDensity.directorMaster(for: 680).showsPrimaryRunLabel)
        XCTAssertTrue(TerminalStageHeaderDensity.directorMaster(for: 680).showsStatusBadge)
        XCTAssertFalse(TerminalStageHeaderDensity.directorMaster(for: 680).collapsesUtilityActionsIntoMenu)
        XCTAssertFalse(TerminalStageHeaderDensity.directorMaster(for: 680).collapsesAllSecondaryActionsIntoMenu)

        // 默认/中宽导播台主屏（~510-623pt）：次要按钮（打开网页/跟随/搜日志）收为纯图标，保留主启停文字与状态胶囊
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 679), .compact)
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 520), .compact)
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 450), .compact)
        XCTAssertFalse(TerminalStageHeaderDensity.directorMaster(for: 520).showsSecondaryLabels)
        XCTAssertTrue(TerminalStageHeaderDensity.directorMaster(for: 520).showsPrimaryRunLabel)
        XCTAssertTrue(TerminalStageHeaderDensity.directorMaster(for: 520).showsStatusBadge)
        XCTAssertFalse(TerminalStageHeaderDensity.directorMaster(for: 520).collapsesUtilityActionsIntoMenu)

        // 展开 288pt Inspector 抽屉（~418pt）：主启停转图标、状态胶囊转圆点、复制/清空收进 ⋯
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 449), .tight)
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 418), .tight)
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 340), .tight)
        XCTAssertFalse(TerminalStageHeaderDensity.directorMaster(for: 418).showsPrimaryRunLabel)
        XCTAssertFalse(TerminalStageHeaderDensity.directorMaster(for: 418).showsStatusBadge)
        XCTAssertTrue(TerminalStageHeaderDensity.directorMaster(for: 418).collapsesUtilityActionsIntoMenu)
        XCTAssertFalse(TerminalStageHeaderDensity.directorMaster(for: 418).collapsesAllSecondaryActionsIntoMenu)

        // 最小窗口 + 侧栏 + Inspector（< 340pt）：所有次要操作收进 ⋯ 防溢出裁剪
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 339), .minimal)
        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: 178), .minimal)
        XCTAssertTrue(TerminalStageHeaderDensity.directorMaster(for: 178).collapsesAllSecondaryActionsIntoMenu)
        XCTAssertTrue(TerminalStageHeaderDensity.directorMaster(for: 178).collapsesUtilityActionsIntoMenu)

        XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: .infinity), .regular)
        for degenerate: CGFloat in [0, -1, .nan, -.infinity] {
            XCTAssertEqual(TerminalStageHeaderDensity.directorMaster(for: degenerate), .minimal)
        }
    }

    func testTerminalStageHeaderDensityResolvesDirectorStackAndSplitPanePolicies() {
        // 1. 导播台副屏「推入主屏」（DEC-005: A）
        // 常态（未启动，无端口/异常徽标）：即使最小 300pt 副屏也完整显示「推入主屏」
        XCTAssertTrue(
            TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                cardWidth: 300,
                hasSupplementalBadge: false,
                showsRestartButton: false
            )
        )
        // 仅运行中带重启按钮（无端口/异常）：300pt 仍完整显示「推入主屏」
        XCTAssertTrue(
            TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                cardWidth: 300,
                hasSupplementalBadge: false,
                showsRestartButton: true
            )
        )
        // 仅带端口/异常徽标（无重启按钮）：300pt 仍完整显示「推入主屏」
        XCTAssertTrue(
            TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                cardWidth: 300,
                hasSupplementalBadge: true,
                showsRestartButton: false
            )
        )
        // 拥挤态：窄副屏（< 360pt）同时叠加端口/异常/就绪徽标 + 重启按钮 -> 收折为 ⇄ 纯图标
        XCTAssertFalse(
            TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                cardWidth: 300,
                hasSupplementalBadge: true,
                showsRestartButton: true
            )
        )
        XCTAssertFalse(
            TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                cardWidth: 359,
                hasSupplementalBadge: true,
                showsRestartButton: true
            )
        )
        // 宽副屏（≥ 360pt）即使叠加端口/异常 + 重启也能完整展示「推入主屏」
        XCTAssertTrue(
            TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                cardWidth: 360,
                hasSupplementalBadge: true,
                showsRestartButton: true
            )
        )
        XCTAssertTrue(
            TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                cardWidth: 420,
                hasSupplementalBadge: true,
                showsRestartButton: true
            )
        )
        // 极端窄度（< 260pt）与非法输入兜底收折为图标
        XCTAssertFalse(
            TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                cardWidth: 259,
                hasSupplementalBadge: false,
                showsRestartButton: false
            )
        )
        XCTAssertTrue(
            TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                cardWidth: .infinity,
                hasSupplementalBadge: true,
                showsRestartButton: true
            )
        )
        for degenerate: CGFloat in [0, -20, .nan, -.infinity] {
            XCTAssertFalse(
                TerminalStageHeaderDensity.directorStackShowsPromoteLabel(
                    cardWidth: degenerate,
                    hasSupplementalBadge: false,
                    showsRestartButton: false
                )
            )
        }

        // 2. 双屏窗格拖窄时的次要图标收折
        XCTAssertFalse(TerminalStageHeaderDensity.splitPaneCollapsesSecondaryActions(paneWidth: 480))
        XCTAssertFalse(TerminalStageHeaderDensity.splitPaneCollapsesSecondaryActions(paneWidth: 320))
        XCTAssertTrue(TerminalStageHeaderDensity.splitPaneCollapsesSecondaryActions(paneWidth: 319))
        XCTAssertTrue(TerminalStageHeaderDensity.splitPaneCollapsesSecondaryActions(paneWidth: 192))
        XCTAssertFalse(TerminalStageHeaderDensity.splitPaneCollapsesSecondaryActions(paneWidth: .infinity))
        for degenerate: CGFloat in [0, -10, .nan, -.infinity] {
            XCTAssertTrue(TerminalStageHeaderDensity.splitPaneCollapsesSecondaryActions(paneWidth: degenerate))
        }
    }

    @MainActor
    func testStageHeaderWidthReaderDecouplesMeasurementFromFixedSizeContentAndReachesSub680Tier() throws {
        var reportedWidths: [CGFloat] = []
        var measuredHeaderSize: CGSize = .zero
        let view = StageHeaderWidthReader(height: 46, initialWidth: 1036) { width in
            let _ = reportedWidths.append(width)
            HStack(spacing: 8) {
                Text("极窄单屏顶栏标题")
                    .lineLimit(1)
                Spacer(minLength: 0)
                Color.clear
                    .frame(width: 720, height: 27)
                    .fixedSize(horizontal: true, vertical: false)
                    .blocksWindowFillDoubleClick()
            }
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            measuredHeaderSize = size
        }
        .frame(width: 620)

        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 620, height: 46))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        let contentView = try XCTUnwrap(window.contentView)
        // 不得被内部 720pt 的 fixedSize 子内容向外撑大
        XCTAssertEqual(contentView.bounds.width, 620, accuracy: 1.0)
        XCTAssertEqual(contentView.bounds.height, 46, accuracy: 1.0)
        XCTAssertEqual(measuredHeaderSize.width, 620, accuracy: 1.0)
        XCTAssertEqual(measuredHeaderSize.height, 46, accuracy: 1.0)
        // 真实测量直达父容器 620pt（使 < 680pt 档位真实可达）
        let lastWidth = try XCTUnwrap(reportedWidths.last)
        XCTAssertEqual(lastWidth, 620, accuracy: 1.0)
        XCTAssertEqual(TerminalStageHeaderDensity.singleHeader(for: lastWidth), .minimal)
        XCTAssertFalse(TerminalStageHeaderDensity.singleHeaderShowsPrimaryRunLabel(for: lastWidth))

        // 内部交互区的 blocksWindowFillDoubleClick 护栏保持生效
        func containsExclusionMarker(in view: NSView) -> Bool {
            if view is WindowFillInteractiveRegionView { return true }
            return view.subviews.contains(where: containsExclusionMarker(in:))
        }
        XCTAssertTrue(
            containsExclusionMarker(in: contentView),
            "StageHeaderWidthReader overlay 内的 blocksWindowFillDoubleClick 护栏必须保持生效"
        )
    }
}
