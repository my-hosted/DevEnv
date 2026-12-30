import AppKit
import Combine
import Foundation

/// 状态栏按钮点击事件的状态机判定（REV-001）：
/// 避免 `.transient` Popover 在 `mouseDown` 刚关闭后被同一次点击重入重新打开。
enum StatusBarClickDecision: Equatable, Sendable {
    case openPopover
    case closePopover
    case ignoreReentry
    case showContextMenu
}

struct StatusBarClickActionPolicy: Equatable, Sendable {
    static let defaultReentrySuppressionInterval: TimeInterval = 0.15

    static func decide(
        isSecondaryClick: Bool,
        isPopoverShown: Bool,
        eventNumber: Int?,
        lastAutoDismissEventNumber: Int?,
        elapsedSinceAutoDismiss: TimeInterval?,
        reentrySuppressionInterval: TimeInterval = defaultReentrySuppressionInterval
    ) -> StatusBarClickDecision {
        if isSecondaryClick {
            return .showContextMenu
        }
        if isPopoverShown {
            return .closePopover
        }
        if let eventNumber, eventNumber != 0, eventNumber == lastAutoDismissEventNumber {
            return .ignoreReentry
        }
        if let elapsedSinceAutoDismiss,
           elapsedSinceAutoDismiss >= 0,
           elapsedSinceAutoDismiss < reentrySuppressionInterval {
            return .ignoreReentry
        }
        return .openPopover
    }

    /// 仅对 AppKit 支持 `eventNumber` 的鼠标点击事件安全读取事件号，
    /// 避免对 `keyDown` / `appKitDefined` / `scrollWheel` 等非鼠标事件调用 `-[NSEvent eventNumber]`
    /// 触发 `NSInternalInconsistencyException`。
    static func mouseEventNumber(from event: NSEvent?) -> Int? {
        guard let event else { return nil }
        switch event.type {
        case .leftMouseDown, .leftMouseUp,
             .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp:
            return event.eventNumber
        default:
            return nil
        }
    }

    /// 状态栏 Popover 窗口必须具备的全屏 Space 展示集合行为（Task-BarFullScreen-004）：
    /// - `.fullScreenAuxiliary` 允许 `.regular` 激活策略下的 `_NSPopoverWindow` 呈现在其他应用的原生全屏 Space 上；
    /// - `.transient` 令浮窗在 Mission Control 中隐藏、不作为常规受管窗口参与排布；
    /// - 严禁加入 `.moveToActiveSpace`（macOS 26/27 实测会导致 `_NSPopoverWindow` 直接不可见）。
    static let requiredPopoverWindowCollectionBehavior: NSWindow.CollectionBehavior = [
        .fullScreenAuxiliary,
        .transient,
    ]

    static func normalizedPopoverWindowCollectionBehavior(
        _ existing: NSWindow.CollectionBehavior
    ) -> NSWindow.CollectionBehavior {
        existing.union(requiredPopoverWindowCollectionBehavior).subtracting(.moveToActiveSpace)
    }

    /// 展开 Popover 时是否激活应用（REV-002 / Task-BarFullScreen-004）：
    /// 仅在无可见且无最小化主窗口（状态栏常驻 `.accessory` 态）时激活应用以赋予面板完整键盘焦点；
    /// 若主窗口已打开或已最小化（应用处于 `.regular` 策略），绝不调用 `activate`，
    /// 避免把主窗口强拉到前景或在其他应用原生全屏 Space 下触发系统切回桌面。
    static func shouldActivateApplicationForPopover(
        hasVisibleMainWindow: Bool,
        hasMiniaturizedMainWindow: Bool = false
    ) -> Bool {
        !hasVisibleMainWindow && !hasMiniaturizedMainWindow
    }

    /// 右键菜单临时宿主 `NSPanel` 必须具备的全屏 Space 集合行为（Task-BarRightClick-006）：
    /// macOS 27 下 `.regular` 策略进程的原生 `NSMenu`（普通 `NSWindow` + `_NSGlassEffectWindow`）
    /// 会被 WindowServer 路由到桌面 Space；挂载到带 `.nonactivatingPanel` 与此集合行为的透明 `NSPanel` 后，
    /// WindowServer 会将菜单窗口链一同拉入当前外部全屏 Space，且严禁 `.moveToActiveSpace`。
    static let contextMenuHostPanelCollectionBehavior: NSWindow.CollectionBehavior = [
        .fullScreenAuxiliary,
        .transient,
        .ignoresCycle,
    ]

    static func normalizedContextMenuHostPanelCollectionBehavior(
        _ existing: NSWindow.CollectionBehavior
    ) -> NSWindow.CollectionBehavior {
        existing.union(contextMenuHostPanelCollectionBehavior).subtracting(.moveToActiveSpace)
    }

    /// 为被宿主 `NSPanel` 纳管的原生顶层菜单窗口补齐 `.fullScreenAuxiliary` 并剔除 `.moveToActiveSpace`，
    /// 同时保留其原有 `.canJoinAllSpaces` / `.stationary` / `.ignoresCycle` 位，避免打断菜单 tracking。
    static func normalizedContextMenuWindowCollectionBehavior(
        _ existing: NSWindow.CollectionBehavior
    ) -> NSWindow.CollectionBehavior {
        existing.union(.fullScreenAuxiliary).subtracting(.moveToActiveSpace)
    }

    /// 菜单栏折叠态（anchorWindow 高度 <= 0）拦截保护，避免 `NSMenu.popUp` 偏置到屏幕左下角。
    static func canPresentContextMenu(anchorWindowFrame: NSRect?) -> Bool {
        guard let anchorWindowFrame else { return false }
        return anchorWindowFrame.height > 0
    }

    /// 在目标屏幕内定位 `1×1` 透明宿主面板，使其落在被点击菜单栏按钮所属屏幕的当前活跃 Space。
    static func contextMenuHostPanelFrame(
        anchorWindowFrame: NSRect,
        screenFrame: NSRect,
        mouseLocation: NSPoint
    ) -> NSRect {
        let minX = screenFrame.minX + 1
        let maxX = max(minX, screenFrame.maxX - 2)
        let minY = screenFrame.minY + 1
        let maxY = max(minY, screenFrame.maxY - 2)

        let rawX: CGFloat
        let rawY: CGFloat
        if anchorWindowFrame.height > 0, screenFrame.intersects(anchorWindowFrame) {
            rawX = anchorWindowFrame.midX
            rawY = anchorWindowFrame.minY - 2
        } else {
            rawX = mouseLocation.x
            rawY = screenFrame.maxY - 36
        }

        return NSRect(
            x: min(max(rawX, minX), maxX),
            y: min(max(rawY, minY), maxY),
            width: 1,
            height: 1
        )
    }

    static func contextMenuPopUpOrigin(buttonBounds: NSRect, isFlipped: Bool) -> NSPoint {
        NSPoint(x: 0, y: isFlipped ? buttonBounds.maxY + 4 : -4)
    }

    /// 纯公开 AppKit 特征筛选原生顶层菜单窗口索引（零私有 API / 零私有类名硬编码）：
    /// 优先选中本次弹出新出现的顶层无标题非面板窗口；若系统复用了缓存窗口，回退匹配
    /// 同时具备 `.canJoinAllSpaces` 与 `.ignoresCycle` 的顶层无标题非面板窗口。
    static func selectTopLevelContextMenuWindowIndex(
        from descriptors: [StatusBarMenuWindowDescriptor]
    ) -> Int? {
        let eligibleIndices = descriptors.indices.filter { index in
            let item = descriptors[index]
            return !item.isHostPanel
                && !item.isAnchorButtonWindow
                && !item.hasParent
                && !item.isPanel
                && !item.isTitled
        }
        if let newlyCreated = eligibleIndices.first(where: { descriptors[$0].isNewlyCreated }) {
            return newlyCreated
        }
        return eligibleIndices.first { index in
            let cb = descriptors[index].collectionBehavior
            return cb.contains(.canJoinAllSpaces) && cb.contains(.ignoresCycle)
        }
    }
}

/// 用于筛选原生右键菜单顶层窗口的公开 AppKit 窗口特征快照。
struct StatusBarMenuWindowDescriptor: Equatable, Sendable {
    let isNewlyCreated: Bool
    let isHostPanel: Bool
    let isAnchorButtonWindow: Bool
    let hasParent: Bool
    let isPanel: Bool
    let isTitled: Bool
    let collectionBehavior: NSWindow.CollectionBehavior
}

/// 顶部 macOS 菜单条图标（`NSStatusBarButton`）的轻量状态投影（DEC-006: A）。
/// 严格消费 `ProjectRunCoordinator.sessionSummary`，状态不变时跳过按钮重绘以保证关闭态零开销。
struct StatusBarIconState: Equatable, Sendable {
    let runningCount: Int
    let readyCount: Int
    let exceptionalCount: Int

    var showsRunningCount: Bool { runningCount > 0 }
    var showsFailureDot: Bool { exceptionalCount > 0 }
    var isIdle: Bool { runningCount == 0 && readyCount == 0 && exceptionalCount == 0 }

    /// 紧凑状态摘要文案，用于右键原生菜单信息行与 Tooltip，严格区分运行中 / 终端就绪 / 异常。
    var compactSummaryText: String {
        var parts: [String] = []
        if runningCount > 0 { parts.append("\(runningCount) 个运行中") }
        if readyCount > 0 { parts.append("\(readyCount) 个就绪") }
        if exceptionalCount > 0 { parts.append("\(exceptionalCount) 个异常") }
        return parts.isEmpty ? "0 个运行中" : parts.joined(separator: " · ")
    }

    var toolTip: String {
        isIdle ? "DevEnv" : "DevEnv · \(compactSummaryText)"
    }

    static func from(summary: ProjectRunSessionSummary) -> Self {
        StatusBarIconState(
            runningCount: summary.running,
            readyCount: summary.ready,
            exceptionalCount: summary.exceptional
        )
    }
}

/// 状态栏面板顶部筛选胶囊（DEC-003: A）：
/// 独立于主窗口 `projectsModel.document.selectedWorkspaceID`，切换筛选绝不污染主窗口当前工作区。
enum StatusBarScopeFilter: Hashable, Sendable {
    case allActive
    case workspace(String)

    var workspaceID: String? {
        switch self {
        case .allActive: nil
        case let .workspace(id): id
        }
    }
}

/// 顶部工作区筛选胶囊栏的横向滚动几何投影，用于驱动左右边缘渐隐与溢出边界判定。
struct StatusBarScopeScrollMetrics: Equatable, Sendable {
    static let overflowTolerance: CGFloat = 1

    var offsetX: CGFloat = 0
    var contentWidth: CGFloat = 0
    var containerWidth: CGFloat = 0

    var maxOffsetX: CGFloat {
        max(contentWidth - containerWidth, 0)
    }

    var isScrollable: Bool {
        maxOffsetX > Self.overflowTolerance
    }

    var canScrollLeading: Bool {
        isScrollable && offsetX > Self.overflowTolerance
    }

    var canScrollTrailing: Bool {
        isScrollable && offsetX < maxOffsetX - Self.overflowTolerance
    }

    func clampedOffsetX(_ proposed: CGFloat) -> CGFloat {
        min(max(proposed, 0), maxOffsetX)
    }
}

/// 胶囊栏滚轮横滚映射策略：
/// - 仅将胶囊栏内纯垂直滚轮事件（普通鼠标或平滑鼠标无水平位移）映射为横向 `origin.x` 增量；
/// - 带有效水平位移的事件（如触控板双指横滑、横向滚轮或 Shift+滚轮）返回 `nil` 直通交由原生 `NSScrollView`。
struct StatusBarScopeWheelScrollPolicy: Equatable, Sendable {
    static let horizontalPassthroughThreshold: CGFloat = 0.5
    static let discreteLineStep: CGFloat = 12

    static func horizontalOriginDelta(
        scrollingDeltaX: CGFloat,
        scrollingDeltaY: CGFloat,
        hasPreciseScrollingDeltas: Bool,
        maxOffsetX: CGFloat
    ) -> CGFloat? {
        guard maxOffsetX > StatusBarScopeScrollMetrics.overflowTolerance else { return nil }
        guard abs(scrollingDeltaX) < horizontalPassthroughThreshold else { return nil }
        guard scrollingDeltaY != 0 else { return nil }

        let scale: CGFloat = hasPreciseScrollingDeltas ? 1 : discreteLineStep
        return -scrollingDeltaY * scale
    }
}

enum StatusBarScopeDragAction: Equatable, Sendable {
    case passThrough
    case pan(targetOriginX: CGFloat)
    case cancelButtonClick
}

/// 胶囊栏按住左键左右拖动平移状态机：
/// - 未溢出或位移未达阈值（4pt）时透传事件，保证正常点击胶囊零延迟；
/// - 超过阈值后直接驱动横向平移，松手时返回 `.cancelButtonClick` 防止误触切换工作区。
struct StatusBarScopeDragPanState: Equatable, Sendable {
    static let dragThreshold: CGFloat = 4

    private(set) var isTracking = false
    private(set) var isDragging = false
    private(set) var startPointerX: CGFloat = 0
    private(set) var startOriginX: CGFloat = 0

    mutating func beginTracking(pointerX: CGFloat, currentOriginX: CGFloat, maxOffsetX: CGFloat) {
        guard maxOffsetX > StatusBarScopeScrollMetrics.overflowTolerance else {
            reset()
            return
        }
        isTracking = true
        isDragging = false
        startPointerX = pointerX
        startOriginX = currentOriginX
    }

    mutating func handleDrag(pointerX: CGFloat, maxOffsetX: CGFloat) -> StatusBarScopeDragAction {
        guard isTracking else { return .passThrough }
        guard maxOffsetX > StatusBarScopeScrollMetrics.overflowTolerance else {
            reset()
            return .passThrough
        }

        let deltaX = pointerX - startPointerX
        if !isDragging {
            guard abs(deltaX) >= Self.dragThreshold else {
                return .passThrough
            }
            isDragging = true
        }

        let proposed = startOriginX - deltaX
        let clamped = min(max(proposed, 0), maxOffsetX)
        return .pan(targetOriginX: clamped)
    }

    mutating func endTracking() -> StatusBarScopeDragAction {
        guard isTracking else { return .passThrough }
        let wasDragging = isDragging
        reset()
        return wasDragging ? .cancelButtonClick : .passThrough
    }

    mutating func reset() {
        isTracking = false
        isDragging = false
        startPointerX = 0
        startOriginX = 0
    }
}

/// 状态栏单条服务行的主操作意图（DEC-004: A）。
enum StatusBarPrimaryAction: Equatable, Sendable {
    case start
    case stop
    case disabled
}

struct StatusBarServiceEntry: Identifiable, Equatable {
    var id: String { configuration.id }
    let configuration: ProjectRunConfiguration
    let workspaceID: String
    let workspaceName: String
    let projectTitle: String?
    let state: ProjectRunSessionState
    let hasFailure: Bool
    let failureMessage: String?
    let ports: [Int]
    let commandSummary: String
    let canStart: Bool
    let canRestart: Bool
    let canStop: Bool
    let canCloseTerminal: Bool
    let hasWebURL: Bool
    let canOpenWebPage: Bool

    var isLiveOrFailed: Bool { state.isLive || hasFailure }

    var primaryAction: StatusBarPrimaryAction {
        if !configuration.isEnabled && !state.isLive {
            return .disabled
        }
        if state.isLive && state != .ready {
            return .stop
        }
        return canStart ? .start : .disabled
    }
}

struct StatusBarWorkspaceCapsule: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let totalCount: Int
    let runningCount: Int
    let readyCount: Int
    let failedCount: Int
    let accountCount: Int

    var activeOrFailedCount: Int { runningCount + readyCount + failedCount }
}

struct StatusBarBatchSummary: Equatable, Sendable {
    let scopeWorkspaceID: String?
    let scopeTitle: String
    let startCandidateCount: Int
    let requiresStartConfirmation: Bool
    let canStop: Bool
    let canCloseAllReady: Bool

    var startTitle: String {
        let base = scopeWorkspaceID == nil ? "全部启动" : "启动全部"
        guard startCandidateCount > 0 else { return base }
        if requiresStartConfirmation {
            return "\(base) (\(startCandidateCount))…"
        }
        return "\(base) (\(startCandidateCount))"
    }

    var stopTitle: String {
        if canCloseAllReady {
            return scopeWorkspaceID == nil ? "关闭全部终端" : "关闭工作区终端"
        }
        return scopeWorkspaceID == nil ? "全部停止" : "停止工作区"
    }
}

struct StatusBarAccountGroup: Identifiable, Equatable {
    var id: String { workspace.id }
    let workspace: Workspace
    let accounts: [WorkspaceAccount]
}

struct StatusBarSnapshot: Equatable {
    let effectiveScope: StatusBarScopeFilter
    let summary: ProjectRunSessionSummary
    let iconState: StatusBarIconState
    let workspaces: [StatusBarWorkspaceCapsule]
    let entries: [StatusBarServiceEntry]
    /// 当处于 `.allActive`、无搜索词且全部工作区均无活跃/异常服务时，回退展示可一键启动的已保存配置。
    let isShowingIdleFallbackInAllActive: Bool
    let totalActiveOrFailedCount: Int
    let totalConfigurationCount: Int
    let batchSummary: StatusBarBatchSummary
    let accountGroups: [StatusBarAccountGroup]
    let totalAccountCountInScope: Int
}

/// 纯值状态栏数据投影（与主窗口 `Run Session Summary` / `RunSearchMatcher` / `Run Listener Binding` 口径同源）。
enum StatusBarProjection {
    @MainActor
    static func build(
        projectsModel: ProjectsViewModel,
        runCoordinator: ProjectRunCoordinator,
        selectedScope: StatusBarScopeFilter,
        searchText: String
    ) -> StatusBarSnapshot {
        let workspaces = projectsModel.document.workspaces
        let workspaceByID = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
        let effectiveScope: StatusBarScopeFilter = switch selectedScope {
        case .allActive:
            .allActive
        case let .workspace(id):
            workspaceByID[id] != nil ? .workspace(id) : .allActive
        }

        let allConfigurations = runCoordinator.runConfigurations()
        let projectsByID = Dictionary(uniqueKeysWithValues: projectsModel.records.map { ($0.id, $0) })
        let deletingConfigIDs = runCoordinator.activeDeletion?.configurationIDs ?? []
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        var configsByWorkspace: [String: [ProjectRunConfiguration]] = [:]
        for config in allConfigurations {
            configsByWorkspace[config.workspaceID, default: []].append(config)
        }

        var capsules: [StatusBarWorkspaceCapsule] = []
        var allEntries: [StatusBarServiceEntry] = []
        var activeOrFailedTotal = 0

        for workspace in workspaces {
            let wsConfigs = configsByWorkspace[workspace.id] ?? []
            var wsRunning = 0
            var wsReady = 0
            var wsFailed = 0

            for config in wsConfigs {
                let session = runCoordinator.session(for: config.id)
                let state = session?.state ?? .inactive
                let failureMessage = session?.failureMessage
                let hasFailure = failureMessage != nil || state.summaryCategory == .exceptional
                let ports = runCoordinator.listeningPorts(for: config.id)
                let project = config.projectID.flatMap { projectsByID[$0] }
                let projectTitle = project?.title ?? (config.projectID == nil ? nil : config.missingProjectTitle)

                if hasFailure {
                    wsFailed += 1
                } else if state.summaryCategory == .running {
                    wsRunning += 1
                } else if state == .ready {
                    wsReady += 1
                }
                if state.isLive || hasFailure {
                    activeOrFailedTotal += 1
                }

                let command = session?.currentExecution?.command ?? config.command
                let normalizedCommand = command
                    .split(whereSeparator: { $0.isNewline })
                    .joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let isClosing = session?.isClosing == true
                let isDeleting = deletingConfigIDs.contains(config.id)
                let canStart = !isDeleting && runCoordinator.canStartBatch(in: [config]) && !isClosing
                let canRestart = !isDeleting
                    && config.isEnabled
                    && state.canRestart
                    && !isClosing
                    && !(config.projectID != nil && project == nil)
                    && project?.availability.isUnavailable != true
                let canStop = state.isLive && !isClosing
                let canCloseTerminal = state == .ready && !isClosing

                allEntries.append(
                    StatusBarServiceEntry(
                        configuration: config,
                        workspaceID: workspace.id,
                        workspaceName: workspace.name,
                        projectTitle: projectTitle,
                        state: state,
                        hasFailure: hasFailure,
                        failureMessage: failureMessage,
                        ports: ports,
                        commandSummary: normalizedCommand,
                        canStart: canStart,
                        canRestart: canRestart,
                        canStop: canStop,
                        canCloseTerminal: canCloseTerminal,
                        hasWebURL: config.webURL?.isEmpty == false,
                        canOpenWebPage: runCoordinator.canOpenWebPage(for: config)
                    )
                )
            }

            capsules.append(
                StatusBarWorkspaceCapsule(
                    id: workspace.id,
                    name: workspace.name,
                    totalCount: wsConfigs.count,
                    runningCount: wsRunning,
                    readyCount: wsReady,
                    failedCount: wsFailed,
                    accountCount: workspace.accounts.count
                )
            )
        }

        let queryTokens = RunSearchMatcher.tokens(from: trimmedQuery)
        let matchesQuery: (StatusBarServiceEntry) -> Bool = { entry in
            guard !queryTokens.isEmpty else { return true }
            let project = entry.configuration.projectID.flatMap { projectsByID[$0] }
            let projectTitle = entry.projectTitle ?? ""
            let projectPath = project?.path ?? entry.configuration.deletedProjectPath ?? ""
            // 按 token 维度执行多词 AND 匹配，支持「工作区名 + 服务关键词/端口」组合查询（REV-005）。
            return queryTokens.allSatisfy { token in
                if entry.workspaceName.localizedCaseInsensitiveContains(token) {
                    return true
                }
                return RunSearchMatcher.matches(
                    entry.configuration,
                    searchText: token,
                    projectTitle: projectTitle,
                    projectPath: projectPath,
                    ports: entry.ports
                )
            }
        }

        var isShowingIdleFallback = false
        var filteredEntries: [StatusBarServiceEntry]

        switch effectiveScope {
        case .allActive:
            if !trimmedQuery.isEmpty {
                // 搜索态跨全部工作区匹配所有配置，便于直接一键启动或定位未运行服务。
                filteredEntries = allEntries.filter(matchesQuery)
            } else {
                let activeEntries = allEntries.filter(\.isLiveOrFailed)
                if !activeEntries.isEmpty {
                    filteredEntries = activeEntries
                } else if !allEntries.isEmpty {
                    // 无活跃/异常服务时直接展示可启动配置，避免用户启动服务前多点一次工作区切换。
                    isShowingIdleFallback = true
                    filteredEntries = allEntries
                } else {
                    filteredEntries = []
                }
            }
        case let .workspace(workspaceID):
            filteredEntries = allEntries.filter { $0.workspaceID == workspaceID && matchesQuery($0) }
        }

        filteredEntries.sort(by: compareEntries)

        let batchScopeConfigs: [ProjectRunConfiguration]
        let batchScopeTitle: String
        switch effectiveScope {
        case .allActive:
            batchScopeConfigs = allConfigurations
            batchScopeTitle = "全部工作区"
        case let .workspace(workspaceID):
            batchScopeConfigs = configsByWorkspace[workspaceID] ?? []
            batchScopeTitle = workspaceByID[workspaceID]?.name ?? "工作区"
        }

        let startCandidateCount = runCoordinator.batchStartCandidates(in: batchScopeConfigs).count
        let batchSummary = StatusBarBatchSummary(
            scopeWorkspaceID: effectiveScope.workspaceID,
            scopeTitle: batchScopeTitle,
            startCandidateCount: startCandidateCount,
            requiresStartConfirmation: startCandidateCount > ProjectRunCoordinator.batchStartConfirmationThreshold,
            canStop: runCoordinator.canStopBatch(in: batchScopeConfigs),
            canCloseAllReady: runCoordinator.canCloseBatch(in: batchScopeConfigs)
        )

        let activeWorkspaceIDs = Set(allEntries.filter(\.isLiveOrFailed).map(\.workspaceID))
        let accountGroups: [StatusBarAccountGroup]
        switch effectiveScope {
        case .allActive:
            accountGroups = workspaces
                .filter { !$0.accounts.isEmpty }
                .sorted { lhs, rhs in
                    let lhsActive = activeWorkspaceIDs.contains(lhs.id)
                    let rhsActive = activeWorkspaceIDs.contains(rhs.id)
                    if lhsActive != rhsActive { return lhsActive }
                    let lhsSelected = lhs.id == projectsModel.document.selectedWorkspaceID
                    let rhsSelected = rhs.id == projectsModel.document.selectedWorkspaceID
                    if lhsSelected != rhsSelected { return lhsSelected }
                    return false
                }
                .map { StatusBarAccountGroup(workspace: $0, accounts: $0.accounts) }
        case let .workspace(workspaceID):
            if let ws = workspaceByID[workspaceID], !ws.accounts.isEmpty {
                accountGroups = [StatusBarAccountGroup(workspace: ws, accounts: ws.accounts)]
            } else {
                accountGroups = []
            }
        }

        let summary = runCoordinator.sessionSummary
        return StatusBarSnapshot(
            effectiveScope: effectiveScope,
            summary: summary,
            iconState: StatusBarIconState.from(summary: summary),
            workspaces: capsules,
            entries: filteredEntries,
            isShowingIdleFallbackInAllActive: isShowingIdleFallback,
            totalActiveOrFailedCount: activeOrFailedTotal,
            totalConfigurationCount: allConfigurations.count,
            batchSummary: batchSummary,
            accountGroups: accountGroups,
            totalAccountCountInScope: accountGroups.reduce(0) { $0 + $1.accounts.count }
        )
    }

    private static func compareEntries(_ lhs: StatusBarServiceEntry, _ rhs: StatusBarServiceEntry) -> Bool {
        if lhs.hasFailure != rhs.hasFailure { return lhs.hasFailure }
        let lhsRank = sortRank(lhs)
        let rhsRank = sortRank(rhs)
        if lhsRank != rhsRank { return lhsRank < rhsRank }
        if lhs.workspaceName != rhs.workspaceName {
            return lhs.workspaceName.localizedStandardCompare(rhs.workspaceName) == .orderedAscending
        }
        return lhs.configuration.name.localizedStandardCompare(rhs.configuration.name) == .orderedAscending
    }

    private static func sortRank(_ entry: StatusBarServiceEntry) -> Int {
        if !entry.configuration.isEnabled && !entry.state.isLive { return 6 }
        switch entry.state {
        case .running: return 0
        case .starting, .restarting: return 1
        case .stopping, .stopFailed, .restartFailed, .launchFailed: return 2
        case .ready: return 3
        case .exited, .stopped: return 4
        case .inactive: return 5
        }
    }
}

/// 状态栏一键操作面板的状态与动作控制器（DEC-001 ~ DEC-007）。
/// 仅在 Popover 展示期间由 SwiftUI 视图挂载观察；Popover 关闭时自动清零明文密码显隐与未确认的批量意图。
@MainActor
final class StatusBarPanelModel: ObservableObject {
    let projectsModel: ProjectsViewModel
    let runCoordinator: ProjectRunCoordinator

    @Published var selectedScope: StatusBarScopeFilter = .allActive
    @Published var searchText = ""
    @Published var isShowingAccounts = false
    @Published private(set) var revealedAccountIDs: Set<String> = []
    @Published private(set) var pendingInlineBatchStart: ProjectRunBatchIntent?
    @Published private(set) var pendingInlineBatchStartScopeTitle: String?
    @Published private(set) var transientFeedbackMessage: String?

    var onFocusTerminal: (String, Bool) -> Void
    var onShowConfiguration: (String) -> Void
    var onOpenMainRoute: (MainRoute, String?) -> Void
    var onOpenMainWindow: () -> Void
    var onCheckForUpdates: () -> Void
    var onQuitApp: () -> Void
    var onClosePopover: () -> Void
    var copyToPasteboard: (String) -> Void
    var openURL: (URL) -> Bool

    private var feedbackGeneration = UUID()

    init(
        projectsModel: ProjectsViewModel,
        runCoordinator: ProjectRunCoordinator,
        onFocusTerminal: @escaping (String, Bool) -> Void = { _, _ in },
        onShowConfiguration: @escaping (String) -> Void = { _ in },
        onOpenMainRoute: @escaping (MainRoute, String?) -> Void = { _, _ in },
        onOpenMainWindow: @escaping () -> Void = {},
        onCheckForUpdates: @escaping () -> Void = {},
        onQuitApp: @escaping () -> Void = {},
        onClosePopover: @escaping () -> Void = {},
        copyToPasteboard: @escaping (String) -> Void = { value in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        },
        openURL: @escaping (URL) -> Bool = { url in
            NSWorkspace.shared.open(url)
        }
    ) {
        self.projectsModel = projectsModel
        self.runCoordinator = runCoordinator
        self.onFocusTerminal = onFocusTerminal
        self.onShowConfiguration = onShowConfiguration
        self.onOpenMainRoute = onOpenMainRoute
        self.onOpenMainWindow = onOpenMainWindow
        self.onCheckForUpdates = onCheckForUpdates
        self.onQuitApp = onQuitApp
        self.onClosePopover = onClosePopover
        self.copyToPasteboard = copyToPasteboard
        self.openURL = openURL
    }

    var pendingInlineBatchStartSummary: ProjectRunBatchStartSummary? {
        guard let intent = pendingInlineBatchStart else { return nil }
        let names = intent.startRequests.map(\.configuration.name)
        let previewLimit = 6
        let preview = Array(names.prefix(previewLimit))
        return ProjectRunBatchStartSummary(
            totalCount: names.count,
            previewNames: preview,
            remainingCount: max(names.count - preview.count, 0)
        )
    }

    func snapshot() -> StatusBarSnapshot {
        StatusBarProjection.build(
            projectsModel: projectsModel,
            runCoordinator: runCoordinator,
            selectedScope: selectedScope,
            searchText: searchText
        )
    }

    func selectScope(_ scope: StatusBarScopeFilter) {
        guard selectedScope != scope else { return }
        selectedScope = scope
        // 切离工作区/视图范围时强制清零已展开的明文密码（REV-003 / DEC-007）。
        revealedAccountIDs.removeAll()
        pendingInlineBatchStart = nil
        pendingInlineBatchStartScopeTitle = nil
    }

    func toggleAccountsView() {
        isShowingAccounts.toggle()
        if !isShowingAccounts {
            revealedAccountIDs.removeAll()
        }
    }

    func setShowingAccounts(_ showing: Bool) {
        guard isShowingAccounts != showing else { return }
        isShowingAccounts = showing
        if !showing {
            revealedAccountIDs.removeAll()
        }
    }

    func toggleRevealAccountPassword(_ accountID: String) {
        if revealedAccountIDs.contains(accountID) {
            revealedAccountIDs.remove(accountID)
        } else {
            revealedAccountIDs.insert(accountID)
        }
    }

    func copySecret(_ value: String, feedback: String) {
        copyToPasteboard(value)
        showTransientFeedback(feedback)
    }

    func copyPort(_ port: Int) {
        let value = formattedPort(port)
        copyToPasteboard(value)
        showTransientFeedback("已复制端口 \(value)")
    }

    func copyLocalURL(forPort port: Int) {
        let value = "http://localhost:\(formattedPort(port))"
        copyToPasteboard(value)
        showTransientFeedback("已复制 \(value)")
    }

    func openLocalPort(_ port: Int) {
        guard let url = URL(string: "http://localhost:\(formattedPort(port))") else { return }
        if openURL(url) {
            onClosePopover()
        }
    }

    func openAccountLoginURL(_ loginURL: String) {
        guard let url = projectRunBrowserURL(loginURL) else { return }
        if openURL(url) {
            onClosePopover()
        }
    }

    func startConfiguration(_ configurationID: String) {
        guard runCoordinator.activeDeletion?.configurationIDs.contains(configurationID) != true,
              let configuration = runCoordinator.runConfigurations().first(where: { $0.id == configurationID }),
              runCoordinator.canStartBatch(in: [configuration]),
              runCoordinator.session(for: configuration.id)?.isClosing != true else { return }
        _ = runCoordinator.run(configuration, project: configuration.associatedProject(in: projectsModel.records))
    }

    func stopConfiguration(_ configurationID: String) {
        guard let session = runCoordinator.session(for: configurationID),
              session.state.isLive,
              !session.isClosing else { return }
        runCoordinator.stopOrCloseTerminal(configurationID: configurationID)
    }

    func closeReadyTerminal(_ configurationID: String) {
        guard let session = runCoordinator.session(for: configurationID),
              session.state == .ready,
              !session.isClosing else { return }
        runCoordinator.closeTerminal(configurationID: configurationID)
    }

    func restartConfiguration(_ configurationID: String) {
        guard runCoordinator.activeDeletion?.configurationIDs.contains(configurationID) != true,
              let configuration = runCoordinator.runConfigurations().first(where: { $0.id == configurationID }) else {
            return
        }
        runCoordinator.restart(configuration, project: configuration.associatedProject(in: projectsModel.records))
    }

    func openWebPage(_ configurationID: String) {
        guard let configuration = runCoordinator.runConfigurations().first(where: { $0.id == configurationID }) else {
            return
        }
        if runCoordinator.openWebPage(for: configuration) {
            onClosePopover()
        }
    }

    func copyWebURL(_ configurationID: String) {
        guard let address = runCoordinator.runConfigurations().first(where: { $0.id == configurationID })?.webURL,
              !address.isEmpty else { return }
        copyToPasteboard(address)
        showTransientFeedback("已复制网页地址")
    }

    func focusTerminal(_ configurationID: String, openInspector: Bool = false) {
        onClosePopover()
        onFocusTerminal(configurationID, openInspector)
    }

    func showConfigurationDetail(_ configurationID: String) {
        onClosePopover()
        onShowConfiguration(configurationID)
    }

    func openMainRoute(_ route: MainRoute, workspaceID: String? = nil) {
        onClosePopover()
        onOpenMainRoute(route, workspaceID)
    }

    func openMainWindow() {
        onClosePopover()
        onOpenMainWindow()
    }

    func checkForUpdates() {
        onClosePopover()
        onCheckForUpdates()
    }

    func quitApp() {
        onClosePopover()
        onQuitApp()
    }

    /// DEC-005: A：状态栏触发批量启动——`<=5` 直接静默提交；`>5` 保留冻结意图在 Popover 内联确认，绝不强弹主窗口。
    func requestBatchStart(workspaceID: String? = nil) {
        guard runCoordinator.activeDeletion == nil else { return }
        let scope = runCoordinator.runConfigurations(workspaceID: workspaceID)
        guard runCoordinator.canStartBatch(in: scope) else { return }
        let intent = runCoordinator.makeBatchStartIntent(in: scope)
        guard !intent.startRequests.isEmpty else { return }

        if intent.startRequests.count > ProjectRunCoordinator.batchStartConfirmationThreshold {
            pendingInlineBatchStart = intent
            if let workspaceID,
               let ws = projectsModel.document.workspaces.first(where: { $0.id == workspaceID }) {
                pendingInlineBatchStartScopeTitle = ws.name
            } else {
                pendingInlineBatchStartScopeTitle = "全部工作区"
            }
            return
        }
        pendingInlineBatchStart = nil
        pendingInlineBatchStartScopeTitle = nil
        runCoordinator.submitBatchStart(intent)
    }

    func confirmInlineBatchStart() {
        guard runCoordinator.activeDeletion == nil,
              let intent = pendingInlineBatchStart else {
            cancelInlineBatchStart()
            return
        }
        pendingInlineBatchStart = nil
        pendingInlineBatchStartScopeTitle = nil
        runCoordinator.submitBatchStart(intent)
    }

    func cancelInlineBatchStart() {
        pendingInlineBatchStart = nil
        pendingInlineBatchStartScopeTitle = nil
    }

    func requestBatchStop(workspaceID: String? = nil) {
        let scope = runCoordinator.runConfigurations(workspaceID: workspaceID)
        guard runCoordinator.canStopBatch(in: scope) else { return }
        runCoordinator.stopBatch(in: scope, closeReadyTerminals: true)
    }

    /// Popover 打开时仅在存在活动会话时按需触发一次轻量端口刷新（零后台轮询护栏）。
    func handlePopoverDidOpen() {
        if runCoordinator.hasActivePortTrackingSessions {
            runCoordinator.refreshListeningPorts()
        }
    }

    /// Popover 开始关闭时立即清理敏感状态（明文密码显隐与未确认批量意图），避免淡出期间残留明文（REV-005）。
    func clearSensitiveStateForClosing() {
        revealedAccountIDs.removeAll()
        cancelInlineBatchStart()
        transientFeedbackMessage = nil
        feedbackGeneration = UUID()
    }

    /// Popover 关闭完成时重置全部瞬态状态（DEC-007 / DEC-005 / REV-005）。
    func handlePopoverDidClose() {
        clearSensitiveStateForClosing()
        isShowingAccounts = false
        searchText = ""
    }

    private func showTransientFeedback(_ message: String) {
        let token = UUID()
        feedbackGeneration = token
        transientFeedbackMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.feedbackGeneration == token else { return }
            self.transientFeedbackMessage = nil
        }
    }
}
