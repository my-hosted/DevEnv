import Foundation

/// 主区顶层路由（DEC-010 / DEC-014）：默认直达终端舞台，低频管理视图全幅展开。
enum MainRoute: Hashable, CaseIterable, Sendable {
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

/// 左侧工作区服务树筛选模式。
enum SidebarTreeFilter: String, CaseIterable, Sendable {
    case active
    case all

    var title: String {
        switch self {
        case .active: "活跃终端"
        case .all: "全部"
        }
    }
}

/// 侧栏顶部的 AI 控制面与 SKILL 极克制状态徽标投影。
enum AIControlBadgeState: Equatable, Sendable {
    case ready(summary: String)
    case attention(title: String, summary: String)
    case disabled(summary: String)

    var title: String {
        switch self {
        case .ready: "AI 就绪"
        case let .attention(title, _): title
        case .disabled: "AI 已停用"
        }
    }

    var summary: String {
        switch self {
        case let .ready(summary), let .attention(_, summary), let .disabled(summary):
            summary
        }
    }

    static func evaluate(
        localControlEnabled: Bool,
        localControlListening: Bool,
        localControlError: String?,
        skillPrimaryState: SkillPrimaryState,
        skillHasAnyConflict: Bool,
        linkedAgentCount: Int
    ) -> Self {
        if let localControlError, !localControlError.isEmpty {
            return .attention(title: "AI 异常", summary: "本地控制服务异常：\(localControlError)")
        }
        if !localControlEnabled {
            return .disabled(summary: "本地控制服务已停用，点击前往「设置 → AI 技能与本地控制」开启。")
        }
        if skillHasAnyConflict || skillPrimaryState.isConflict {
            return .attention(title: "SKILL 冲突", summary: "检测到 devenv SKILL 存在本地修改或非托管冲突，点击前往设置处理。")
        }
        if skillPrimaryState == .notInstalled || skillPrimaryState == .bundleSourceMissing {
            return .attention(title: "SKILL 未同步", summary: "devenv SKILL 尚未安装同步，点击前往设置安装。")
        }
        if !localControlListening {
            return .attention(title: "AI 未监听", summary: "本地控制服务尚未开始监听，点击前往设置检查。")
        }
        let agentText = linkedAgentCount > 0 ? "已同步 \(linkedAgentCount) 个 Agent" : "本地控制面监听中"
        return .ready(summary: "Local Control 监听中 · \(agentText)，点击管理 AI 技能与控制面设置。")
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

/// 窗口顶栏在侧栏折叠（`.detailOnly`）时的交通灯安全边距计算（REV-001）。
enum WindowChromeLayout {
    static let trafficLightsClearance: CGFloat = 82

    static func topBarLeadingPadding(
        isDetailOnly: Bool,
        isFullScreen: Bool,
        baseLeading: CGFloat = 14
    ) -> CGFloat {
        (isDetailOnly && !isFullScreen) ? max(baseLeading, trafficLightsClearance) : baseLeading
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
