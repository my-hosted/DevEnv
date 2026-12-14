import Foundation

/// 主区顶层路由（DEC-010 / DEC-014）：默认直达终端舞台，低频管理视图全幅展开。
enum MainRoute: String, Hashable, CaseIterable, Sendable {
    case terminalStage
    case configurations
    case projects
    case accounts
    case activeRuns
    case portOccupancy
    case settings

    var title: String {
        switch self {
        case .terminalStage: "终端舞台"
        case .configurations: "运行配置"
        case .projects: "项目"
        case .accounts: "关联账号"
        case .activeRuns: "全部运行中"
        case .portOccupancy: "端口占用"
        case .settings: "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .terminalStage: "terminal"
        case .configurations: "slider.horizontal.3"
        case .projects: "folder"
        case .accounts: "person.2"
        case .activeRuns: "waveform.path.ecg"
        case .portOccupancy: "network"
        case .settings: "gearshape"
        }
    }

    var isWorkspaceScoped: Bool {
        self == .configurations || self == .projects || self == .accounts
    }

    var isManagementRoute: Bool {
        self != .terminalStage
    }
}

/// 侧栏折叠态顶栏管理页下拉切换器的分组定义（DEC-004: A）。
struct ManagementRouteGroup: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let isWorkspaceScoped: Bool
    let routes: [MainRoute]
}

/// 全幅管理页顶栏导航与作用域策略（DEC-003 / DEC-004）。
/// 展开态由侧栏底部 2×2 承担唯一路由职责，顶栏仅展示静态页面标题（工作区页附工作区切换器）；
/// 侧栏折叠态（`.detailOnly`）时，全部 6 个管理页的顶栏标题升级为分组下拉切换器，实现零重复且一步可达。
enum ManagementTopBarNavigation {
    static let workspaceGroup = ManagementRouteGroup(
        id: "workspace",
        title: "工作区管理",
        isWorkspaceScoped: true,
        routes: [.configurations, .projects, .accounts]
    )

    static let globalGroup = ManagementRouteGroup(
        id: "global",
        title: "全局视图",
        isWorkspaceScoped: false,
        routes: [.activeRuns, .portOccupancy, .settings]
    )

    static let routeGroups: [ManagementRouteGroup] = [workspaceGroup, globalGroup]

    static func showsCollapsedRouteSwitcher(for route: MainRoute, isSidebarCollapsed: Bool) -> Bool {
        isSidebarCollapsed && route.isManagementRoute
    }

    static func showsWorkspaceContext(for route: MainRoute) -> Bool {
        route.isWorkspaceScoped
    }
}

/// 终端舞台四态布局模式（DEC-011: A）：单屏 / 双屏 / 导播台(主+副) / 网格，默认单屏并持久化偏好。
enum TerminalStageLayout: String, CaseIterable, Sendable {
    case single
    case split
    case director
    case grid

    static let storageKey = "terminalStageLayout"

    var title: String {
        switch self {
        case .single: "单屏"
        case .split: "双屏"
        case .director: "导播台"
        case .grid: "网格"
        }
    }

    var systemImage: String {
        switch self {
        case .single: "rectangle"
        case .split: "rectangle.split.2x1"
        case .director: "rectangle.rightthird.inset.filled"
        case .grid: "square.grid.2x2"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .single
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// 网格模式展示作用域（DEC-012: A）：默认展示「跨工作区活跃终端」，支持一键切回「当前工作区全部」。
enum TerminalGridScope: String, CaseIterable, Sendable {
    case crossWorkspaceActive
    case currentWorkspaceAll

    static let storageKey = "terminalGridScope"

    var title: String {
        switch self {
        case .crossWorkspaceActive: "全部活跃"
        case .currentWorkspaceAll: "当前工作区"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .crossWorkspaceActive
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// 左侧工作区服务树筛选模式。
enum SidebarTreeFilter: String, CaseIterable, Sendable {
    case active
    case all

    static let storageKey = "sidebarTreeFilter"

    var title: String {
        switch self {
        case .active: "活跃终端"
        case .all: "全部"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .all
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// 左侧栏 `⌘P` 快速定位搜索的键盘导航状态机（DEC-012: A）。
enum SidebarKeyboardNavigator {
    static func stepSelection(currentID: String?, in orderedIDs: [String], delta: Int) -> String? {
        guard !orderedIDs.isEmpty else { return nil }
        guard let currentID, let currentIndex = orderedIDs.firstIndex(of: currentID) else {
            return delta >= 0 ? orderedIDs.first : orderedIDs.last
        }
        let count = orderedIDs.count
        let nextIndex = (currentIndex + delta % count + count) % count
        return orderedIDs[nextIndex]
    }

    static func resolvedEnterTarget(highlightedID: String?, in orderedIDs: [String]) -> String? {
        if let highlightedID, orderedIDs.contains(highlightedID) {
            return highlightedID
        }
        return orderedIDs.first
    }
}

/// 主窗口后台静默承接新启动会话的策略（DEC-001: A / REV-001）：
/// 当 CLI/外部触发启动新服务时，仅当主窗口当前停留在终端舞台且当前全部可见槽位/卡片均无活跃或异常终端
/// （含双屏左右两槽、导播台主副槽、网格卡片及全屏卡片）时才静默切入，绝不打断用户正在查看的活跃/异常终端或管理页。
enum TerminalAutoFocusOnLaunchPolicy {
    static func shouldSilentlyFocusLaunchedTerminal(
        selectedRoute: MainRoute,
        terminalStageLayout: TerminalStageLayout,
        visibleStageConfigurationIDs: [String],
        hasAnyLiveOrFailedVisibleTerminal: Bool,
        fullscreenConfigurationID: String?,
        fullscreenIsLiveOrFailed: Bool,
        launchedConfigurationID: String
    ) -> Bool {
        guard selectedRoute == .terminalStage else { return false }
        if fullscreenConfigurationID != nil && fullscreenIsLiveOrFailed {
            return false
        }
        if hasAnyLiveOrFailedVisibleTerminal {
            return false
        }
        if terminalStageLayout == .grid {
            return !visibleStageConfigurationIDs.contains(launchedConfigurationID)
                && fullscreenConfigurationID == nil
        }
        if visibleStageConfigurationIDs.first == launchedConfigurationID {
            return false
        }
        return true
    }
}

struct WorkspaceTreeEntry: Identifiable, Equatable {
    var id: String { configuration.id }
    let configuration: ProjectRunConfiguration
    let state: ProjectRunSessionState
    let hasFailure: Bool
    let ports: [Int]
    let projectTitle: String?

    var isLiveOrFailed: Bool { state.isLive || hasFailure }
}

struct WorkspaceTreeSection: Identifiable, Equatable {
    var id: String { workspace.id }
    let workspace: Workspace
    let entries: [WorkspaceTreeEntry]
    let totalConfigurationCount: Int
    let runningCount: Int
    let readyCount: Int
    let failedCount: Int
}

struct WorkspaceTreeSnapshot: Equatable {
    let sections: [WorkspaceTreeSection]
    let activeTotalCount: Int
    let allTotalCount: Int
    let totalRunningCount: Int
    let totalReadyCount: Int
    let totalFailedCount: Int
}

enum WorkspaceTreeProjection {
    static func build(
        workspaces: [Workspace],
        configurations: [ProjectRunConfiguration],
        projectsByID: [String: ProjectRecord],
        stateForConfig: (String) -> ProjectRunSessionState,
        hasFailureForConfig: (String) -> Bool,
        portsForConfig: (String) -> [Int],
        filter: SidebarTreeFilter,
        query: String
    ) -> WorkspaceTreeSnapshot {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var configsByWorkspace: [String: [ProjectRunConfiguration]] = [:]
        for config in configurations {
            configsByWorkspace[config.workspaceID, default: []].append(config)
        }

        var sections: [WorkspaceTreeSection] = []
        var activeTotal = 0
        var allTotal = 0
        var totalRunning = 0
        var totalReady = 0
        var totalFailed = 0

        for workspace in workspaces {
            let wsConfigs = configsByWorkspace[workspace.id] ?? []
            allTotal += wsConfigs.count

            var wsRunning = 0
            var wsReady = 0
            var wsFailed = 0
            var entries: [WorkspaceTreeEntry] = []

            for config in wsConfigs {
                let state = stateForConfig(config.id)
                let hasFailure = hasFailureForConfig(config.id)
                let ports = portsForConfig(config.id)
                let project = config.projectID.flatMap { projectsByID[$0] }
                let projectTitle = project?.title ?? (config.projectID == nil ? nil : config.missingProjectTitle)

                if state == .running { wsRunning += 1 }
                if state == .ready { wsReady += 1 }
                if hasFailure { wsFailed += 1 }
                if state.isLive || hasFailure { activeTotal += 1 }

                if filter == .active, !(state.isLive || hasFailure) {
                    continue
                }
                if !trimmedQuery.isEmpty {
                    let workspaceMatched = workspace.name.localizedCaseInsensitiveContains(trimmedQuery)
                    let configMatched = RunSearchMatcher.matches(
                        config,
                        searchText: trimmedQuery,
                        projectTitle: projectTitle ?? "",
                        projectPath: project?.path ?? config.deletedProjectPath ?? "",
                        ports: ports
                    )
                    if !workspaceMatched && !configMatched {
                        continue
                    }
                }

                entries.append(
                    WorkspaceTreeEntry(
                        configuration: config,
                        state: state,
                        hasFailure: hasFailure,
                        ports: ports,
                        projectTitle: projectTitle
                    )
                )
            }

            entries.sort { lhs, rhs in
                if lhs.hasFailure != rhs.hasFailure { return lhs.hasFailure }
                let lhsRank = sortRank(lhs.state)
                let rhsRank = sortRank(rhs.state)
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return lhs.configuration.name.localizedStandardCompare(rhs.configuration.name) == .orderedAscending
            }

            totalRunning += wsRunning
            totalReady += wsReady
            totalFailed += wsFailed

            // 在「活跃终端」或搜索模式下隐藏无匹配项的工作区；在「全部」且无搜索词时保留空工作区以便创建/管理
            if !entries.isEmpty || (filter == .all && trimmedQuery.isEmpty) {
                sections.append(
                    WorkspaceTreeSection(
                        workspace: workspace,
                        entries: entries,
                        totalConfigurationCount: wsConfigs.count,
                        runningCount: wsRunning,
                        readyCount: wsReady,
                        failedCount: wsFailed
                    )
                )
            }
        }

        return WorkspaceTreeSnapshot(
            sections: sections,
            activeTotalCount: activeTotal,
            allTotalCount: allTotal,
            totalRunningCount: totalRunning,
            totalReadyCount: totalReady,
            totalFailedCount: totalFailed
        )
    }

    /// 决定终端舞台当前聚焦的配置 ID：优先保留有效选中项，其次取首个活跃会话，最后取当前工作区或全局首个配置。
    static func resolveFocusedConfigurationID(
        currentSelection: String?,
        currentWorkspaceID: String,
        allConfigurations: [ProjectRunConfiguration],
        isLiveOrFailed: (String) -> Bool
    ) -> String? {
        if let currentSelection, allConfigurations.contains(where: { $0.id == currentSelection }) {
            return currentSelection
        }
        let workspaceConfigs = allConfigurations.filter { $0.workspaceID == currentWorkspaceID }
        if let liveInWorkspace = workspaceConfigs.first(where: { isLiveOrFailed($0.id) }) {
            return liveInWorkspace.id
        }
        if let liveAnywhere = allConfigurations.first(where: { isLiveOrFailed($0.id) }) {
            return liveAnywhere.id
        }
        return workspaceConfigs.first?.id ?? allConfigurations.first?.id
    }

    /// 当前工作区保存的运行配置数（与项目、关联账号磁贴口径保持一致）。
    static func currentWorkspaceConfigurationCount(
        in configurations: [ProjectRunConfiguration],
        workspaceID: String
    ) -> Int {
        configurations.count { $0.workspaceID == workspaceID }
    }

    private static func sortRank(_ state: ProjectRunSessionState) -> Int {
        switch state {
        case .running: 0
        case .starting, .restarting: 1
        case .ready: 2
        case .stopping, .stopFailed, .restartFailed, .launchFailed: 3
        case .exited, .stopped: 4
        case .inactive: 5
        }
    }
}

/// 窗口顶栏与侧栏首行的交通灯安全边距计算（REV-001 / DEC-017）。
/// 展开态侧栏的 `[◫ 收起]` 与折叠态右侧顶栏的 `[◫ 展开]` 共用同一 `trafficLightsClearance`，确保原地切换零跳动。
enum WindowChromeLayout {
    static let topBarHeight: CGFloat = 46
    static let trafficLightsClearance: CGFloat = 78

    static func topBarLeadingPadding(
        isDetailOnly: Bool,
        isFullScreen: Bool,
        baseLeading: CGFloat = 14
    ) -> CGFloat {
        (isDetailOnly && !isFullScreen) ? max(baseLeading, trafficLightsClearance) : baseLeading
    }

    static func sidebarHeaderLeadingPadding(
        isFullScreen: Bool,
        baseLeading: CGFloat = 12
    ) -> CGFloat {
        isFullScreen ? baseLeading : max(baseLeading, trafficLightsClearance)
    }
}

/// 管理页跳转与工作区同步的纯状态决策（REV-004）：
/// 当设置页存在未保存修改且目标路由需要离开设置页时，必须先拦截确认，绝不提前改写 `selectedWorkspaceID`。
enum RouteWorkspaceTransitionResult: Equatable, Sendable {
    case promptUnsavedSettings(pendingRoute: MainRoute, pendingWorkspaceID: String?)
    case applyImmediately(route: MainRoute, workspaceID: String?, routeChanged: Bool)
}

enum RouteWorkspaceTransition {
    static func resolve(
        currentRoute: MainRoute,
        hasUnsavedSettings: Bool,
        targetRoute: MainRoute,
        targetWorkspaceID: String?
    ) -> RouteWorkspaceTransitionResult {
        if currentRoute == .settings, hasUnsavedSettings, targetRoute != .settings {
            return .promptUnsavedSettings(
                pendingRoute: targetRoute,
                pendingWorkspaceID: targetWorkspaceID
            )
        }
        return .applyImmediately(
            route: targetRoute,
            workspaceID: targetWorkspaceID,
            routeChanged: targetRoute != currentRoute
        )
    }
}

/// 跨视图网格拖拽重排辅助（REV-002）：接收当前视图显式有序 ID，同时保留被筛选隐藏的同工作区配置顺序，避免截断 `runTileOrder`。
enum WorkspaceTileOrderHelper {
    static func reordering(
        _ draggedID: String,
        onto targetID: String,
        after: Bool,
        visibleOrder: [String],
        storedOrder: [String],
        allWorkspaceIDs: [String]
    ) -> [String] {
        guard draggedID != targetID,
              visibleOrder.contains(draggedID),
              visibleOrder.contains(targetID) else {
            return storedOrder
        }
        let validSet = Set(allWorkspaceIDs)
        var merged: [String] = []
        var seen: Set<String> = []
        for id in storedOrder where validSet.contains(id) && seen.insert(id).inserted {
            merged.append(id)
        }
        for id in visibleOrder where validSet.contains(id) && seen.insert(id).inserted {
            merged.append(id)
        }
        for id in allWorkspaceIDs where seen.insert(id).inserted {
            merged.append(id)
        }
        return RunTileOrder.moving(draggedID, to: targetID, after: after, in: merged)
    }
}

/// 管理页左右分栏（左列表 + 右详情）的纯布局计算与独立持久化辅助（DEC-019）。
struct ManagementSplitPaneLayout: Equatable, Sendable {
    let storageKey: String
    let handleWidth: CGFloat
    let minimumListWidth: CGFloat
    let minimumDetailWidth: CGFloat
    let defaultDetailRatio: CGFloat
    let defaultDetailMinimumWidth: CGFloat
    let defaultDetailMaximumWidth: CGFloat

    static let runConfigurations = Self(
        storageKey: "runConfigurationDetailWidth",
        handleWidth: 6,
        minimumListWidth: 360,
        minimumDetailWidth: 380,
        defaultDetailRatio: 0.45,
        defaultDetailMinimumWidth: 420,
        defaultDetailMaximumWidth: 680
    )

    static let projects = Self(
        storageKey: "projectDetailWidth",
        handleWidth: 6,
        minimumListWidth: 320,
        minimumDetailWidth: 360,
        defaultDetailRatio: 0.44,
        defaultDetailMinimumWidth: 400,
        defaultDetailMaximumWidth: 640
    )

    func defaultDetailWidth(totalWidth: CGFloat) -> CGFloat {
        guard totalWidth.isFinite, totalWidth > 0 else { return 0 }
        return min(max(totalWidth * defaultDetailRatio, defaultDetailMinimumWidth), defaultDetailMaximumWidth)
    }

    func resolvedDetailWidth(storedWidth: CGFloat?, totalWidth: CGFloat) -> CGFloat {
        let proposed: CGFloat
        if let storedWidth, storedWidth.isFinite, storedWidth > 0 {
            proposed = storedWidth
        } else {
            proposed = defaultDetailWidth(totalWidth: totalWidth)
        }
        return clampedDetailWidth(proposed, totalWidth: totalWidth)
    }

    func clampedDetailWidth(_ proposed: CGFloat, totalWidth: CGFloat) -> CGFloat {
        guard totalWidth.isFinite else { return 0 }
        let usableWidth = max(0, totalWidth - handleWidth)
        guard usableWidth > 0 else { return 0 }
        let fallback = defaultDetailWidth(totalWidth: totalWidth)
        let candidate = (proposed.isFinite && proposed > 0) ? proposed : fallback
        let effectiveMinimum = min(minimumDetailWidth, usableWidth)
        let effectiveMaximum = max(effectiveMinimum, usableWidth - minimumListWidth)
        return min(max(candidate, effectiveMinimum), effectiveMaximum)
    }

    func loadStoredDetailWidth(from defaults: UserDefaults = .standard) -> CGFloat? {
        guard let number = defaults.object(forKey: storageKey) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        let value = CGFloat(number.doubleValue)
        guard value.isFinite, value > 0 else { return nil }
        return value
    }

    func saveDetailWidth(_ width: CGFloat?, to defaults: UserDefaults = .standard) {
        guard let width, width.isFinite, width > 0 else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        defaults.set(Double(width), forKey: storageKey)
    }
}
