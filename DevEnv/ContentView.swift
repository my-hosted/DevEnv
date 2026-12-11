import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum AppAppearance: String, CaseIterable {
    case light
    case dark
    case system

    static let storageKey = "appAppearance"

    var title: String {
        switch self {
        case .light: "浅色"
        case .dark: "深色"
        case .system: "跟随系统"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }

    @MainActor
    func apply(to target: any NSAppearanceCustomization = NSApplication.shared) {
        target.appearance = nsAppearance
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .system
    }
}

enum RunSearchMatchField: Equatable, Sendable {
    case name
    case projectTitle
    case command
    case ports
    case webURL
    case workingDirectory
    case projectPath

    var hintLabel: String {
        switch self {
        case .name: "命中名称"
        case .projectTitle: "命中项目"
        case .command: "命中命令"
        case .ports: "命中端口"
        case .webURL: "命中网页"
        case .workingDirectory: "命中目录"
        case .projectPath: "命中路径"
        }
    }
}

struct RunSearchMatchHint: Equatable, Sendable {
    let field: RunSearchMatchField
    let label: String
    let snippet: String
    let fullValue: String
}

enum RunSearchMatcher {
    static func tokens(from searchText: String) -> [String] {
        searchText.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func matches(
        _ configuration: ProjectRunConfiguration,
        searchText: String,
        projectTitle: String,
        projectPath: String = "",
        ports: [Int] = []
    ) -> Bool {
        let queryTokens = tokens(from: searchText)
        guard !queryTokens.isEmpty else { return true }
        let candidates = searchableFields(
            for: configuration,
            projectTitle: projectTitle,
            projectPath: projectPath,
            ports: ports
        ).map(\.value)
        return queryTokens.allSatisfy { token in
            candidates.contains { $0.localizedCaseInsensitiveContains(token) }
        }
    }

    static func hiddenMatchHint(
        for configuration: ProjectRunConfiguration,
        searchText: String,
        projectTitle: String,
        projectPath: String = "",
        ports: [Int] = [],
        detailColumnCount: Int
    ) -> RunSearchMatchHint? {
        let queryTokens = tokens(from: searchText)
        guard !queryTokens.isEmpty else { return nil }

        let allFields = searchableFields(
            for: configuration,
            projectTitle: projectTitle,
            projectPath: projectPath,
            ports: ports
        )
        let visibleSet = visibleFields(detailColumnCount: detailColumnCount)
        let visibleValues = allFields.filter { visibleSet.contains($0.field) }.map(\.value)

        guard let hiddenOnlyToken = queryTokens.first(where: { token in
            !visibleValues.contains { $0.localizedCaseInsensitiveContains(token) }
        }) else {
            return nil
        }

        guard let matched = allFields.first(where: {
            !visibleSet.contains($0.field) && $0.value.localizedCaseInsensitiveContains(hiddenOnlyToken)
        }) else {
            return nil
        }

        let normalized = collapseWhitespace(matched.value)
        return RunSearchMatchHint(
            field: matched.field,
            label: matched.field.hintLabel,
            snippet: snippet(in: normalized, matching: hiddenOnlyToken),
            fullValue: normalized
        )
    }

    static func activeFilterSummary(
        searchText: String,
        statusFilter: RunListStatusFilter,
        projectTitle: String?
    ) -> String {
        var parts: [String] = []
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            parts.append("关键词「\(trimmedQuery)」")
        }
        if statusFilter != .all {
            parts.append("状态「\(statusFilter.rawValue)」")
        }
        if let projectTitle, !projectTitle.isEmpty {
            parts.append("项目「\(projectTitle)」")
        }
        return parts.joined(separator: " · ")
    }

    private static func visibleFields(detailColumnCount: Int) -> Set<RunSearchMatchField> {
        var fields: Set<RunSearchMatchField> = [.name]
        if detailColumnCount >= 1 { fields.insert(.projectTitle) }
        if detailColumnCount >= 2 { fields.insert(.command) }
        if detailColumnCount >= 3 { fields.insert(.ports) }
        return fields
    }

    private static func searchableFields(
        for configuration: ProjectRunConfiguration,
        projectTitle: String,
        projectPath: String,
        ports: [Int]
    ) -> [(field: RunSearchMatchField, value: String)] {
        let portsText = ports.map(String.init).joined(separator: ", ")
        return [
            (.name, configuration.name),
            (.projectTitle, projectTitle),
            (.command, configuration.command),
            (.ports, portsText),
            (.webURL, configuration.webURL ?? ""),
            (.workingDirectory, configuration.workingDirectory),
            (.projectPath, projectPath),
        ].filter { !$0.value.isEmpty }
    }

    private static func collapseWhitespace(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func snippet(in text: String, matching token: String, maxLength: Int = 48) -> String {
        guard text.count > maxLength else { return text }
        guard let range = text.range(of: token, options: [.caseInsensitive], locale: .current) else {
            return String(text.prefix(maxLength)) + "…"
        }
        let matchStart = text.distance(from: text.startIndex, to: range.lowerBound)
        let matchLength = text.distance(from: range.lowerBound, to: range.upperBound)
        let budget = max(maxLength - matchLength, 0)
        let leadingContext = min(matchStart, max(budget / 3, 10))
        let startOffset = max(0, matchStart - leadingContext)
        let endOffset = min(text.count, startOffset + maxLength)
        let adjustedStart = max(0, endOffset - maxLength)
        let startIndex = text.index(text.startIndex, offsetBy: adjustedStart)
        let endIndex = text.index(text.startIndex, offsetBy: endOffset)
        var result = String(text[startIndex ..< endIndex])
        if adjustedStart > 0 { result = "…" + result }
        if endOffset < text.count { result += "…" }
        return result
    }
}

enum RunListStatusFilter: String, CaseIterable {
    case all = "全部状态"
    case active = "活动运行"
    case inactive = "未启动"
    case ended = "已结束"
    case failed = "异常"
    case disabled = "已禁用"

    func includes(
        _ configuration: ProjectRunConfiguration,
        state: ProjectRunSessionState,
        searchText: String,
        projectTitle: String,
        projectPath: String = "",
        ports: [Int] = [],
        hasFailure: Bool = false
    ) -> Bool {
        let matchesStatus: Bool = switch self {
        case .all: true
        case .active: configuration.isEnabled && state.isLive
        case .inactive: configuration.isEnabled && state == .inactive
        case .ended: configuration.isEnabled && state.summaryCategory == .stopped
        case .failed: configuration.isEnabled && (hasFailure || state.summaryCategory == .exceptional)
        case .disabled: !configuration.isEnabled
        }
        return matchesStatus && RunSearchMatcher.matches(
            configuration,
            searchText: searchText,
            projectTitle: projectTitle,
            projectPath: projectPath,
            ports: ports
        )
    }
}

private enum AppTheme {
    static let accent = adaptive(
        light: NSColor(red: 0.08, green: 0.38, blue: 0.95, alpha: 1),
        dark: NSColor(red: 0.29, green: 0.57, blue: 1, alpha: 1)
    )
    static let canvas = adaptive(
        light: NSColor(red: 0.95, green: 0.975, blue: 1, alpha: 1),
        dark: NSColor(red: 0.05, green: 0.08, blue: 0.13, alpha: 1)
    )
    static let sidebar = adaptive(
        light: NSColor(red: 0.91, green: 0.95, blue: 1, alpha: 1),
        dark: NSColor(red: 0.07, green: 0.11, blue: 0.18, alpha: 1)
    )
    static let cardSubtle = adaptive(
        light: NSColor(white: 1, alpha: 0.58),
        dark: NSColor(red: 0.08, green: 0.13, blue: 0.21, alpha: 0.82)
    )
    static let cardSurface = adaptive(
        light: NSColor(white: 1, alpha: 0.76),
        dark: NSColor(red: 0.09, green: 0.15, blue: 0.24, alpha: 0.92)
    )
    static let cardRaised = adaptive(
        light: NSColor(white: 1, alpha: 0.88),
        dark: NSColor(red: 0.10, green: 0.17, blue: 0.27, alpha: 0.96)
    )
    static let innerCard = adaptive(
        light: NSColor(white: 0.5, alpha: 0.10),
        dark: NSColor(white: 1, alpha: 0.07)
    )

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

final class ProjectTerminalContainerView: NSView {
    private weak var terminalView: NSView?
    /// 容器还没进入窗口时先记住要接管终端，等真正上屏后再挂载。
    private var wantsTerminal = false
    /// 是否允许挂载/上屏时自动聚焦终端；搜索框或文本输入激活时必须为 false，避免抢焦。
    private var autoFocusesTerminal = true

    /// 已有文本输入框（字段编辑器 `NSText` 或 `NSTextField`）持有焦点时，绝不允许终端抢走焦点。
    static func shouldStealFocus(from firstResponder: NSResponder?) -> Bool {
        guard let firstResponder else { return true }
        if firstResponder is NSText { return false }
        if firstResponder is NSTextField { return false }
        return true
    }

    /// 把共享的终端视图挂到这个容器里。
    /// - Parameter adopting: 新建容器（`makeNSView`）时为 `true`，最新且已经上屏的容器接管终端；
    ///   更新（`false`）时绝不从已持有终端的其他容器手里把它抢回来。否则 SwiftUI 对
    ///   正在销毁的卡片触发一次「僵尸」`updateNSView`（例如离开平铺网格或经 `GeometryReader`
    ///   进入单卡全屏时），会把终端重新挂到一个马上被移除的视图上，导致可见的全屏卡片空白。
    func mount(_ terminalView: NSView, adopting: Bool, autoFocus: Bool = true) {
        self.terminalView = terminalView
        autoFocusesTerminal = autoFocus
        if !adopting, let currentSuperview = terminalView.superview, currentSuperview !== self {
            return
        }
        guard terminalView.superview !== self else { return }
        // 只有已经上屏的容器才能接管共享终端。SwiftUI 在列表/平铺切换以及转场动画里会先
        // 创建一批还没加入窗口的容器；若此时就把终端从可见容器里抢走，终端会挂到一个随后
        // 被销毁的离屏容器上，可见的卡片/详情面板就会白屏。等容器真正上屏再接管。
        guard window != nil else {
            if adopting { wantsTerminal = true }
            return
        }
        adopt(terminalView)
    }

    private func adopt(_ terminalView: NSView) {
        wantsTerminal = false
        guard terminalView.superview !== self else {
            resizeTerminalIfPossible()
            focusTerminalIfAllowed(terminalView)
            return
        }
        addSubview(terminalView)
        resizeTerminalIfPossible()
        focusTerminalIfAllowed(terminalView)
    }

    private func focusTerminalIfAllowed(_ terminalView: NSView) {
        guard autoFocusesTerminal,
              let window,
              Self.shouldStealFocus(from: window.firstResponder) else { return }
        window.makeFirstResponder(terminalView)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        if wantsTerminal, let terminalView {
            adopt(terminalView)
        } else if let terminalView, terminalView.superview === self {
            resizeTerminalIfPossible()
            focusTerminalIfAllowed(terminalView)
        }
    }

    func unmount() {
        wantsTerminal = false
        guard let terminalView, terminalView.superview === self else { return }
        terminalView.removeFromSuperview()
    }

    override func layout() {
        super.layout()
        resizeTerminalIfPossible()
    }

    /// 只把落在「已挂载终端」范围内的点击交给终端。
    /// 容器自身可能比终端子视图更大（例如布局过渡期间 frame 先变大），若不限制，
    /// 容器覆盖到的工具栏等透明区域会吞掉点击，表现为按钮可见但完全点不动。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let terminalView, terminalView.superview === self else { return nil }
        return terminalView.hitTest(convert(point, to: terminalView))
    }

    private func resizeTerminalIfPossible() {
        guard bounds.width > 1, bounds.height > 1,
              let terminalView, terminalView.superview === self else { return }
        terminalView.frame = bounds
    }
}

struct ProjectTerminalView: NSViewRepresentable {
    let terminalView: NSView
    var autoFocus: Bool = true

    func makeNSView(context _: Context) -> ProjectTerminalContainerView {
        let container = ProjectTerminalContainerView()
        container.mount(terminalView, adopting: true, autoFocus: autoFocus)
        return container
    }

    func updateNSView(_ container: ProjectTerminalContainerView, context _: Context) {
        container.mount(terminalView, adopting: false, autoFocus: autoFocus)
    }

    static func dismantleNSView(_ container: ProjectTerminalContainerView, coordinator _: ()) {
        container.unmount()
    }
}

struct AutoRefreshSettings: Equatable, Sendable {
    static let foregroundRange = 5 ... 300
    static let backgroundRange = 30 ... 3_600

    var isEnabled: Bool
    var foregroundSeconds: Int
    var backgroundSeconds: Int

    init(
        isEnabled: Bool = true,
        foregroundSeconds: Int = 10,
        backgroundSeconds: Int = 60
    ) {
        self.isEnabled = isEnabled
        self.foregroundSeconds = min(
            max(foregroundSeconds, Self.foregroundRange.lowerBound),
            Self.foregroundRange.upperBound
        )
        self.backgroundSeconds = max(
            min(max(backgroundSeconds, Self.backgroundRange.lowerBound), Self.backgroundRange.upperBound),
            self.foregroundSeconds
        )
    }

    func interval(isActive: Bool) -> TimeInterval {
        TimeInterval(isActive ? foregroundSeconds : backgroundSeconds)
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        AutoRefreshSettings(
            isEnabled: defaults.object(forKey: "autoRefreshEnabled") as? Bool ?? true,
            foregroundSeconds: defaults.object(forKey: "autoRefreshForegroundSeconds") as? Int ?? 10,
            backgroundSeconds: defaults.object(forKey: "autoRefreshBackgroundSeconds") as? Int ?? 60
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(isEnabled, forKey: "autoRefreshEnabled")
        defaults.set(foregroundSeconds, forKey: "autoRefreshForegroundSeconds")
        defaults.set(backgroundSeconds, forKey: "autoRefreshBackgroundSeconds")
    }
}

private extension View {
    func overviewCard(cornerRadius: CGFloat = 15) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(AppTheme.cardSurface)
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.primary.opacity(0.09))
                }
        }
    }
}

func listenerBindingText(_ binding: ListenerBinding) -> String {
    let rawAddress = if binding.address == "*" {
        binding.family == .ipv4 ? "0.0.0.0" : "::"
    } else {
        binding.address
    }
    let address = binding.family == .ipv6 ? "[\(rawAddress)]" : rawAddress
    return "\(address):\(binding.port)"
}

enum PortAutoRefreshPolicy {
    static func shouldPoll(
        hasActivePortTrackingSessions: Bool,
        isPortOccupancyPageVisible: Bool
    ) -> Bool {
        hasActivePortTrackingSessions || isPortOccupancyPageVisible
    }
}

enum PortOccupancyFilter: String, CaseIterable, Sendable {
    case all
    case managed
    case external

    var title: String {
        switch self {
        case .all: "全部"
        case .managed: "DevEnv 托管"
        case .external: "外部进程"
        }
    }
}

struct PortOccupancyRow: Identifiable, Equatable, Sendable {
    let id: String
    let processName: String
    let pids: [Int32]
    let bindings: [ListenerBinding]
    let managedConfiguration: ProjectRunConfiguration?
    let workspaceName: String?

    var isManaged: Bool { managedConfiguration != nil }
    var lowestPort: UInt16 { bindings.map(\.port).min() ?? .max }
    var hasExposedBinding: Bool { bindings.contains { !$0.isLoopback } }
    var displayName: String { managedConfiguration?.name ?? processName }
}

enum PortOccupancyProjection {
    private struct GroupKey: Hashable {
        let managedConfigurationID: String?
        let processName: String
        let bindings: [ListenerBinding]
    }

    static func rows(
        from listeners: [PortListenerProcess],
        ownedByPID: [Int32: ProjectRunConfiguration],
        workspaces: [Workspace],
        filter: PortOccupancyFilter = .all,
        query: String = ""
    ) -> [PortOccupancyRow] {
        let workspaceNameByID = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0.name) })

        var groupedPIDs: [GroupKey: Set<Int32>] = [:]
        var groupedConfig: [GroupKey: ProjectRunConfiguration] = [:]

        for listener in listeners {
            let config = ownedByPID[listener.pid]
            let key = GroupKey(
                managedConfigurationID: config?.id,
                processName: listener.processName,
                bindings: listener.bindings
            )
            groupedPIDs[key, default: []].insert(listener.pid)
            if let config {
                groupedConfig[key] = config
            }
        }

        let terms = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map { $0.lowercased() }

        return groupedPIDs.compactMap { key, pidSet -> PortOccupancyRow? in
            let config = groupedConfig[key]
            let isManaged = config != nil
            switch filter {
            case .all: break
            case .managed where !isManaged: return nil
            case .external where isManaged: return nil
            default: break
            }

            let sortedPIDs = pidSet.sorted()
            let workspaceName = config.flatMap { workspaceNameByID[$0.workspaceID] }

            if !terms.isEmpty {
                var haystacks: [String] = [
                    key.processName.lowercased(),
                    isManaged ? "devenv 托管" : "外部进程",
                ]
                haystacks.append(contentsOf: sortedPIDs.map { String($0) })
                for binding in key.bindings {
                    haystacks.append(String(binding.port))
                    haystacks.append(":\(binding.port)")
                    haystacks.append(listenerBindingText(binding).lowercased())
                }
                if let config {
                    haystacks.append(config.name.lowercased())
                    haystacks.append(config.command.lowercased())
                }
                if let workspaceName {
                    haystacks.append(workspaceName.lowercased())
                }
                let matchesAll = terms.allSatisfy { term in
                    haystacks.contains { $0.contains(term) }
                }
                if !matchesAll { return nil }
            }

            let bindingSignature = key.bindings
                .map { "\($0.family.rawValue)-\($0.address)-\($0.port)" }
                .joined(separator: ",")
            let rowID = "\(key.managedConfigurationID ?? "external"):\(key.processName):\(bindingSignature)"

            return PortOccupancyRow(
                id: rowID,
                processName: key.processName,
                pids: sortedPIDs,
                bindings: key.bindings,
                managedConfiguration: config,
                workspaceName: workspaceName
            )
        }.sorted { lhs, rhs in
            if lhs.isManaged != rhs.isManaged { return lhs.isManaged }
            if lhs.lowestPort != rhs.lowestPort { return lhs.lowestPort < rhs.lowestPort }
            let nameOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return (lhs.pids.first ?? 0) < (rhs.pids.first ?? 0)
        }
    }
}

struct ActiveRunMonitorItem: Identifiable {
    var id: String { configuration.id }
    let configuration: ProjectRunConfiguration
    let workspaceName: String
    let project: ProjectRecord?
    let session: ProjectRunSession
    let bindings: [ListenerBinding]?
    let repositoryState: ProjectRepositoryState

    @MainActor
    var hasFailure: Bool { session.failureMessage != nil }
}

enum ActiveRunMonitorProjection {
    @MainActor
    static func items(
        configurations: [ProjectRunConfiguration],
        sessionForID: (String) -> ProjectRunSession?,
        projectForConfig: (ProjectRunConfiguration) -> ProjectRecord?,
        workspaceNameForID: (String) -> String,
        bindingsForConfig: (String) -> [ListenerBinding]?,
        repositoryStateForProject: (ProjectRecord) -> ProjectRepositoryState,
        workspaceFilterID: String? = nil
    ) -> [ActiveRunMonitorItem] {
        configurations.compactMap { configuration -> ActiveRunMonitorItem? in
            if let workspaceFilterID, configuration.workspaceID != workspaceFilterID {
                return nil
            }
            guard let session = sessionForID(configuration.id),
                  session.state.isLive || session.failureMessage != nil else {
                return nil
            }
            let project = projectForConfig(configuration)
            let repoState = project.map(repositoryStateForProject) ?? .nonGit
            return ActiveRunMonitorItem(
                configuration: configuration,
                workspaceName: workspaceNameForID(configuration.workspaceID),
                project: project,
                session: session,
                bindings: bindingsForConfig(configuration.id),
                repositoryState: repoState
            )
        }.sorted { lhs, rhs in
            if lhs.hasFailure != rhs.hasFailure { return lhs.hasFailure }
            let lhsStarting = lhs.session.state == .starting
            let rhsStarting = rhs.session.state == .starting
            if lhsStarting != rhsStarting { return lhsStarting }
            let lhsDate = lhs.session.startedAt ?? lhs.session.failureAt ?? .distantPast
            let rhsDate = rhs.session.startedAt ?? rhs.session.failureAt ?? .distantPast
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return lhs.id < rhs.id
        }
    }

    @MainActor
    static func failedItems(from items: [ActiveRunMonitorItem]) -> [ActiveRunMonitorItem] {
        items.filter(\.hasFailure)
    }
}

struct ContentView: View {
    private struct RunConfigurationEditorPresentation: Identifiable {
        let id = UUID()
        let configuration: ProjectRunConfiguration?
    }

    private struct ActiveRunTableColumns {
        let workspace: CGFloat
        let project: CGFloat
        let spacing: CGFloat
        let port: CGFloat
        let status: CGFloat
        let duration: CGFloat
        let memory: CGFloat
        let actions: CGFloat

        init(availableWidth: CGFloat) {
            let compact = availableWidth < 1000
            workspace = compact ? 72 : 100
            project = compact ? 106 : 152
            spacing = compact ? 8 : 12
            port = compact ? 56 : 72
            status = compact ? 76 : 90
            duration = compact ? 64 : 84
            memory = compact ? 68 : 84
            actions = compact ? 102 : 124
        }
    }

    private enum Page: CaseIterable, Hashable {
        case projects
        case runs
        case accounts
        case activeRuns
        case portOccupancy
        case settings

        var usesProjectRecords: Bool { self == .projects || self == .runs || self == .accounts }

        var title: String {
            switch self {
            case .projects: "项目"
            case .runs: "运行"
            case .accounts: "关联账号"
            case .activeRuns: "全部运行中"
            case .portOccupancy: "端口占用"
            case .settings: "设置"
            }
        }

        var systemImage: String {
            switch self {
            case .projects: "folder"
            case .runs: "play.rectangle"
            case .accounts: "person.2"
            case .activeRuns: "waveform.path.ecg"
            case .portOccupancy: "network"
            case .settings: "gearshape"
            }
        }
    }

    private struct AutoRefreshSchedule: Hashable {
        let isEnabled: Bool
        let seconds: Int
        let shouldPoll: Bool
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppAppearance.storageKey) private var appAppearance = AppAppearance.load()
    @ObservedObject private var projectsModel: ProjectsViewModel
    @ObservedObject private var runCoordinator: ProjectRunCoordinator
    @ObservedObject private var localControlController: LocalControlController
    @ObservedObject private var skillController: DevEnvSkillController
    @State private var selectedPage: Page? = .runs
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var copiedPath: String?
    @State private var hoveredPath: String?
    @State private var autoRefreshSettings = AutoRefreshSettings.load()
    @State private var settingsDraft = AutoRefreshSettings.load()
    @AppStorage(UpdateConfiguration.automaticCheckDefaultsKey) private var autoCheckForUpdates = true
    @State private var pendingPage: Page?
    @State private var isShowingSettingsExitConfirmation = false
    @State private var usesForegroundRefreshInterval = NSApplication.shared.isActive
    @State private var isSelectingProjects = false
    @State private var selectedProjectIDs: Set<String> = []
    @State private var isSelectingRunConfigurations = false
    @State private var selectedRunConfigurationIDs: Set<String> = []
    @State private var pendingProjectRemovalIDs: Set<String> = []
    @State private var isConfirmingProjectStoreReset = false
    @State private var selectedProjectID: String?
    @State private var projectSearchText = ""
    @State private var activeRunsWorkspaceFilterID: String?
    @State private var portOccupancyFilter: PortOccupancyFilter = .all
    @State private var portSearchText = ""
    @State private var runProjectFilterID: String?
    @State private var runConfigurationEditorPresentation: RunConfigurationEditorPresentation?
    @State private var editingRunConfiguration: ProjectRunConfiguration?
    @State private var renamingProject: ProjectRecord?
    @State private var projectNameDraft = ""
    @State private var environmentInjectionProject: ProjectRecord?
    @State private var environmentInjectionDraft = ""
    @State private var isShowingWorkspaceEditor = false
    @State private var renamingWorkspaceID: String?
    @State private var workspaceNameDraft = ""
    @State private var movingTarget: WorkspaceMoveTarget?
    @State private var moveDestinationID = ""
    @State private var moveIncludingRelated = true
    @State private var moveError: String?
    @State private var runConfigurationProjectID: String? = ""
    @State private var runConfigurationName = ""
    @State private var runConfigurationCommand = ""
    @State private var runConfigurationCommandNeedsInitialValue = false
    @State private var runConfigurationWorkingDirectory = "."
    @State private var runConfigurationWebURL = ""
    @State private var runConfigurationAutoOpenWeb = false
    @State private var runConfigurationAutoOpenWebDelaySeconds = 2
    @State private var isEditingWorkspaceAccountForm = false
    @State private var editingWorkspaceAccountID: String?
    @State private var workspaceAccountDraftLabel = ""
    @State private var workspaceAccountDraftUsername = ""
    @State private var workspaceAccountDraftPassword = ""
    @State private var workspaceAccountDraftPasswordVisible = false
    @State private var workspaceAccountDraftLoginURL = ""
    @State private var workspaceAccountDraftNote = ""
    @State private var workspaceAccountDraftIsDefault = false
    @State private var workspaceAccountDraftError: String?
    @State private var revealedWorkspaceAccountIDs: Set<String> = []
    @State private var copiedAccountFeedbackKey: String?
    @State private var runConfigurationSaveAttempted = false
    @State private var selectedRunConfigurationID: String?
    @State private var isRunDetailVisible = true
    @State private var runDetailWidth: CGFloat?
    @State private var runResizeStartWidth: CGFloat?
    @State private var isRunSplitterHovering = false
    @State private var expandedTerminalConfiguration: ProjectRunConfiguration?
    @State private var isRunTiled = false
    @AppStorage("runTiledCardsPerRow") private var runTiledCardsPerRow = 3
    @State private var runTileOrder: [String] = []
    @State private var draggingRunConfigurationID: String?
    @State private var runTileDropTargetID: String?
    @State private var runTileDropAfter = false
    @State private var hoveredRunTileConfigurationID: String?
    @State private var fullscreenRunConfigurationID: String?
    @State private var runSearchText = ""
    @State private var runStatusFilter = RunListStatusFilter.all
    @State private var runDetailTab = "终端"
    @FocusState private var runSearchIsFocused: Bool
    @FocusState private var focusedCopyPath: String?
    @FocusState private var projectSearchIsFocused: Bool
    @FocusState private var projectAddIsFocused: Bool
    @FocusState private var runConfigurationNameIsFocused: Bool
    @FocusState private var portSearchIsFocused: Bool

    init(
        projectsModel: ProjectsViewModel,
        runCoordinator: ProjectRunCoordinator,
        localControlController: LocalControlController? = nil,
        skillController: DevEnvSkillController? = nil
    ) {
        self.projectsModel = projectsModel
        self.runCoordinator = runCoordinator
        self.localControlController = localControlController ?? LocalControlController(
            projectsModel: projectsModel,
            runCoordinator: runCoordinator
        )
        self.skillController = skillController ?? DevEnvSkillController()
    }

    private var mainContent: some View {
        navigation
        .frame(minWidth: 1100, minHeight: 720)
        .sheet(isPresented: $isShowingWorkspaceEditor) { workspaceEditor }
        .sheet(item: $movingTarget) { workspaceMoveSheet($0) }
        .onChange(of: projectsModel.currentWorkspace.id) { _, _ in
            selectedProjectIDs.removeAll()
            isSelectingProjects = false
            selectedRunConfigurationIDs.removeAll()
            isSelectingRunConfigurations = false
            runCoordinator.clearBatchActionNotice()
            if !projectsModel.workspaceRecords.contains(where: { $0.id == selectedProjectID }) {
                selectedProjectID = nil
            }
            runProjectFilterID = nil
            runSearchText = ""
            runStatusFilter = .all
            projectSearchText = ""
            revealedWorkspaceAccountIDs.removeAll()
            resetWorkspaceAccountDraft()
            if !workspaceRunConfigurations.contains(where: { $0.id == selectedRunConfigurationID }) {
                selectedRunConfigurationID = nil
            }
            selectFirstProjectIfNeeded()
            selectFirstRunConfigurationIfNeeded()
        }
        .onChange(of: appAppearance, initial: true) { _, appearance in
            appearance.apply()
        }
        .tint(AppTheme.accent)
        .containerBackground(AppTheme.canvas, for: .window)
        .task(id: autoRefreshSchedule) {
            let schedule = autoRefreshSchedule
            guard schedule.isEnabled, schedule.shouldPoll else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(schedule.seconds))
                } catch {
                    return
                }
                refreshDynamicPortsIfNeeded()
            }
        }
        .onAppear {
            NSApplication.shared.windows.forEach { $0.titlebarSeparatorStyle = .none }
            updateRefreshActivity()
            if selectedPage == .activeRuns || selectedPage == .runs || selectedPage == .projects {
                runCoordinator.refreshProjects()
            }
            if shouldAutoRefreshPorts {
                runCoordinator.refreshListeningPorts()
            }
        }
        .onChange(of: scenePhase) { _, _ in
            updateRefreshActivity()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            updateRefreshActivity()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            updateRefreshActivity()
        }
        .onReceive(NotificationCenter.default.publisher(for: .devEnvStatusBarAction)) { notification in
            guard let rawAction = notification.userInfo?["action"] as? String,
                  let action = DevEnvStatusBarAction(rawValue: rawAction) else { return }
            switch action {
            case .open:
                if let configurationID = notification.userInfo?["configurationID"] as? String,
                   selectWorkspaceForRun(configurationID) {
                    selectedRunConfigurationID = configurationID
                    isRunDetailVisible = true
                    runDetailTab = notification.userInfo?["detailTab"] as? String ?? "终端"
                    selectPage(.runs)
                }
            case .showRuns:
                selectPage(.runs)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .devEnvFocusSearch)) { _ in
            guard runConfigurationEditorPresentation == nil,
                  renamingProject == nil,
                  environmentInjectionProject == nil,
                  !isShowingWorkspaceEditor,
                  movingTarget == nil,
                  expandedTerminalConfiguration == nil else { return }
            switch selectedPage {
            case .runs?:
                if isRunTiled {
                    fullscreenRunConfigurationID = nil
                    isRunTiled = false
                    DispatchQueue.main.async { runSearchIsFocused = true }
                } else {
                    runSearchIsFocused = true
                }
            case .projects?:
                projectSearchIsFocused = true
            case .portOccupancy?:
                portSearchIsFocused = true
            default:
                break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .devEnvRefresh)) { _ in
            guard runConfigurationEditorPresentation == nil,
                  renamingProject == nil,
                  environmentInjectionProject == nil,
                  !isShowingWorkspaceEditor,
                  movingTarget == nil,
                  expandedTerminalConfiguration == nil else { return }
            refreshCurrentPage()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in
            updateRefreshActivity()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { _ in
            updateRefreshActivity()
        }
        .sheet(isPresented: $isShowingSettingsExitConfirmation, onDismiss: {
            pendingPage = nil
        }) {
            settingsExitConfirmation
        }
        .sheet(item: $runConfigurationEditorPresentation) { presentation in
            runConfigurationEditor(presentation: presentation)
                .onAppear {
                    if let configuration = presentation.configuration {
                        editingRunConfiguration = configuration
                        runConfigurationCommand = configuration.command
                    }
                }
        }
        .sheet(item: $renamingProject) { project in
            VStack(alignment: .leading, spacing: 16) {
                Text("重命名项目").font(.headline)
                TextField("项目名称", text: $projectNameDraft)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("项目名称")
                Text(project.path).font(.caption).foregroundStyle(.secondary)
                if let error = projectsModel.operationError {
                    Text(error).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { renamingProject = nil }
                    Button("保存") {
                        if projectsModel.renameProject(project.id, title: projectNameDraft) {
                            renamingProject = nil
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(projectNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || projectsModel.mutationsArePaused)
                }
            }
            .padding(24)
            .frame(width: 420)
        }
        .sheet(item: $environmentInjectionProject) { project in
            environmentInjectionEditor(project: project)
        }
        .alert(
            projectRemovalConfirmationTitle,
            isPresented: isConfirmingProjectRemoval
        ) {
            Button("取消", role: .cancel) {}
            Button("确认删除", role: .destructive) {
                let projectIDs = pendingProjectRemovalIDs
                let succeeded = runCoordinator.removeProjects(projectIDs: projectIDs) != nil
                pendingProjectRemovalIDs.removeAll()
                guard succeeded else { return }
                selectedProjectIDs.removeAll()
                isSelectingProjects = false
                selectFirstProjectIfNeeded()
                projectSearchIsFocused = true
            }
        } message: {
            let summary = projectsModel.removalSummary(for: pendingProjectRemovalIDs)
            let configurations = runCoordinator.runConfigurations().filter {
                $0.projectID.map(pendingProjectRemovalIDs.contains) == true
            }
            if configurations.isEmpty {
                Text("将移除 \(summary.projectCount) 个项目记录？不会删除、移动或修改磁盘项目目录。")
            } else {
                Text("将移除 \(summary.projectCount) 个项目记录？\(configurations.count) 个关联运行配置及当前运行将保留，后续启动需先显式解除失效的项目关联；不会删除、移动或修改磁盘项目目录。")
            }
        }
        .alert("重新创建项目记录存储？", isPresented: $isConfirmingProjectStoreReset) {
            Button("取消", role: .cancel) {}
            Button("保留备份并重新创建", role: .destructive) {
                projectsModel.recreateStore()
                selectedProjectID = nil
                projectAddIsFocused = true
            }
        } message: {
            Text("当前存储损坏或版本不兼容，已暂停修改。原文件会保留为备份，然后创建空的 project-records.json。")
        }
    }

    var body: some View {
        mainContent
        .onChange(of: projectsModel.document.runConfigurations.filter {
            $0.workspaceID == projectsModel.currentWorkspace.id
        }.map(\.id)) { _, ids in
            if let id = selectedRunConfigurationID, !ids.contains(id) { selectedRunConfigurationID = nil }
            if let configuration = expandedTerminalConfiguration, !ids.contains(configuration.id) { expandedTerminalConfiguration = nil }
            if let configuration = editingRunConfiguration, !ids.contains(configuration.id) {
                editingRunConfiguration = nil
                runConfigurationEditorPresentation = nil
            }
        }
        .alert(
            "删除保存内容？",
            isPresented: isConfirmingRunConfigurationDeletion,
            presenting: runCoordinator.pendingDeletion
        ) { _ in
            Button("取消", role: .cancel) { runCoordinator.cancelDeletion() }
            Button("停止相关运行并删除", role: .destructive) { runCoordinator.confirmDeletion() }
        } message: { intent in
            Text(intent.message)
        }
        .alert("删除未完成", isPresented: Binding(
            get: { runCoordinator.deletionError != nil },
            set: { if !$0 { runCoordinator.deletionError = nil } }
        )) {
            Button("好") { runCoordinator.deletionError = nil }
        } message: {
            Text(runCoordinator.deletionError ?? "")
        }
        .alert(
            "确认批量启动？",
            isPresented: isConfirmingBatchStart,
            presenting: runCoordinator.pendingBatchStartSummary
        ) { _ in
            Button("取消", role: .cancel) { runCoordinator.cancelBatchStart() }
            Button("全部启动") { runCoordinator.confirmBatchStart() }
        } message: { summary in
            Text(summary.message)
        }
    }

    private var shouldAutoRefreshPorts: Bool {
        PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: runCoordinator.hasActivePortTrackingSessions,
            isPortOccupancyPageVisible: selectedPage == .portOccupancy
        )
    }

    private var autoRefreshSchedule: AutoRefreshSchedule {
        AutoRefreshSchedule(
            isEnabled: autoRefreshSettings.isEnabled,
            seconds: Int(autoRefreshSettings.interval(isActive: usesForegroundRefreshInterval)),
            shouldPoll: shouldAutoRefreshPorts
        )
    }

    private func refreshDynamicPortsIfNeeded() {
        guard shouldAutoRefreshPorts else { return }
        runCoordinator.refreshListeningPorts()
    }

    private var projectRemovalConfirmationTitle: String {
        let count = pendingProjectRemovalIDs.count
        return count == 1 ? "移除项目记录？" : "批量移除项目记录？"
    }

    private var isConfirmingProjectRemoval: Binding<Bool> {
        Binding(
            get: { !pendingProjectRemovalIDs.isEmpty },
            set: { if !$0 { pendingProjectRemovalIDs.removeAll() } }
        )
    }

    private var isConfirmingRunConfigurationDeletion: Binding<Bool> {
        Binding(
            get: { runCoordinator.pendingDeletion != nil },
            set: { if !$0 { runCoordinator.cancelDeletion() } }
        )
    }

    private var isConfirmingBatchStart: Binding<Bool> {
        Binding(
            get: { runCoordinator.pendingBatchStart != nil },
            set: { if !$0 { runCoordinator.cancelBatchStart() } }
        )
    }

    private func updateRefreshActivity() {
        let wasUsingForegroundInterval = usesForegroundRefreshInterval
        usesForegroundRefreshInterval = scenePhase == .active
            && NSApplication.shared.isActive
            && !NSApplication.shared.isHidden
            && NSApplication.shared.windows.contains { $0.isVisible && !$0.isMiniaturized }
        if !wasUsingForegroundInterval,
           usesForegroundRefreshInterval,
           autoRefreshSettings.isEnabled {
            refreshDynamicPortsIfNeeded()
        }
    }

    private var activeMonitorSummaryCounts: (total: Int, failed: Int) {
        var total = 0
        var failed = 0
        for configuration in runCoordinator.runConfigurations() {
            guard let session = runCoordinator.session(for: configuration.id) else { continue }
            let hasFailure = session.failureMessage != nil
            if session.state.isLive || hasFailure {
                total += 1
                if hasFailure { failed += 1 }
            }
        }
        return (total, failed)
    }

    private var navigation: some View {
        let monitorCounts = activeMonitorSummaryCounts
        return NavigationSplitView(columnVisibility: $columnVisibility) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)

                HStack(spacing: 10) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 36, height: 36)
                    Text("DevEnv")
                        .font(.title3.bold())
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 18)

                List(selection: pageSelection) {
                    Label("工作区", systemImage: "folder")
                        .font(.system(size: 15, weight: .medium))
                        .imageScale(.large)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .tag(selectedPage?.usesProjectRecords == true ? (selectedPage ?? .runs) : Page.runs)
                        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))

                    Section("运行监控") {
                        HStack(spacing: 6) {
                            Label(Page.activeRuns.title, systemImage: Page.activeRuns.systemImage)
                                .font(.system(size: 15, weight: .medium))
                                .imageScale(.large)
                            Spacer(minLength: 4)
                            if monitorCounts.total > 0 {
                                Text(monitorCounts.total.formatted())
                                    .font(.caption2.bold().monospacedDigit())
                                    .foregroundStyle(monitorCounts.failed > 0 ? Color.red : Color.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (monitorCounts.failed > 0 ? Color.red : Color.primary)
                                            .opacity(monitorCounts.failed > 0 ? 0.14 : 0.08),
                                        in: Capsule()
                                    )
                            }
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .tag(Page.activeRuns)
                        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))

                        Label(Page.portOccupancy.title, systemImage: Page.portOccupancy.systemImage)
                            .font(.system(size: 15, weight: .medium))
                            .imageScale(.large)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .tag(Page.portOccupancy)
                            .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .padding(.top, 10)

                Button {
                    requestPage(.settings)
                } label: {
                    Label(Page.settings.title, systemImage: Page.settings.systemImage)
                        .font(.system(size: 15, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                        .background(
                            selectedPage == .settings ? AppTheme.accent.opacity(0.16) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                }
                .buttonStyle(.plain)
                .padding(10)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
            .background(AppTheme.sidebar)
            .shadow(color: AppTheme.accent.opacity(0.05), radius: 18, x: 5, y: 0)
        } detail: {
            populatedPage(selectedPage ?? .runs)
        }
        .navigationTitle("")
        .background(AppTheme.canvas)
        .ignoresSafeArea(.container, edges: .top)
    }

    private func refreshCurrentPage() {
        switch selectedPage {
        case .runs?, .projects?, .accounts?:
            runCoordinator.refreshProjects()
            if runCoordinator.hasActivePortTrackingSessions {
                runCoordinator.refreshListeningPorts(force: true)
            }
        case .activeRuns?:
            runCoordinator.refreshProjects()
            if runCoordinator.hasActivePortTrackingSessions {
                runCoordinator.refreshListeningPorts(force: true)
            }
        case .portOccupancy?:
            runCoordinator.refreshListeningPorts(force: true)
        case .settings?:
            skillController.refresh()
        case nil:
            break
        }
    }

    @ViewBuilder
    private func populatedPage(_ page: Page) -> some View {
        if page.usesProjectRecords {
            VStack(spacing: 0) {
                workspaceNavigation
                if runCoordinator.activeDeletion != nil {
                    activeDeletionBanner
                }
                if projectsModel.document.workspaces.isEmpty {
                    ContentUnavailableView("暂无工作区", systemImage: "folder", description: Text("点击“新建工作区”开始添加项目或运行配置。"))
                } else if page == .projects {
                    projectsPage
                } else if page == .accounts {
                    workspaceAccountsPage
                } else {
                    runsPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if page == .activeRuns {
            activeRunsPage
        } else if page == .portOccupancy {
            portOccupancyPage
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(page.title)
                        .font(.largeTitle.bold())
                    settingsPage
                }
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
                .padding(28)
            }
            .id(page)
            .background(AppTheme.canvas)
        }
    }

    private var pageSelection: Binding<Page?> {
        Binding(
            get: { selectedPage },
            set: { page in
                if let page { requestPage(page == .projects ? .runs : page) }
            }
        )
    }

    private func requestPage(_ page: Page) {
        guard page != selectedPage else { return }
        if selectedPage == .settings, settingsDraft != autoRefreshSettings {
            pendingPage = page
            isShowingSettingsExitConfirmation = true
            return
        }
        selectPage(page)
    }

    private func selectPage(_ page: Page) {
        let previousPage = selectedPage
        if previousPage == .accounts, page != .accounts {
            revealedWorkspaceAccountIDs.removeAll()
            resetWorkspaceAccountDraft()
        }
        if page != .runs {
            isRunTiled = false
            fullscreenRunConfigurationID = nil
        }
        selectedPage = page
        if page == .projects, previousPage != .projects {
            projectsModel.refreshProjects()
            DispatchQueue.main.async { projectSearchIsFocused = true }
        }
        if page == .runs, previousPage != .runs {
            runCoordinator.refreshProjects()
        }
        if page == .activeRuns, previousPage != .activeRuns {
            runCoordinator.refreshProjects()
            if runCoordinator.hasActivePortTrackingSessions {
                runCoordinator.refreshListeningPorts()
            }
        }
        if page == .portOccupancy, previousPage != .portOccupancy {
            runCoordinator.refreshListeningPorts()
        }
        if page == .settings {
            settingsDraft = autoRefreshSettings
            skillController.refresh()
        }
    }

    private var workspaceNavigation: some View {
        HStack(spacing: 12) {
            workspaceSwitcher
            workspaceSettingsMenu
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if selectedPage == .runs { runBatchActions }
                Button(action: beginCreatingRunConfiguration) {
                    Label("新建运行配置", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
                if selectedPage == .runs {
                    runTiledToggleButton
                    if isRunTiled { runTiledColumnStepper }
                }
            }
            .fixedSize()
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    private var runTiledToggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                if isRunTiled { fullscreenRunConfigurationID = nil }
                hoveredRunTileConfigurationID = nil
                isRunTiled.toggle()
            }
        } label: {
            Label(isRunTiled ? "列表" : "平铺", systemImage: isRunTiled ? "list.bullet" : "square.grid.2x2")
        }
        .buttonStyle(.bordered)
        .help(isRunTiled ? "恢复运行配置列表与详情" : "平铺所有运行配置（同时查看多个终端）")
        .accessibilityLabel(isRunTiled ? "恢复运行配置列表与详情" : "平铺所有运行配置")
    }

    private var runTiledColumnStepper: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.grid.3x2")
                .foregroundStyle(.secondary)
            Text("每行").font(.callout).foregroundStyle(.secondary)
            Stepper(value: $runTiledCardsPerRow, in: runTiledMinimumCardsPerRow...runTiledMaximumCardsPerRow) {
                Text("\(tiledColumnCount)")
                    .font(.callout.monospacedDigit())
                    .frame(minWidth: 14)
            }
            .fixedSize()
            Text("个").font(.callout).foregroundStyle(.secondary)
        }
        .controlSize(.regular)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("每行显示 \(tiledColumnCount) 个运行配置")
    }

    private var workspaceSwitcher: some View {
        HStack(spacing: 8) {
            runConfigurationIcon(size: 22)
            Menu {
                ForEach(projectsModel.document.workspaces) { workspace in
                    Button {
                        _ = projectsModel.selectWorkspace(workspace.id)
                    } label: {
                        if workspace.id == projectsModel.currentWorkspace.id {
                            Label(workspace.name, systemImage: "checkmark")
                        } else { Text(workspace.name) }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(projectsModel.document.workspaces.isEmpty ? "无工作区" : projectsModel.currentWorkspace.name)
                        .fontWeight(.semibold).lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: 180)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("切换工作区")
            if projectsModel.currentWorkspace.id == Workspace.defaultWorkspace.id {
                Text("默认").font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(AppTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.horizontal, 12).frame(height: 44)
        .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.accent.opacity(0.16)))
        .contentShape(Rectangle())
        .disabled(projectsModel.mutationsArePaused)
    }

    private var workspaceSettingsMenu: some View {
        Menu {
            Button("新建工作区") {
                renamingWorkspaceID = nil
                workspaceNameDraft = ""
                isShowingWorkspaceEditor = true
            }
            Button("重命名工作区") {
                renamingWorkspaceID = projectsModel.currentWorkspace.id
                workspaceNameDraft = projectsModel.currentWorkspace.name
                isShowingWorkspaceEditor = true
            }
            .disabled(projectsModel.document.workspaces.isEmpty)
            Button("添加项目…") { chooseProjectDirectories() }
                .disabled(projectsModel.document.workspaces.isEmpty)
            Button("关联账号") {
                requestPage(.accounts)
            }
            .disabled(projectsModel.document.workspaces.isEmpty)
            Divider()
            Button("删除工作区", role: .destructive) {
                runCoordinator.requestDeletion(workspaceID: projectsModel.currentWorkspace.id)
            }
            .disabled(projectsModel.document.workspaces.isEmpty || runCoordinator.activeDeletion != nil)
        } label: {
            Label("工作区设置", systemImage: "gearshape")
                .fontWeight(.medium)
                .foregroundStyle(.primary)
                .padding(.horizontal, 12).frame(height: 44)
                .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.accent.opacity(0.16)))
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(projectsModel.mutationsArePaused)
    }

    private var workspaceTabs: some View {
        HStack(spacing: 0) {
            workspaceTab(.runs, title: "运行配置", count: projectsModel.document.runConfigurations.filter {
                $0.workspaceID == projectsModel.currentWorkspace.id
            }.count, symbol: "play")
            workspaceTab(.projects, title: "项目", count: projectsModel.workspaceRecords.count, symbol: "folder")
            workspaceTab(.accounts, title: "关联账号", count: projectsModel.currentWorkspaceAccounts.count, symbol: "person.2")
        }
    }

    private func workspaceTab(_ page: Page, title: String, count: Int, symbol: String) -> some View {
        Button { requestPage(page) } label: {
            Label("\(title) (\(count))", systemImage: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(selectedPage == page ? AppTheme.accent : Color.primary)
                .padding(.horizontal, 18).frame(height: 40)
                .background(selectedPage == page ? AppTheme.cardRaised : Color.clear)
                .overlay(alignment: .bottom) {
                    if selectedPage == page { Rectangle().fill(AppTheme.accent).frame(height: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedPage == page ? .isSelected : [])
    }

    private var workspaceEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(renamingWorkspaceID == nil ? "新建工作区" : "重命名工作区").font(.headline)
            TextField("工作区名称", text: $workspaceNameDraft)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("工作区名称")
            Text("工作区用于组织项目与运行配置，无需选择目录。")
                .font(.caption).foregroundStyle(.secondary)
            if let error = projectsModel.operationError {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { isShowingWorkspaceEditor = false }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    let saved = if let id = renamingWorkspaceID {
                        projectsModel.renameWorkspace(id, name: workspaceNameDraft)
                    } else {
                        projectsModel.createWorkspace(name: workspaceNameDraft) != nil
                    }
                    if saved { isShowingWorkspaceEditor = false }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(workspaceNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || projectsModel.mutationsArePaused)
            }
        }
        .padding(24)
        .frame(width: 400)
    }

    private var projectsPage: some View {
        VStack(spacing: 14) {
            if let storageError = projectsModel.storageError {
                GroupBox {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "externaldrive.badge.exclamationmark")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("项目记录存储已暂停")
                                .fontWeight(.semibold)
                            Text(storageError)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("重新创建存储…") { isConfirmingProjectStoreReset = true }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
                .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.10)))
            }

            if let error = projectsModel.operationError {
                GroupBox {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel("项目操作失败，\(error)")
                .padding(14)
                .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.10)))
            } else if let message = projectsModel.resultMessage {
                Label(message, systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(message)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.10)))
            }

            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 14) {
                    projectList
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    projectDetail
                        .frame(width: min(max(geometry.size.width * 0.45, 420), 680))
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .background(AppTheme.canvas)
        .onAppear(perform: selectFirstProjectIfNeeded)
        .onChange(of: visibleProjectRecordIDs) { _, ids in
            selectedProjectIDs.formIntersection(ids)
            selectFirstProjectIfNeeded()
        }
    }

    private var runsPage: some View {
        runsPageContent
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .background(AppTheme.canvas)
        .onAppear {
            selectFirstRunConfigurationIfNeeded()
            loadRunTileOrder()
        }
        .onChange(of: projectsModel.currentWorkspace.id) { _, _ in
            loadRunTileOrder()
            draggingRunConfigurationID = nil
            runTileDropTargetID = nil
            hoveredRunTileConfigurationID = nil
            fullscreenRunConfigurationID = nil
        }
        .onChange(of: workspaceRunConfigurationIDs) { _, ids in
            let existing = Set(ids)
            if existing.isEmpty {
                selectedRunConfigurationIDs.removeAll()
                isSelectingRunConfigurations = false
            }
            let pruned = RunTileOrder.pruning(runTileOrder, to: existing)
            if pruned != runTileOrder {
                runTileOrder = pruned
                persistRunTileOrder()
            }
            if let fullscreenRunConfigurationID, !existing.contains(fullscreenRunConfigurationID) {
                self.fullscreenRunConfigurationID = nil
            }
            if let hoveredRunTileConfigurationID, !existing.contains(hoveredRunTileConfigurationID) {
                self.hoveredRunTileConfigurationID = nil
            }
            if let runTileDropTargetID, !existing.contains(runTileDropTargetID) {
                self.runTileDropTargetID = nil
            }
        }
        .onChange(of: projectsModel.workspaceRecords.map(\.id)) { _, projectIDs in
            if let runProjectFilterID, !projectIDs.contains(runProjectFilterID) {
                self.runProjectFilterID = nil
            }
        }
        .onChange(of: runProjectFilterID) { _, _ in
            if !visibleRunConfigurations.contains(where: { $0.id == selectedRunConfigurationID }) {
                selectedRunConfigurationID = visibleRunConfigurations.first?.id
            }
        }
        .onChange(of: runStatusFilter) { _, _ in
            if !visibleRunConfigurations.contains(where: { $0.id == selectedRunConfigurationID }) {
                selectedRunConfigurationID = visibleRunConfigurations.first?.id
            }
        }
        .onChange(of: visibleRunConfigurationIDs) { _, ids in
            selectedRunConfigurationIDs.formIntersection(ids)
            if workspaceRunConfigurationIDs.isEmpty {
                isSelectingRunConfigurations = false
            }
        }
        .onChange(of: runSearchText) { _, _ in
            if !visibleRunConfigurations.contains(where: { $0.id == selectedRunConfigurationID }) {
                selectedRunConfigurationID = visibleRunConfigurations.first?.id
            }
        }
    }

    private func runStorageErrorView(_ error: String) -> some View {
        GroupBox {
            Label("项目记录存储已暂停：\(error)", systemImage: "externaldrive.badge.exclamationmark")
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(28)
    }

    @ViewBuilder
    private var runsPageContent: some View {
        if let storageError = projectsModel.storageError {
            VStack {
                workspaceTabs
                runStorageErrorView(storageError)
            }
        } else if isRunTiled {
            runTiledContent
        } else {
            GeometryReader { geometry in
                let totalWidth = geometry.size.width
                let detailWidth = isRunDetailVisible ? resolvedRunDetailWidth(totalWidth: totalWidth) : 0
                let handleWidth = isRunDetailVisible ? runSplitHandleWidth : 0
                let listWidth = max(0, totalWidth - detailWidth - handleWidth)
                HStack(alignment: .top, spacing: 0) {
                    runConfigurationTable
                        .frame(width: listWidth)
                        .frame(maxHeight: .infinity)
                    if isRunDetailVisible {
                        runSplitHandle(totalWidth: totalWidth)
                            .frame(width: runSplitHandleWidth)
                            .frame(maxHeight: .infinity)
                        runConfigurationDetail
                            .frame(width: detailWidth)
                            .frame(maxHeight: .infinity)
                    }
                }
            }
        }
    }

    private var runEmptyDescription: String {
        runProjectFilterID == nil ? "在工作区保存名称、命令和工作目录；项目关联可选。" : "当前项目尚未保存运行配置。"
    }

    private let runSplitHandleWidth: CGFloat = 14
    private let runSplitMinimumDetailWidth: CGFloat = 380
    private let runSplitMinimumListWidth: CGFloat = 360

    private func resolvedRunDetailWidth(totalWidth: CGFloat) -> CGFloat {
        let defaultWidth = min(max(totalWidth * 0.45, 420), 680)
        return clampedRunDetailWidth(runDetailWidth ?? defaultWidth, totalWidth: totalWidth)
    }

    private func clampedRunDetailWidth(_ proposed: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let maxWidth = max(runSplitMinimumDetailWidth, totalWidth - runSplitMinimumListWidth - runSplitHandleWidth)
        return min(max(proposed, runSplitMinimumDetailWidth), maxWidth)
    }

    private func runSplitHandle(totalWidth: CGFloat) -> some View {
        let isActive = isRunSplitterHovering || runResizeStartWidth != nil
        return ZStack {
            Color.clear
            Capsule()
                .fill(isActive ? AppTheme.accent.opacity(0.55) : Color.primary.opacity(0.12))
                .frame(width: isActive ? 3 : 1)
                .frame(maxHeight: .infinity)
                .padding(.vertical, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            guard hovering != isRunSplitterHovering else { return }
            isRunSplitterHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if runResizeStartWidth == nil {
                        runResizeStartWidth = resolvedRunDetailWidth(totalWidth: totalWidth)
                    }
                    let startWidth = runResizeStartWidth ?? resolvedRunDetailWidth(totalWidth: totalWidth)
                    runDetailWidth = clampedRunDetailWidth(startWidth - value.translation.width, totalWidth: totalWidth)
                }
                .onEnded { _ in
                    runResizeStartWidth = nil
                }
        )
        .accessibilityLabel("调整运行配置列表与详情的宽度")
        .accessibilityHint("左右拖动以调整两侧宽度")
    }

    // MARK: - 运行配置平铺

    private let runTileCardHeight: CGFloat = 320
    private let runTiledMinimumCardsPerRow = 1
    private let runTiledMaximumCardsPerRow = 6

    private var workspaceRunConfigurationIDs: [String] {
        projectsModel.document.runConfigurations
            .filter { $0.workspaceID == projectsModel.currentWorkspace.id }
            .map(\.id)
    }

    private var runTileOrderStorageKey: String {
        "runTileOrder.\(projectsModel.currentWorkspace.id)"
    }

    private var tiledColumnCount: Int {
        min(max(runTiledCardsPerRow, runTiledMinimumCardsPerRow), runTiledMaximumCardsPerRow)
    }

    private var tiledColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: tiledColumnCount)
    }

    private var tiledRunConfigurations: [ProjectRunConfiguration] {
        RunTileOrder.arrange(visibleRunConfigurations, storedOrder: runTileOrder)
    }

    private func loadRunTileOrder() {
        runTileOrder = UserDefaults.standard.stringArray(forKey: runTileOrderStorageKey) ?? []
        if runTiledCardsPerRow != tiledColumnCount {
            runTiledCardsPerRow = tiledColumnCount
        }
    }

    private func persistRunTileOrder() {
        UserDefaults.standard.set(runTileOrder, forKey: runTileOrderStorageKey)
    }

    private func moveTiledConfiguration(_ draggedID: String, onto targetID: String, after: Bool) {
        let current = tiledRunConfigurations.map(\.id)
        let updated = RunTileOrder.moving(draggedID, to: targetID, after: after, in: current)
        guard updated != current else { return }
        runTileOrder = updated
        persistRunTileOrder()
    }

    private func toggleRunTileFullscreen(_ configuration: ProjectRunConfiguration) {
        withAnimation(.easeInOut(duration: 0.18)) {
            fullscreenRunConfigurationID = fullscreenRunConfigurationID == configuration.id ? nil : configuration.id
        }
    }

    private var fullscreenRunTiledConfiguration: ProjectRunConfiguration? {
        guard let id = fullscreenRunConfigurationID else { return nil }
        return tiledRunConfigurations.first { $0.id == id }
    }

    private func openRunConfigurationDetail(_ configuration: ProjectRunConfiguration) {
        selectedRunConfigurationID = configuration.id
        isRunDetailVisible = true
        fullscreenRunConfigurationID = nil
        withAnimation(.easeInOut(duration: 0.18)) { isRunTiled = false }
    }

    private var runTiledContent: some View {
        Group {
            if let configuration = fullscreenRunTiledConfiguration {
                runTileFullscreenCard(configuration)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if hasActiveRunFilters {
                        runTiledFilterBar
                            .padding(.bottom, 12)
                    }
                    if visibleRunConfigurations.isEmpty {
                        ContentUnavailableView {
                            Label(workspaceRunConfigurations.isEmpty ? "没有运行配置" : "没有匹配的运行配置", systemImage: "play.rectangle")
                        } description: {
                            Text(workspaceRunConfigurations.isEmpty ? runEmptyDescription : "试试其他关键词或筛选条件。")
                        } actions: {
                            if hasActiveRunFilters {
                                Button("清除筛选", action: clearRunFilters)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: tiledColumns, alignment: .leading, spacing: 12) {
                                ForEach(tiledRunConfigurations) { configuration in
                                    runTileCard(configuration)
                                }
                            }
                            .padding(.bottom, 8)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .sheet(item: $expandedTerminalConfiguration) { expandedTerminalView($0) }
    }

    private var runTiledFilterBar: some View {
        let projectTitle = runProjectFilterID.flatMap { id in
            projectsModel.workspaceRecords.first(where: { $0.id == id })?.title
        }
        let summary = RunSearchMatcher.activeFilterSummary(
            searchText: runSearchText,
            statusFilter: runStatusFilter,
            projectTitle: projectTitle
        )
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(AppTheme.accent)
            Text(summary.isEmpty ? "已启用筛选" : "当前筛选：\(summary)")
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("显示 \(visibleRunConfigurations.count)/\(workspaceRunConfigurationIDs.count) 项")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer(minLength: 0)
            Button("清除筛选", action: clearRunFilters)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppTheme.accent.opacity(0.16)))
    }

    private func runTileFullscreenCard(_ configuration: ProjectRunConfiguration) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let hasOutput = session?.hasTerminal == true
        return VStack(spacing: 0) {
            runTileCardHeader(configuration, project: project, state: state, cardWidth: .greatestFiniteMagnitude, fullscreen: true)
            Divider().opacity(0.5)
            runTileCardTerminal(
                configuration,
                session: session,
                hasOutput: hasOutput,
                expandedElsewhere: expandedTerminalConfiguration?.id == configuration.id,
                autoFocus: !runSearchIsFocused
            )
        }
        .background(AppTheme.cardRaised)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.12)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand { fullscreenRunConfigurationID = nil }
    }

    private func runTileCard(_ configuration: ProjectRunConfiguration) -> some View {
        GeometryReader { geometry in
            runTileCardBody(configuration, cardWidth: geometry.size.width)
        }
        .frame(height: runTileCardHeight)
    }

    private func runTileCardBody(_ configuration: ProjectRunConfiguration, cardWidth: CGFloat) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let hasOutput = session?.hasTerminal == true
        let expandedElsewhere = expandedTerminalConfiguration?.id == configuration.id
        let isDropTarget = runTileDropTargetID == configuration.id && draggingRunConfigurationID != configuration.id
        return VStack(spacing: 0) {
            // 右键菜单只挂在卡片头部。终端区域要保留终端自身的手势与右键行为，
            // 不能在终端上弹出「打开终端 / 编辑配置」这类配置菜单。
            runTileCardHeader(configuration, project: project, state: state, cardWidth: cardWidth)
                .contextMenu { runConfigurationMenu(configuration) }
            Divider().opacity(0.5)
            runTileCardTerminal(
                configuration,
                session: session,
                hasOutput: hasOutput,
                expandedElsewhere: expandedElsewhere,
                autoFocus: false
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: runTileCardHeight)
        .background(AppTheme.cardRaised)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.12))
        }
        .overlay(alignment: runTileDropAfter ? .trailing : .leading) {
            if isDropTarget {
                Capsule()
                    .fill(AppTheme.accent)
                    .frame(width: 4)
                    .padding(.vertical, 10)
                    .shadow(color: AppTheme.accent.opacity(0.6), radius: 4)
            }
        }
        .shadow(color: Color.black.opacity(0.05), radius: 5, x: 0, y: 2)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: isDropTarget)
        .onHover { hovering in
            if hovering {
                hoveredRunTileConfigurationID = configuration.id
            } else if hoveredRunTileConfigurationID == configuration.id {
                hoveredRunTileConfigurationID = nil
            }
        }
        .onDrop(
            of: [UTType.text],
            delegate: RunTileDropDelegate(
                targetID: configuration.id,
                cardWidth: cardWidth,
                draggingID: $draggingRunConfigurationID,
                dropTargetID: $runTileDropTargetID,
                dropAfter: $runTileDropAfter,
                move: { dragged, target, after in
                    moveTiledConfiguration(dragged, onto: target, after: after)
                }
            )
        )
    }

    private let runTileInlineActionsMinWidth: CGFloat = 430

    private func runTileCardHeader(
        _ configuration: ProjectRunConfiguration,
        project: ProjectRecord?,
        state: ProjectRunSessionState,
        cardWidth: CGFloat,
        fullscreen: Bool = false
    ) -> some View {
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let session = runCoordinator.session(for: configuration.id)
        let isClosing = session?.isClosing == true
        let canStart = state.canStart && configuration.isEnabled && !projectUnavailable
        let canStop = state.isLive && !isClosing
        let canRestart = state.canRestart && configuration.isEnabled && !projectUnavailable && !isClosing
        let showsInlineActions = fullscreen || cardWidth >= runTileInlineActionsMinWidth
        let isHovered = hoveredRunTileConfigurationID == configuration.id
        return HStack(spacing: 8) {
            if !fullscreen {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 26)
                    .contentShape(Rectangle())
                    .help("拖动以调整排列")
                    .onDrag {
                        draggingRunConfigurationID = configuration.id
                        return NSItemProvider(object: configuration.id as NSString)
                    } preview: {
                        runTileCardDragPreview(configuration)
                    }
                    .accessibilityLabel("拖动 \(configuration.name) 调整排列")
            }
            runConfigurationLogo(configuration, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(configuration.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(project?.title ?? (configuration.projectID == nil ? "独立运行" : configuration.missingProjectTitle))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            projectRunStatusBadge(state, isEnabled: configuration.isEnabled)
            if showsInlineActions {
                runTileCardActions(
                    configuration,
                    project: project,
                    state: state,
                    canStart: canStart,
                    canStop: canStop,
                    canRestart: canRestart,
                    fullscreen: fullscreen
                )
            }
            Menu {
                runConfigurationMenu(configuration)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(width: 24, height: 24)
            .help("更多操作")
            .accessibilityLabel("\(configuration.name) 的更多操作")
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .overlay(alignment: .trailing) {
            if !showsInlineActions && isHovered {
                runTileCardActions(
                    configuration,
                    project: project,
                    state: state,
                    canStart: canStart,
                    canStop: canStop,
                    canRestart: canRestart,
                    fullscreen: fullscreen
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(AppTheme.cardRaised, in: Capsule())
                .overlay(Capsule().stroke(AppTheme.accent.opacity(0.18)))
                .padding(.trailing, 6)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: isHovered)
    }

    private func runTileCardActions(
        _ configuration: ProjectRunConfiguration,
        project: ProjectRecord?,
        state: ProjectRunSessionState,
        canStart: Bool,
        canStop: Bool,
        canRestart: Bool,
        fullscreen: Bool
    ) -> some View {
        HStack(spacing: 1) {
            runTileActionButton(
                systemImage: "play.fill",
                tint: AppTheme.accent,
                disabled: !canStart,
                help: "启动运行",
                accessibilityLabel: "启动 \(configuration.name)"
            ) {
                run(configuration, project: project)
            }
            runTileActionButton(
                systemImage: state.stopActionSymbol,
                tint: .red,
                disabled: !canStop,
                help: state == .ready ? "关闭终端" : "停止运行",
                accessibilityLabel: "\(state.stopActionTitle) \(configuration.name)"
            ) {
                runCoordinator.stopOrCloseTerminal(configurationID: configuration.id)
            }
            runTileActionButton(
                systemImage: "arrow.clockwise",
                tint: .secondary,
                disabled: !canRestart,
                help: "重启运行",
                accessibilityLabel: "重启 \(configuration.name)"
            ) {
                runCoordinator.restart(configuration, project: project)
            }
            runTileActionButton(
                systemImage: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                tint: .secondary,
                disabled: false,
                help: fullscreen ? "退出全屏" : "全屏显示该配置",
                accessibilityLabel: fullscreen ? "退出全屏" : "全屏显示 \(configuration.name)"
            ) {
                toggleRunTileFullscreen(configuration)
            }
            runTileActionButton(
                systemImage: "info.circle",
                tint: .secondary,
                disabled: false,
                help: "查看配置详情",
                accessibilityLabel: "查看 \(configuration.name) 的详情"
            ) {
                openRunConfigurationDetail(configuration)
            }
        }
    }

    private func runTileActionButton(
        systemImage: String,
        tint: Color,
        disabled: Bool,
        help: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .opacity(disabled ? 0.4 : 1)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private func runTileCardTerminal(
        _ configuration: ProjectRunConfiguration,
        session: ProjectRunSession?,
        hasOutput: Bool,
        expandedElsewhere: Bool,
        autoFocus: Bool = false
    ) -> some View {
        if let session, hasOutput, !expandedElsewhere {
            ProjectTerminalView(terminalView: session.terminalView, autoFocus: autoFocus)
                .id(configuration.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("运行配置 \(configuration.name) 的终端")
        } else {
            VStack(spacing: 10) {
                Image(systemName: "terminal")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.white.opacity(0.5))
                Text(expandedElsewhere ? "终端已在独立窗口打开" : "终端会话尚未启动")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                if !expandedElsewhere {
                    Button("打开终端") {
                        runSearchIsFocused = false
                        runCoordinator.openTerminal(configuration)
                    }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!configuration.isEnabled || (configuration.projectID != nil && configuration.associatedProject(in: projectsModel.records) == nil))
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.055, green: 0.065, blue: 0.075))
        }
    }

    /// A lightweight floating snapshot of the card shown under the cursor while
    /// dragging, so the user can see the card being moved and where it will land.
    private func runTileCardDragPreview(_ configuration: ProjectRunConfiguration) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let state = runCoordinator.session(for: configuration.id)?.state ?? .inactive
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                runConfigurationLogo(configuration, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(configuration.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(project?.title ?? (configuration.projectID == nil ? "独立运行" : configuration.missingProjectTitle))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                projectRunStatusBadge(state, isEnabled: configuration.isEnabled)
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            Divider().opacity(0.5)
            ZStack {
                Color(red: 0.055, green: 0.065, blue: 0.075)
                Image(systemName: "terminal")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .frame(width: 300, height: 190)
        .background(AppTheme.cardRaised)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.45), lineWidth: 1.5))
        .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 8)
    }

    private var hasActiveRunFilters: Bool {
        !runSearchText.isEmpty || runStatusFilter != .all || runProjectFilterID != nil
    }

    private func clearRunFilters() {
        runSearchText = ""
        runStatusFilter = .all
        runProjectFilterID = nil
    }

    private var workspaceRunConfigurations: [ProjectRunConfiguration] {
        runCoordinator.runConfigurations(projectID: runProjectFilterID, workspaceID: projectsModel.currentWorkspace.id)
    }

    private var visibleRunConfigurations: [ProjectRunConfiguration] {
        runCoordinator.activeConfigurationsFirst(workspaceRunConfigurations).filter { configuration in
            let project = configuration.associatedProject(in: projectsModel.records)
            return runStatusFilter.includes(
                configuration,
                state: runCoordinator.session(for: configuration.id)?.state ?? .inactive,
                searchText: runSearchText,
                projectTitle: project?.title ?? (configuration.projectID == nil ? "" : configuration.missingProjectTitle),
                projectPath: project?.path ?? configuration.deletedProjectPath ?? "",
                ports: runListeningPorts(configuration),
                hasFailure: runCoordinator.session(for: configuration.id)?.failureMessage != nil
            )
        }
    }

    private var visibleRunConfigurationIDs: Set<String> {
        Set(visibleRunConfigurations.map(\.id))
    }

    private var selectedRunConfigurations: [ProjectRunConfiguration] {
        visibleRunConfigurations.filter { selectedRunConfigurationIDs.contains($0.id) }
    }

    private func runConfigurationSelectionBinding(_ configurationID: String) -> Binding<Bool> {
        Binding(
            get: { selectedRunConfigurationIDs.contains(configurationID) },
            set: { isSelected in
                if isSelected {
                    selectedRunConfigurationIDs.insert(configurationID)
                } else {
                    selectedRunConfigurationIDs.remove(configurationID)
                }
            }
        )
    }

    private var activeDeletionBanner: some View {
        let progress = runCoordinator.activeDeletionProgress
        let failureMessage = runCoordinator.activeDeletionFailureMessage
        let label: String = if let failureMessage {
            failureMessage
        } else if let progress, progress.total > 0 {
            "正在安全停止相关运行 (\(progress.stopped)/\(progress.total))，完成后删除保存内容…"
        } else {
            "正在删除保存内容…"
        }
        return HStack(spacing: 12) {
            if failureMessage != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Text(label)
                .font(.subheadline)
                .foregroundStyle(failureMessage != nil ? .primary : .secondary)
                .monospacedDigit()
            if runCoordinator.canEscapeActiveDeletion {
                Spacer(minLength: 8)
                Button("取消删除") {
                    runCoordinator.cancelActiveDeletion()
                }
                .controlSize(.small)
                Button("强制删除记录（跳过残留进程）", role: .destructive) {
                    runCoordinator.forceCompleteActiveDeletion()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(AppTheme.innerCard.opacity(0.65))
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }

    private var selectedRunConfiguration: ProjectRunConfiguration? {
        guard let selectedRunConfigurationID else { return visibleRunConfigurations.first }
        return visibleRunConfigurations.first { $0.id == selectedRunConfigurationID }
            ?? visibleRunConfigurations.first
    }

    private func requestRunAll() {
        guard runCoordinator.canStartBatch(in: visibleRunConfigurations) else { return }
        runCoordinator.startBatch(in: visibleRunConfigurations)
    }

    private func requestStopAll() {
        runCoordinator.stopBatch(in: visibleRunConfigurations, closeReadyTerminals: true)
    }

    private func selectFirstRunConfigurationIfNeeded() {
        if selectedRunConfigurationID == nil {
            selectedRunConfigurationID = visibleRunConfigurations.first?.id
        }
    }

    private var runConfigurationTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                workspaceTabs
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.top, 10)
            Divider().opacity(0.6)
            runListFilters.padding(14)
            if isSelectingRunConfigurations {
                runSelectionActionBar
            }
            if let notice = runCoordinator.batchActionNotice {
                runBatchActionNoticeBanner(notice)
            }
            if visibleRunConfigurations.isEmpty {
                ContentUnavailableView {
                    Label(workspaceRunConfigurations.isEmpty ? "没有运行配置" : "没有匹配的运行配置", systemImage: "play.rectangle")
                } description: {
                    Text(workspaceRunConfigurations.isEmpty ? runEmptyDescription : "试试其他关键词或筛选条件。")
                } actions: {
                    if hasActiveRunFilters {
                        Button("清除筛选", action: clearRunFilters)
                    } else {
                        Button("新建运行配置", action: beginCreatingRunConfiguration)
                            .disabled(projectsModel.mutationsArePaused)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    // Keep name, status and actions; add project, command, then ports as space permits.
                    let availableWidth = geometry.size.width - (isSelectingRunConfigurations ? 28 : 0)
                    let detailColumnCount = [444.0, 554, 604].filter { availableWidth >= $0 }.count
                    VStack(spacing: 0) {
                        runTableHeader(detailColumnCount: detailColumnCount)
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                ForEach(visibleRunConfigurations) { configuration in
                                    runConfigurationRow(configuration, detailColumnCount: detailColumnCount)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
            HStack {
                Text("共 \(visibleRunConfigurations.count) 个运行配置")
                Spacer()
                if isSelectingRunConfigurations {
                    Text("已选择 \(selectedRunConfigurationIDs.count) 项")
                } else {
                    Text("\(visibleRunConfigurations.filter { runCoordinator.session(for: $0.id)?.state.isLive == true }.count) 个活动会话")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(18)
        }
        .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.10)))
    }

    private var runListFilters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                runSearchField.frame(maxWidth: 260)
                runStatusPicker
                runProjectPicker
                Spacer(minLength: 0)
                runSelectionToggleButton
            }
            VStack(alignment: .leading, spacing: 8) {
                runSearchField
                HStack(spacing: 8) {
                    runStatusPicker
                    runProjectPicker
                    Spacer(minLength: 0)
                    runSelectionToggleButton
                }
            }
        }
        .font(.system(size: 12))
        .controlSize(.regular)
        .lineLimit(1)
    }

    private var runSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索…", text: $runSearchText)
                .textFieldStyle(.plain)
                .focused($runSearchIsFocused)
                .accessibilityLabel("搜索运行配置")
            if !runSearchText.isEmpty {
                Button { runSearchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .frame(minWidth: 140, maxWidth: .infinity)
        .frame(height: 30)
        .background(AppTheme.innerCard.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.primary.opacity(0.08)))
        .help("搜索配置名称、命令、项目、目录、网页、端口（支持空格多词）")
    }

    private var runStatusPicker: some View {
        Picker("状态", selection: $runStatusFilter) {
            ForEach(RunListStatusFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden().frame(width: 96)
        .accessibilityLabel("按状态筛选运行配置")
    }

    private var runProjectPicker: some View {
        Picker("筛选项目", selection: $runProjectFilterID) {
            Text("全部项目").tag(Optional<String>.none)
            ForEach(projectsModel.workspaceRecords) { Text($0.title).tag(Optional($0.id)) }
        }
        .labelsHidden().frame(width: 96)
        .accessibilityLabel("按项目筛选运行配置")
    }

    private var runSelectionToggleButton: some View {
        Button(isSelectingRunConfigurations ? "取消多选" : "多选") {
            selectedRunConfigurationIDs.removeAll()
            isSelectingRunConfigurations.toggle()
        }
        .fixedSize()
        .disabled(visibleRunConfigurations.isEmpty && !isSelectingRunConfigurations)
    }

    private func runBatchActionNoticeBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(AppTheme.accent)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Button {
                runCoordinator.clearBatchActionNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭批量操作提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.accent.opacity(0.20)))
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private var runSelectionActionBar: some View {
        let targets = selectedRunConfigurations
        let hasDisabledTarget = targets.contains { !$0.isEnabled }
        let hasEnabledTarget = targets.contains { $0.isEnabled }
        return HStack(spacing: 8) {
            Button("全选") {
                selectedRunConfigurationIDs = visibleRunConfigurationIDs
            }
            .disabled(selectedRunConfigurationIDs == visibleRunConfigurationIDs || visibleRunConfigurationIDs.isEmpty)
            Text("已选择 \(selectedRunConfigurationIDs.count) 项")
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("启用所选") {
                _ = runCoordinator.setRunConfigurationsEnabled(targets, isEnabled: true)
            }
            .disabled(!hasDisabledTarget || projectsModel.mutationsArePaused || runCoordinator.activeDeletion != nil)
            Button("禁用所选") {
                _ = runCoordinator.setRunConfigurationsEnabled(targets, isEnabled: false)
            }
            .disabled(!hasEnabledTarget || projectsModel.mutationsArePaused || runCoordinator.activeDeletion != nil)
            .help("批量禁用所选运行配置（活动会话将自动跳过）")
            Button("删除所选 (\(selectedRunConfigurationIDs.count))…", role: .destructive) {
                runCoordinator.requestDeletion(configurationIDs: selectedRunConfigurationIDs)
            }
            .disabled(selectedRunConfigurationIDs.isEmpty || projectsModel.mutationsArePaused || runCoordinator.activeDeletion != nil)
        }
        .font(.caption)
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
    }

    private var runBatchActions: some View {
        let startCount = runCoordinator.batchStartCandidates(in: visibleRunConfigurations).count
        let closesTerminals = runCoordinator.canCloseBatch(in: visibleRunConfigurations)
        return HStack(spacing: 8) {
            Button(action: requestRunAll) {
                Label(startCount > 1 ? "全部启动 (\(startCount))" : "全部启动", systemImage: "play.fill")
            }
            .tint(AppTheme.accent)
            .disabled(startCount == 0)
            .help("启动当前筛选结果中的运行配置")
            Button(role: .destructive, action: requestStopAll) {
                Label(closesTerminals ? "全部关闭" : "全部暂停", systemImage: closesTerminals ? "xmark" : "pause.fill")
            }
            .tint(.red)
            .disabled(!runCoordinator.canStopBatch(in: visibleRunConfigurations))
            .help(closesTerminals ? "关闭当前筛选结果中的全部就绪终端" : "向当前筛选结果中的活动会话发送 Ctrl+C，保留终端会话")
        }
        .buttonStyle(.bordered).fixedSize()
    }

    private func runTableHeader(detailColumnCount: Int) -> some View {
        HStack(spacing: 10) {
            if isSelectingRunConfigurations { Color.clear.frame(width: 18) }
            Text("名称").frame(minWidth: detailColumnCount > 0 ? 128 : 0, maxWidth: .infinity, alignment: .leading)
            Text("状态").frame(width: 76, alignment: .leading)
            if detailColumnCount >= 1 {
                Text("关联项目").frame(width: 90, alignment: .leading)
            }
            if detailColumnCount >= 2 {
                Text("命令 / 启动方式").frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
            }
            if detailColumnCount >= 3 {
                Text("端口").frame(width: 40, alignment: .leading)
            }
            Text("操作").frame(width: 94)
        }
        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).frame(height: 36)
        .background(AppTheme.innerCard.opacity(0.45))
        .accessibilityHidden(true)
    }

    private func runConfigurationRow(_ configuration: ProjectRunConfiguration, detailColumnCount: Int) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let state = runCoordinator.session(for: configuration.id)?.state ?? .inactive
        let isSelected = isRunDetailVisible && selectedRunConfiguration?.id == configuration.id
        let projectTitle = project?.title ?? (configuration.projectID == nil ? "" : configuration.missingProjectTitle)
        let matchHint = RunSearchMatcher.hiddenMatchHint(
            for: configuration,
            searchText: runSearchText,
            projectTitle: projectTitle,
            projectPath: project?.path ?? configuration.deletedProjectPath ?? "",
            ports: runListeningPorts(configuration),
            detailColumnCount: detailColumnCount
        )
        return HStack(spacing: 10) {
            if isSelectingRunConfigurations {
                Toggle("", isOn: runConfigurationSelectionBinding(configuration.id))
                    .labelsHidden().toggleStyle(.checkbox).frame(width: 18)
                    .accessibilityLabel("选择 \(configuration.name)")
            }
            Button {
                if isSelectingRunConfigurations {
                    if selectedRunConfigurationIDs.contains(configuration.id) {
                        selectedRunConfigurationIDs.remove(configuration.id)
                    } else {
                        selectedRunConfigurationIDs.insert(configuration.id)
                    }
                } else {
                    runSearchIsFocused = false
                    selectedRunConfigurationID = configuration.id
                    isRunDetailVisible = true
                }
            } label: {
                HStack(spacing: 10) {
                    HStack(spacing: 9) {
                        runConfigurationLogo(configuration, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(configuration.name).fontWeight(.medium).lineLimit(1)
                            if let matchHint {
                                Text("\(matchHint.label)：\(matchHint.snippet)")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .help("\(matchHint.label)：\(matchHint.fullValue)")
                            }
                        }
                    }
                    .frame(minWidth: detailColumnCount > 0 ? 128 : 0, maxWidth: .infinity, alignment: .leading)
                    projectRunStatusBadge(state, isEnabled: configuration.isEnabled)
                        .frame(width: 76, alignment: .leading)
                    if detailColumnCount >= 1 {
                        HStack(spacing: 6) {
                            Image(systemName: project == nil ? "link.badge.plus" : "folder.fill")
                                .foregroundStyle(project == nil ? Color.secondary : AppTheme.accent)
                            Text(project?.title ?? (configuration.projectID == nil ? "未关联" : configuration.missingProjectTitle))
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: 90, alignment: .leading)
                    }
                    if detailColumnCount >= 2 {
                        Text(configuration.command).font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary).lineLimit(1)
                            .frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
                    }
                    if detailColumnCount >= 3 {
                        Text(runPortsText(configuration)).monospacedDigit()
                            .foregroundStyle(.secondary).lineLimit(1)
                            .frame(width: 40, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 58)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(configuration.name)，\(configuration.isEnabled ? state.statusTitle : "已禁用")，\(configuration.command)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            HStack(spacing: 4) {
                Button {
                    if state.isLive { runCoordinator.stopOrCloseTerminal(configurationID: configuration.id) }
                    else { run(configuration, project: project) }
                } label: {
                    Label(state.isLive ? state.stopActionTitle : "启动", systemImage: state.isLive ? state.stopActionSymbol : "play.fill")
                        .font(.system(size: 11, weight: .medium)).frame(width: 62, height: 28)
                        .foregroundStyle(state.isLive ? Color.red : AppTheme.accent)
                        .background((state.isLive ? Color.red : AppTheme.accent).opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(state.isLive ? Color.red.opacity(0.3) : Color.clear))
                }
                .buttonStyle(.plain)
                .disabled(state == .stopping || (!state.isLive && (!configuration.isEnabled || (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true)))
                .help(state == .ready ? "关闭终端" : (state.isLive ? "停止运行" : "启动运行"))
                .accessibilityLabel("\(state.isLive ? state.stopActionTitle : "启动") \(configuration.name)")
                Menu {
                    runConfigurationMenu(configuration)
                } label: {
                    moreActionsMenuLabel()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .help("更多操作")
                .accessibilityLabel("\(configuration.name) 的更多操作")
            }
            .frame(width: 94)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .background(isSelected ? AppTheme.accent.opacity(0.10) : Color.clear)
        .overlay(alignment: .bottom) { Divider().opacity(0.45) }
        .contextMenu { runConfigurationMenu(configuration) }
    }

    private func runConfigurationIcon(size: CGFloat) -> some View {
        Image(systemName: "terminal.fill")
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(AppTheme.accent.gradient, in: RoundedRectangle(cornerRadius: size * 0.22))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func runConfigurationLogo(_ configuration: ProjectRunConfiguration, size: CGFloat) -> some View {
        if let brand = runConfigurationBrand(configuration) {
            runtimeLogo(brand, size: size, padding: size * 7 / 40, cornerRadius: size * 9 / 40)
        } else {
            runConfigurationIcon(size: size)
        }
    }

    private func runListeningPorts(_ configuration: ProjectRunConfiguration) -> [Int] {
        runCoordinator.listeningPorts(for: configuration.id)
    }

    private func runPortsText(_ configuration: ProjectRunConfiguration) -> String {
        guard let session = runCoordinator.session(for: configuration.id),
              session.state == .running || session.state == .ready else { return "—" }
        guard let bindings = runCoordinator.listenerBindings(for: configuration.id) else { return "未知" }
        let ports = Set(bindings.map(\.port)).sorted()
        return ports.isEmpty ? "无监听" : ports.map(String.init).joined(separator: ", ")
    }

    @ViewBuilder
    private var runConfigurationDetail: some View {
        if let configuration = selectedRunConfiguration {
            runConfigurationDetailCard(configuration)
        } else {
            ContentUnavailableView("选择一个运行配置", systemImage: "play.rectangle", description: Text("在左侧查看配置，选择后显示详情。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.10)))
        }
    }

    private func runConfigurationDetailCard(_ configuration: ProjectRunConfiguration) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        return VStack(alignment: .leading, spacing: 0) {
            runInspectorHeader(configuration)
            Divider().opacity(0.6)
            HStack(spacing: 0) {
                ForEach(["终端", "详情", "关联项目"], id: \.self) { tab in
                    Button { runDetailTab = tab } label: {
                        Label(tab, systemImage: tab == "终端" ? "terminal" : (tab == "详情" ? "doc.text" : "folder"))
                            .font(.system(size: 13, weight: runDetailTab == tab ? .semibold : .regular))
                            .foregroundStyle(runDetailTab == tab ? AppTheme.accent : Color.secondary)
                            .frame(height: 38)
                            .overlay(alignment: .bottom) {
                                if runDetailTab == tab { Rectangle().fill(AppTheme.accent).frame(height: 2) }
                            }
                            .padding(.horizontal, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(runDetailTab == tab ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            Divider().opacity(0.6)
            if runDetailTab == "终端" {
                runTerminalPanel(configuration)
                    .padding(.horizontal, 14).padding(.top, 14)
                if let failure = session?.failureMessage {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .lineLimit(3).textSelection(.enabled)
                        .padding(.horizontal, 20).padding(.top, 12)
                }
                runSessionSummary(configuration)
                    .padding(20)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if runDetailTab == "关联项目" {
                            if let project {
                                runDetailRow("名称") { Text(project.title).textSelection(.enabled) }
                                runDetailRow("项目路径") { runDetailField(project.path) }
                                Button {
                                    openProject(project)
                                } label: { Label("查看项目详情", systemImage: "arrow.up.right") }
                                .padding(.top, 16)
                            } else {
                                ContentUnavailableView(configuration.projectID == nil ? "未关联项目" : "关联项目已失效", systemImage: "folder", description: Text("在编辑配置中选择项目，或保留为独立运行配置。"))
                                Button("编辑关联", action: { beginEditingRunConfiguration(configuration) })
                                    .disabled(projectsModel.mutationsArePaused)
                            }
                        } else {
                            runDetailRow("名称") { Text(configuration.name).textSelection(.enabled) }
                            runDetailRow("关联项目") {
                                if let project {
                                    Button {
                                        openProject(project)
                                    } label: { Label(project.title, systemImage: "folder.fill").lineLimit(1) }
                                    .buttonStyle(.plain).foregroundStyle(AppTheme.accent)
                                } else {
                                    Text(configuration.projectID == nil ? "独立运行" : configuration.missingProjectTitle)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            runDetailRow("命令") { runDetailField(configuration.command) }
                            runDetailRow("工作目录") {
                                runDetailField(configuration.workingDirectory.isEmpty ? (project?.path ?? (configuration.projectID == nil ? "默认：当前用户目录" : "默认：关联项目目录（已失效）")) : configuration.workingDirectory)
                            }
                            runDetailRow("关联网页") {
                                if let address = configuration.webURL, !address.isEmpty {
                                    Button {
                                        _ = runCoordinator.openWebPage(for: configuration)
                                    } label: {
                                        Label(address, systemImage: "safari")
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(AppTheme.accent)
                                    .help("在默认浏览器打开")
                                    .disabled(!runCoordinator.canOpenWebPage(for: configuration))
                                } else {
                                    Text("未配置").foregroundStyle(.secondary)
                                }
                            }
                            if configuration.autoOpenWeb, configuration.webURL?.isEmpty == false {
                                runDetailRow("自动打开") {
                                    Text("运行 \(configuration.autoOpenWebDelaySeconds) 秒后打开")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            runDetailRow("端口") { Text(runPortsText(configuration)).foregroundStyle(.secondary) }
                            if let execution = session?.currentExecution {
                                runDetailRow("运行目录") { runDetailField(execution.workingDirectory ?? "尚未解析") }
                            }
                            runDetailRow("运行状态", showsDivider: false) { projectRunState(state).font(.caption) }
                            if runCoordinator.hasCommandDraft(configurationID: configuration.id) {
                                Label("命令修改将在成功启动后保存", systemImage: "clock.arrow.circlepath")
                                    .font(.caption).foregroundStyle(.secondary).padding(.vertical, 10)
                            }
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.10)))
        .sheet(item: $expandedTerminalConfiguration) { expandedTerminalView($0) }
    }

    private func runInspectorHeader(_ configuration: ProjectRunConfiguration) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let cannotEdit = projectsModel.mutationsArePaused || runCoordinator.activeDeletion?.configurationIDs.contains(configuration.id) == true
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                runConfigurationLogo(configuration, size: 56)
                Text(configuration.name).font(.system(size: 20, weight: .bold))
                    .lineLimit(2).textSelection(.enabled).layoutPriority(1)
                Button { beginEditingRunConfiguration(configuration) } label: { Image(systemName: "pencil") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("编辑配置").accessibilityLabel("编辑 \(configuration.name)")
                    .disabled(cannotEdit)
                if configuration.webURL?.isEmpty == false {
                    Button {
                        _ = runCoordinator.openWebPage(for: configuration)
                    } label: {
                        Image(systemName: "globe")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.accent)
                    .help("在默认浏览器打开网页")
                    .accessibilityLabel("在默认浏览器打开网页")
                    .disabled(!runCoordinator.canOpenWebPage(for: configuration))
                }
                Spacer(minLength: 0)
                projectRunStatusBadge(state, isEnabled: configuration.isEnabled)
                Button {
                    isRunDetailVisible = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("关闭详情面板（不会关闭终端）")
                .accessibilityLabel("关闭运行配置详情面板")
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("关联项目").foregroundStyle(.secondary)
                    if let project {
                        Button { runDetailTab = "关联项目" } label: { Label(project.title, systemImage: "folder.fill").lineLimit(1) }
                            .buttonStyle(.plain).foregroundStyle(AppTheme.accent).help(project.title)
                    } else {
                        Text(configuration.projectID == nil ? "未关联" : configuration.missingProjectTitle)
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider().frame(height: 44)
                VStack(alignment: .leading, spacing: 6) {
                    Text("命令").foregroundStyle(.secondary)
                    Text(state.isLive ? (session?.currentExecution?.command ?? configuration.command) : configuration.command)
                        .font(.caption.monospaced()).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 5))
                        .help(state.isLive ? (session?.currentExecution?.command ?? configuration.command) : configuration.command)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider().frame(height: 44)
                VStack(alignment: .leading, spacing: 8) {
                    Text("端口").foregroundStyle(.secondary)
                    Text(runPortsText(configuration)).monospacedDigit().lineLimit(1)
                        .help(runPortsText(configuration))
                }
                .frame(width: 58, alignment: .leading)
            }
            .font(.system(size: 12))
            HStack(spacing: 10) {
                Button { run(configuration, project: project) } label: {
                    Label("启动", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .tint(AppTheme.accent)
                .disabled(!state.canStart || !configuration.isEnabled || projectUnavailable)
                Button { runCoordinator.stopOrCloseTerminal(configurationID: configuration.id) } label: {
                    Label(state.stopActionTitle, systemImage: state.stopActionSymbol).frame(maxWidth: .infinity)
                }
                .tint(.red)
                .disabled(!state.isLive || session?.isClosing == true)
                .help(state == .ready ? "关闭终端" : "发送 Ctrl+C，中断当前命令并保留终端")
                Button {
                    runCoordinator.restart(configuration, project: project)
                } label: { Label("重启", systemImage: "arrow.clockwise").frame(maxWidth: .infinity) }
                .disabled(!configuration.isEnabled || !state.canRestart || session?.isClosing == true || projectUnavailable)
                Button { beginEditingRunConfiguration(configuration) } label: {
                    Label("编辑", systemImage: "pencil").frame(maxWidth: .infinity)
                }
                .disabled(cannotEdit)
                Menu { runConfigurationMenu(configuration) } label: { Text("更多") }
                    .fixedSize()
            }
            .buttonStyle(.bordered).controlSize(.large)
        }
        .padding(20)
    }

    private func runSessionSummary(_ configuration: ProjectRunConfiguration) -> some View {
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        return TimelineView(.periodic(from: .now, by: 2)) { _ in
            HStack(spacing: 8) {
                Circle().fill(configuration.isEnabled ? overviewRunColor(state) : Color.secondary).frame(width: 7, height: 7)
                if state == .running, let startedAt = session?.startedAt {
                    Text("运行时间").foregroundStyle(.secondary)
                    Text(startedAt, style: .timer).monospacedDigit().fixedSize()
                } else {
                    Text(configuration.isEnabled ? state.statusTitle : "已禁用").foregroundStyle(.secondary)
                }
                if let exitCode = session?.lastExitCode {
                    Text("配置退出码 \(exitCode)").monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Divider().frame(height: 12)
                Text("内存").foregroundStyle(.secondary)
                Text(state.isLive ? session?.physicalMemoryBytes.map(byteCount) ?? "未知" : "—").monospacedDigit()
                Divider().frame(height: 12)
                Text("端口").foregroundStyle(.secondary)
                Text(runPortsText(configuration)).monospacedDigit().lineLimit(1)
            }
            .font(.caption)
            .padding(.top, 14)
            .overlay(alignment: .top) { Divider().opacity(0.6) }
        }
    }

    @ViewBuilder
    private func runConfigurationMenu(_ configuration: ProjectRunConfiguration) -> some View {
        let state = runCoordinator.session(for: configuration.id)?.state ?? .inactive
        Button("打开终端") {
            runSearchIsFocused = false
            selectedRunConfigurationID = configuration.id
            isRunDetailVisible = true
            runDetailTab = "终端"
            runCoordinator.openTerminal(configuration)
        }
        if configuration.webURL?.isEmpty == false {
            Button {
                _ = runCoordinator.openWebPage(for: configuration)
            } label: {
                Label("打开网页", systemImage: "globe")
            }
            .disabled(!runCoordinator.canOpenWebPage(for: configuration))
        }
        Button("编辑配置") { beginEditingRunConfiguration(configuration) }
            .disabled(projectsModel.mutationsArePaused || runCoordinator.activeDeletion?.configurationIDs.contains(configuration.id) == true)
        Button("复制配置") { beginDuplicatingRunConfiguration(configuration) }
            .disabled(projectsModel.mutationsArePaused)
        workspaceMoveButton(.configuration(configuration.id))
        Button(configuration.isEnabled ? "禁用配置" : "启用配置") {
            runCoordinator.setRunConfigurationEnabled(configuration, isEnabled: !configuration.isEnabled)
        }
        .disabled(projectsModel.mutationsArePaused || (configuration.isEnabled && state.isLive))
        Divider()
        Button("删除配置…", role: .destructive) { runCoordinator.requestDeletion(configurationID: configuration.id) }
            .disabled(projectsModel.mutationsArePaused || runCoordinator.activeDeletion != nil)
    }

    private func beginDuplicatingRunConfiguration(_ configuration: ProjectRunConfiguration) {
        beginEditingRunConfiguration(configuration)
        editingRunConfiguration = nil
        runConfigurationCommandNeedsInitialValue = false
        if runConfigurationProjectID == nil { runConfigurationProjectID = "" }
        runConfigurationName = "\(configuration.name) 副本"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            runConfigurationEditorPresentation = RunConfigurationEditorPresentation(configuration: nil)
        }
    }

    private func terminalToolbarIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
    }

    private func runTerminalPanel(_ configuration: ProjectRunConfiguration) -> some View {
        let session = runCoordinator.session(for: configuration.id)
        let terminal = session?.terminalView as? AdaptiveProjectRunTerminalView
        let hasOutput = session?.hasTerminal == true
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("\(configuration.name) · 终端").font(.callout).lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    guard let terminal else { return }
                    if terminal.selectedRange().length > 0 {
                        terminal.copy(terminal)
                    } else {
                        let text = terminal.copyableBufferText()
                        guard !text.isEmpty else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                } label: { terminalToolbarIcon("doc.on.doc") }
                .disabled(!hasOutput || terminal == nil)
                .help("复制全部终端输出（有选中内容时复制选中）").accessibilityLabel("复制终端输出")
                Button { expandedTerminalConfiguration = configuration } label: {
                    terminalToolbarIcon("arrow.up.left.and.arrow.down.right")
                }
                .disabled(!hasOutput)
                .help("放大终端").accessibilityLabel("放大终端")
                Button { runCoordinator.clearTerminal(configurationID: configuration.id) } label: {
                    terminalToolbarIcon("trash")
                }
                .disabled(!hasOutput)
                .help("清空终端输出").accessibilityLabel("清空终端输出")
                if hasOutput {
                    Button { runCoordinator.closeTerminal(configurationID: configuration.id) } label: { terminalToolbarIcon("xmark") }
                        .help("关闭终端").accessibilityLabel("关闭终端")
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 16).frame(height: 42)
            .background(Color(white: 0.18))
            if let session, hasOutput, expandedTerminalConfiguration?.id != configuration.id {
                ProjectTerminalView(terminalView: session.terminalView, autoFocus: !runSearchIsFocused)
                    .id(configuration.id)
                    .frame(minHeight: 180, maxHeight: .infinity)
                    .accessibilityLabel("运行配置 \(configuration.name) 的终端")
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "terminal").font(.system(size: 30, weight: .light))
                        .foregroundStyle(.white.opacity(0.5))
                    Text(hasOutput ? "终端已在独立窗口打开" : "终端会话尚未启动")
                        .font(.headline).foregroundStyle(.white.opacity(0.9))
                    Text(hasOutput ? "关闭放大窗口后，终端会回到这里" : "打开终端后可直接输入命令，或点击启动执行配置命令")
                        .font(.callout).foregroundStyle(.white.opacity(0.5))
                        .multilineTextAlignment(.center)
                    if !hasOutput {
                        Button("打开终端") {
                            runSearchIsFocused = false
                            runCoordinator.openTerminal(configuration)
                        }
                            .disabled(!configuration.isEnabled || (configuration.projectID != nil && configuration.associatedProject(in: projectsModel.records) == nil))
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
                .background(Color(red: 0.055, green: 0.065, blue: 0.075))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1)))
    }

    private func expandedTerminalView(_ configuration: ProjectRunConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(configuration.name).font(.title2.bold())
                Spacer()
                Button("清空") { runCoordinator.clearTerminal(configurationID: configuration.id) }
                    .disabled(runCoordinator.session(for: configuration.id)?.hasTerminal != true)
                Button("关闭") { expandedTerminalConfiguration = nil }
                    .keyboardShortcut(.cancelAction)
            }
            if let session = runCoordinator.session(for: configuration.id), session.hasTerminal {
                ProjectTerminalView(terminalView: session.terminalView)
                    .frame(minWidth: 780, minHeight: 480)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                ContentUnavailableView("终端会话不可用", systemImage: "terminal")
                    .frame(minWidth: 780, minHeight: 480)
            }
        }
        .padding(20)
        .frame(minWidth: 820, minHeight: 560)
    }

    private func runDetailRow<Content: View>(
        _ title: String,
        showsDivider: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 18) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            if showsDivider { Divider().opacity(0.45) }
        }
    }

    private func runDetailField(_ value: String) -> some View {
        let showsCopyButton = hoveredPath == value || focusedCopyPath == value || copiedPath == value

        return HStack(spacing: 8) {
            Text(value)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
            copyButton(value, help: "复制")
                .opacity(showsCopyButton ? 1 : 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 8))
        .help(value)
        .contentShape(Rectangle())
        .onHover { isHovering in
            if isHovering {
                hoveredPath = value
            } else if hoveredPath == value {
                hoveredPath = nil
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showsCopyButton)
    }

    private func projectRunStatusBadge(
        _ state: ProjectRunSessionState,
        isEnabled: Bool = true
    ) -> some View {
        let badge: (title: String, symbol: String, color: Color) = if !isEnabled {
            ("已禁用", "pause.circle.fill", .secondary)
        } else {
            switch state {
            case .inactive: ("未启动", "circle.fill", .secondary)
            case .starting: ("正在启动", "hourglass", .blue)
            case .running: ("执行中", "checkmark.circle.fill", .green)
            case .ready: ("终端就绪", "terminal", .blue)
            case .stopping: ("正在停止", "stop.circle.fill", .orange)
            case .stopFailed: ("停止失败", "exclamationmark.triangle.fill", .orange)
            case .restarting: ("正在重启", "arrow.clockwise.circle.fill", .blue)
            case .restartFailed: ("重启失败", "exclamationmark.triangle.fill", .orange)
            case .stopped: ("已结束", "checkmark.circle.fill", .secondary)
            case let .exited(code): (code == 0 ? "已结束" : "异常退出", code == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill", code == 0 ? .secondary : .orange)
            case .launchFailed: ("启动失败", "exclamationmark.triangle.fill", .orange)
            }
        }
        return Label(badge.title, systemImage: badge.symbol)
            .font(.caption2.weight(.semibold))
            .fixedSize()
            .foregroundStyle(badge.color)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(badge.color.opacity(0.13), in: Capsule())
    }

    @ViewBuilder
    private func projectRunState(_ state: ProjectRunSessionState) -> some View {
        switch state {
        case .inactive:
            Label("未启动", systemImage: "pause.circle")
                .foregroundStyle(.secondary)
        case .starting:
            Label("正在启动", systemImage: "hourglass")
                .foregroundStyle(.secondary)
        case .ready:
            Label("终端就绪", systemImage: "terminal").foregroundStyle(.blue)
        case .running:
            Label("正在运行", systemImage: "play.circle.fill")
                .foregroundStyle(.green)
        case .stopping:
            Label("正在停止", systemImage: "stop.circle")
                .foregroundStyle(.orange)
        case let .stopFailed(message):
            Label("停止失败：\(message)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .restarting:
            Label("正在重启", systemImage: "arrow.clockwise.circle.fill")
                .foregroundStyle(.blue)
        case let .restartFailed(message):
            Label("重启失败：\(message)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case let .stopped(code):
            Label("用户主动停止 · 退出码 \(code)", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        case let .exited(code):
            Label("已退出（退出码 \(code)）", systemImage: code == 0 ? "checkmark.circle" : "xmark.circle")
                .foregroundStyle(code == 0 ? Color.secondary : Color.orange)
        case let .launchFailed(message):
            Label("启动失败：\(message)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private func run(_ configuration: ProjectRunConfiguration, project: ProjectRecord?) {
        switch runCoordinator.run(configuration, project: project) {
        case .started:
            selectedRunConfigurationID = configuration.id
            isRunDetailVisible = true
        case .rejected:
            break
        }
    }

    private func runConfigurationEditor(presentation: RunConfigurationEditorPresentation) -> some View {
        let isEditing = presentation.configuration != nil
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: isEditing ? "slider.horizontal.3" : "plus")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(AppTheme.accent.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(isEditing ? "编辑运行配置" : "新建运行配置")
                        .font(.headline.weight(.semibold))
                    Text("设置工作区运行命令，项目关联可选")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { runConfigurationEditorPresentation = nil } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("取消编辑运行配置")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    runConfigurationEditorField("项目", systemImage: "folder") {
                        Picker("项目", selection: $runConfigurationProjectID) {
                            Text("不关联项目").tag(Optional(""))
                            if let configuration = editingRunConfiguration,
                               configuration.projectID != nil,
                               configuration.associatedProject(in: projectsModel.records) == nil {
                                Text(configuration.missingProjectTitle).tag(nil as String?)
                            }
                            ForEach(projectsModel.workspaceRecords) { project in
                                Text(project.title).tag(Optional(project.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .accessibilityLabel("运行配置关联项目（可选）")
                        if let projectID = runConfigurationProjectID,
                           let injection = projectsModel.records.first(where: { $0.id == projectID })?.normalizedEnvironmentInjectionCommand {
                            Text("启动前将先执行项目环境注入：\(injection)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if let path = editingRunConfiguration?.deletedProjectPath {
                            Text("原项目目录：\(path)")
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }

                    runConfigurationEditorField("名称", systemImage: "textformat") {
                        TextField("例如：前端开发服务器", text: $runConfigurationName)
                            .textFieldStyle(.plain)
                            .focused($runConfigurationNameIsFocused)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(0.11))
                            }
                            .accessibilityLabel("运行配置名称")
                    }

                    runConfigurationEditorField("命令", systemImage: "terminal") {
                        TextEditor(text: Binding(
                            get: {
                                runConfigurationCommandNeedsInitialValue
                                    ? (presentation.configuration?.command ?? runConfigurationCommand)
                                    : runConfigurationCommand
                            },
                            set: {
                                if runConfigurationCommandNeedsInitialValue,
                                   $0.isEmpty,
                                   presentation.configuration?.command.isEmpty == false {
                                    return
                                }
                                runConfigurationCommandNeedsInitialValue = false
                                runConfigurationCommand = $0
                            }
                        ))
                            .font(.body.monospaced())
                            .scrollContentBackground(.hidden)
                            .scrollIndicators(.hidden)
                            .frame(height: 72)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(0.11))
                            }
                            .accessibilityLabel("运行命令")
                            .onAppear {
                                if let command = presentation.configuration?.command {
                                    DispatchQueue.main.async {
                                        runConfigurationCommand = command
                                        runConfigurationCommandNeedsInitialValue = false
                                    }
                                }
                            }
                    }

                    runConfigurationEditorField("工作目录", systemImage: "location") {
                        TextField("留空使用默认目录", text: $runConfigurationWorkingDirectory)
                            .textFieldStyle(.plain)
                            .font(.body.monospaced())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(0.11))
                            }
                            .accessibilityLabel("绝对、项目相对或默认工作目录")
                    }

                    runConfigurationEditorField("关联网页", systemImage: "safari") {
                        TextField("例如：https://localhost:3000", text: $runConfigurationWebURL)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }
                            .accessibilityLabel("运行配置关联网页地址")
                        if let addressWarning = runConfigurationWebAddressWarning {
                            Text(addressWarning)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    Toggle("运行后自动打开网页", isOn: $runConfigurationAutoOpenWeb)
                        .toggleStyle(.switch)
                        .disabled(runConfigurationWebURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if runConfigurationAutoOpenWeb {
                        Stepper(value: $runConfigurationAutoOpenWebDelaySeconds, in: 0...60, step: 1) {
                            Text("延时 \(runConfigurationAutoOpenWebDelaySeconds) 秒（最多 60 秒）")
                        }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 7) {
                        Label("启动参数说明", systemImage: "info.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                        Text("支持绝对路径或项目相对路径（允许 ../）。留空使用项目目录或当前用户目录；解除关联时保留原工作目录。")
                        if isEditing {
                            Text("命令修改将在成功启动后保存；启动失败时保留上次可用命令。")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(AppTheme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(AppTheme.accent.opacity(0.14))
                    }

                    if runConfigurationSaveAttempted, let error = projectsModel.operationError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("运行配置保存失败，\(error)")
                    }
                }
                .padding(22)
            }
            .frame(maxHeight: .infinity)

            Divider()
            HStack {
                Button("取消") { runConfigurationEditorPresentation = nil }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(isEditing ? "保存修改" : "创建配置", action: saveRunConfiguration)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(projectsModel.mutationsArePaused)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: 540, height: 680)
        .onAppear {
            DispatchQueue.main.async { runConfigurationNameIsFocused = true }
        }
        .accessibilityElement(children: .contain)
    }

    private func runConfigurationEditorField<Content: View>(
            _ title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func beginCreatingRunConfiguration() {
        let projectID = runProjectFilterID ?? ""
        editingRunConfiguration = nil
        runConfigurationProjectID = projectID
        runConfigurationName = ""
        runConfigurationCommand = ""
        runConfigurationCommandNeedsInitialValue = false
        runConfigurationWorkingDirectory = ""
        runConfigurationWebURL = ""
        runConfigurationAutoOpenWeb = false
        runConfigurationAutoOpenWebDelaySeconds = 2
        runConfigurationSaveAttempted = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            runConfigurationEditorPresentation = RunConfigurationEditorPresentation(configuration: nil)
        }
    }

    private func beginEditingRunConfiguration(_ configuration: ProjectRunConfiguration) {
        editingRunConfiguration = configuration
        runConfigurationProjectID = configuration.projectID != nil && configuration.associatedProject(in: projectsModel.records) == nil
            ? nil : configuration.projectID ?? ""
        runConfigurationName = configuration.name
        runConfigurationCommand = configuration.command
        runConfigurationCommandNeedsInitialValue = true
        runConfigurationWorkingDirectory = configuration.workingDirectory
        runConfigurationWebURL = configuration.webURL ?? ""
        runConfigurationAutoOpenWeb = configuration.autoOpenWeb
        runConfigurationAutoOpenWebDelaySeconds = configuration.autoOpenWebDelaySeconds
        runConfigurationSaveAttempted = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            runConfigurationEditorPresentation = RunConfigurationEditorPresentation(configuration: configuration)
        }
    }

    private func saveRunConfiguration() {
        runConfigurationSaveAttempted = true
        let succeeded: Bool
        if var editingRunConfiguration {
            if let runConfigurationProjectID {
                editingRunConfiguration.projectID = runConfigurationProjectID.isEmpty ? nil : runConfigurationProjectID
            }
            succeeded = runCoordinator.updateRunConfiguration(
                editingRunConfiguration,
                name: runConfigurationName,
                command: runConfigurationCommand,
                workingDirectory: runConfigurationWorkingDirectory,
                webURL: runConfigurationWebURL,
                autoOpenWeb: runConfigurationAutoOpenWeb,
                autoOpenWebDelaySeconds: runConfigurationAutoOpenWebDelaySeconds,
                reassociateProject: runConfigurationProjectID?.isEmpty == false
            )
        } else {
            succeeded = runCoordinator.createRunConfiguration(
                projectID: runConfigurationProjectID?.isEmpty == false ? runConfigurationProjectID : nil,
                name: runConfigurationName,
                command: runConfigurationCommand,
                workingDirectory: runConfigurationWorkingDirectory,
                webURL: runConfigurationWebURL,
                autoOpenWeb: runConfigurationAutoOpenWeb,
                autoOpenWebDelaySeconds: runConfigurationAutoOpenWebDelaySeconds
            ) != nil
        }
        if succeeded { runConfigurationEditorPresentation = nil }
    }

    private func resetWorkspaceAccountDraft() {
        isEditingWorkspaceAccountForm = false
        editingWorkspaceAccountID = nil
        workspaceAccountDraftLabel = ""
        workspaceAccountDraftUsername = ""
        workspaceAccountDraftPassword = ""
        workspaceAccountDraftPasswordVisible = false
        workspaceAccountDraftLoginURL = ""
        workspaceAccountDraftNote = ""
        workspaceAccountDraftIsDefault = false
        workspaceAccountDraftError = nil
    }

    private func beginAddingWorkspaceAccount() {
        editingWorkspaceAccountID = nil
        workspaceAccountDraftLabel = ""
        workspaceAccountDraftUsername = ""
        workspaceAccountDraftPassword = ""
        workspaceAccountDraftPasswordVisible = false
        workspaceAccountDraftLoginURL = ""
        workspaceAccountDraftNote = ""
        workspaceAccountDraftIsDefault = projectsModel.currentWorkspaceAccounts.isEmpty
        workspaceAccountDraftError = nil
        isEditingWorkspaceAccountForm = true
    }

    private func beginEditingWorkspaceAccount(_ account: WorkspaceAccount) {
        editingWorkspaceAccountID = account.id
        workspaceAccountDraftLabel = account.label ?? ""
        workspaceAccountDraftUsername = account.username
        workspaceAccountDraftPassword = account.password ?? ""
        workspaceAccountDraftPasswordVisible = false
        workspaceAccountDraftLoginURL = account.loginURL ?? ""
        workspaceAccountDraftNote = account.note ?? ""
        workspaceAccountDraftIsDefault = account.isDefault
        workspaceAccountDraftError = nil
        isEditingWorkspaceAccountForm = true
    }

    @discardableResult
    private func commitWorkspaceAccountDraft() -> Bool {
        let trimmedUsername = workspaceAccountDraftUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUsername.isEmpty else {
            workspaceAccountDraftError = "账号不能为空"
            return false
        }
        guard !trimmedUsername.contains("\0"),
              !workspaceAccountDraftLabel.contains("\0"),
              !workspaceAccountDraftPassword.contains("\0"),
              !workspaceAccountDraftLoginURL.contains("\0"),
              !workspaceAccountDraftNote.contains("\0") else {
            workspaceAccountDraftError = "账号信息包含无效字符"
            return false
        }

        let targetID = editingWorkspaceAccountID ?? UUID().uuidString
        let account = WorkspaceAccount(
            id: targetID,
            label: workspaceAccountDraftLabel,
            username: trimmedUsername,
            password: workspaceAccountDraftPassword,
            loginURL: workspaceAccountDraftLoginURL,
            note: workspaceAccountDraftNote,
            isDefault: workspaceAccountDraftIsDefault
        )
        guard projectsModel.upsertWorkspaceAccount(account, in: projectsModel.currentWorkspace.id) != nil else {
            workspaceAccountDraftError = projectsModel.operationError ?? "保存关联账号失败"
            return false
        }
        resetWorkspaceAccountDraft()
        return true
    }

    private func setDefaultWorkspaceAccount(id: String) {
        _ = projectsModel.setDefaultWorkspaceAccount(id: id, in: projectsModel.currentWorkspace.id)
    }

    private func deleteWorkspaceAccount(id: String) {
        guard projectsModel.deleteWorkspaceAccount(id: id, in: projectsModel.currentWorkspace.id) else { return }
        revealedWorkspaceAccountIDs.remove(id)
        if editingWorkspaceAccountID == id {
            resetWorkspaceAccountDraft()
        }
    }

    private func copyAccountSecret(_ value: String, feedbackKey: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedAccountFeedbackKey = feedbackKey
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedAccountFeedbackKey == feedbackKey {
                copiedAccountFeedbackKey = nil
            }
        }
    }

    private var workspaceAccountsPage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                workspaceTabs
                Spacer(minLength: 0)
                Button {
                    beginAddingWorkspaceAccount()
                } label: {
                    Label("添加账号", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
                .padding(.trailing, 4)
            }
            .padding(.horizontal, 14).padding(.top, 10)
            Divider().opacity(0.6)

            if let storageError = projectsModel.storageError {
                runStorageErrorView(storageError)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(AppTheme.accent)
                            Text("工作区「\(projectsModel.currentWorkspace.name)」的关联账号可供本工作区所有服务共用，用于日常复制与 AI 在未登录时按需查询。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(AppTheme.accent.opacity(0.14))
                        }

                        if let error = projectsModel.operationError, !isEditingWorkspaceAccountForm {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.orange)
                        }

                        if isEditingWorkspaceAccountForm {
                            workspaceAccountEditorForm
                        }

                        let accounts = projectsModel.currentWorkspaceAccounts
                        if accounts.isEmpty && !isEditingWorkspaceAccountForm {
                            ContentUnavailableView {
                                Label("暂无关联账号", systemImage: "person.2")
                            } description: {
                                Text("为工作区添加开发/测试登录账号，支持多角色标签、默认账号、密码掩码与一键复制。")
                            } actions: {
                                Button("添加账号", action: beginAddingWorkspaceAccount)
                                    .buttonStyle(.borderedProminent)
                                    .disabled(projectsModel.mutationsArePaused)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(accounts) { account in
                                    workspaceAccountCard(account)
                                }
                            }
                        }
                    }
                    .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider().opacity(0.6)
            HStack {
                Text("共 \(projectsModel.currentWorkspaceAccounts.count) 个关联账号")
                Spacer()
                if let preferred = projectsModel.currentWorkspace.preferredAccount {
                    Text("默认优先：\(preferred.displayTitle)")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(18)
        }
        .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.10)))
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .background(AppTheme.canvas)
        .onDisappear {
            revealedWorkspaceAccountIDs.removeAll()
        }
    }

    private func workspaceAccountCard(_ account: WorkspaceAccount) -> some View {
        let isRevealed = revealedWorkspaceAccountIDs.contains(account.id)
        let usernameCopyKey = "username:\(account.id)"
        let passwordCopyKey = "password:\(account.id)"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(account.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                if account.isDefault {
                    Text("默认")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(AppTheme.accent.opacity(0.14), in: Capsule())
                        .foregroundStyle(AppTheme.accent)
                }
                Spacer(minLength: 4)
                if !account.isDefault {
                    Button {
                        setDefaultWorkspaceAccount(id: account.id)
                    } label: {
                        Label("设为默认", systemImage: "star")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(projectsModel.mutationsArePaused)
                    .help("设为默认账号")
                    .accessibilityLabel("将 \(account.displayTitle) 设为默认账号")
                }
                Button {
                    beginEditingWorkspaceAccount(account)
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(projectsModel.mutationsArePaused)
                .help("编辑账号")
                .accessibilityLabel("编辑账号 \(account.displayTitle)")
                Button {
                    deleteWorkspaceAccount(id: account.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.red)
                .disabled(projectsModel.mutationsArePaused)
                .help("删除账号")
                .accessibilityLabel("删除账号 \(account.displayTitle)")
            }

            HStack(spacing: 8) {
                Text("账号")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)
                Text(account.username)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    copyAccountSecret(account.username, feedbackKey: usernameCopyKey)
                } label: {
                    Label(copiedAccountFeedbackKey == usernameCopyKey ? "已复制" : "复制账号", systemImage: copiedAccountFeedbackKey == usernameCopyKey ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(copiedAccountFeedbackKey == usernameCopyKey ? .green : .secondary)
                .help("复制账号")
                .accessibilityLabel("复制账号 \(account.displayTitle)")
            }

            HStack(spacing: 8) {
                Text("密码")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)
                if let password = account.password, !password.isEmpty {
                    if isRevealed {
                        Text(password)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(1)
                    } else {
                        Text("••••••••")
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        if isRevealed {
                            revealedWorkspaceAccountIDs.remove(account.id)
                        } else {
                            revealedWorkspaceAccountIDs.insert(account.id)
                        }
                    } label: {
                        Label(isRevealed ? "隐藏" : "显示", systemImage: isRevealed ? "eye.slash" : "eye")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(isRevealed ? "隐藏密码" : "显示密码")
                    .accessibilityLabel(isRevealed ? "隐藏 \(account.displayTitle) 密码" : "显示 \(account.displayTitle) 密码")
                    Button {
                        copyAccountSecret(password, feedbackKey: passwordCopyKey)
                    } label: {
                        Label(copiedAccountFeedbackKey == passwordCopyKey ? "已复制" : "复制密码", systemImage: copiedAccountFeedbackKey == passwordCopyKey ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(copiedAccountFeedbackKey == passwordCopyKey ? .green : .secondary)
                    .help("复制密码")
                    .accessibilityLabel("复制 \(account.displayTitle) 密码")
                } else {
                    Text("未设置")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }

            if let loginURL = account.loginURL, !loginURL.isEmpty {
                HStack(spacing: 8) {
                    Text("入口")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    if let parsedURL = projectRunBrowserURL(loginURL) {
                        Button {
                            NSWorkspace.shared.open(parsedURL)
                        } label: {
                            Label(loginURL, systemImage: "safari")
                                .font(.callout)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppTheme.accent)
                        .help("在默认浏览器打开登录页")
                    } else {
                        Text(loginURL)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }

            if let note = account.note, !note.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text("备注")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08))
        }
    }

    private var workspaceAccountEditorForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editingWorkspaceAccountID == nil ? "新增关联账号" : "编辑关联账号")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.accent)

            TextField("角色/标签（可选，例如：管理员 / 商家端 / 普通用户）", text: $workspaceAccountDraftLabel)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            TextField("账号（必填：用户名 / 邮箱 / 手机号）", text: $workspaceAccountDraftUsername)
                .textFieldStyle(.plain)
                .font(.body.monospaced())
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            HStack(spacing: 6) {
                Group {
                    if workspaceAccountDraftPasswordVisible {
                        TextField("密码（可选，免密或固定验证码可留空）", text: $workspaceAccountDraftPassword)
                    } else {
                        SecureField("密码（可选，免密或固定验证码可留空）", text: $workspaceAccountDraftPassword)
                    }
                }
                .textFieldStyle(.plain)
                .font(.body.monospaced())
                Button {
                    workspaceAccountDraftPasswordVisible.toggle()
                } label: {
                    Image(systemName: workspaceAccountDraftPasswordVisible ? "eye.slash" : "eye")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(workspaceAccountDraftPasswordVisible ? "隐藏密码" : "显示密码")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            TextField("专属登录页（可选，例如：http://localhost:3000/login）", text: $workspaceAccountDraftLoginURL)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            TextField("备注（可选，如：验证码固定 123456、租户码 demo）", text: $workspaceAccountDraftNote)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            Toggle("设为工作区默认账号", isOn: $workspaceAccountDraftIsDefault)
                .toggleStyle(.checkbox)
                .font(.callout)

            if let error = workspaceAccountDraftError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Button("取消") { resetWorkspaceAccountDraft() }
                    .buttonStyle(.bordered)
                Spacer()
                Button(editingWorkspaceAccountID == nil ? "添加此账号" : "保存修改") {
                    _ = commitWorkspaceAccountDraft()
                }
                .buttonStyle(.borderedProminent)
                .disabled(projectsModel.mutationsArePaused)
            }
        }
        .padding(14)
        .background(AppTheme.accent.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.accent.opacity(0.18))
        }
    }

    private var runConfigurationWebAddressWarning: String? {
        let address = runConfigurationWebURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        guard let url = projectRunBrowserURL(address), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            return "地址格式可能无法打开，仍可保存并尝试使用默认浏览器打开。"
        }
        return nil
    }

    private var visibleProjects: [ProjectRecord] {
        projectsModel.records(matching: projectSearchText)
    }

    private var projectList: some View {
        VStack(spacing: 0) {
            HStack {
                workspaceTabs
                Spacer(minLength: 0)
                Button(action: runCoordinator.refreshProjects) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .disabled(projectsModel.isRefreshingProjects)
                .help("刷新项目状态").accessibilityLabel("刷新项目状态")
                .padding(.trailing, 14)
            }
            .padding(.horizontal, 14).padding(.top, 10)
            Divider().opacity(0.6)
            projectListFilters.padding(14)
            if isSelectingProjects {
                HStack {
                    Button("全选") { selectedProjectIDs = visibleProjectRecordIDs }
                        .disabled(selectedProjectIDs == visibleProjectRecordIDs)
                    Text("已选择 \(selectedProjectIDs.count) 项").foregroundStyle(.secondary)
                    Spacer()
                    Button("删除记录…", role: .destructive) {
                        pendingProjectRemovalIDs = selectedProjectIDs
                    }
                    .disabled(selectedProjectIDs.isEmpty || projectsModel.mutationsArePaused)
                }
                .font(.caption).padding(.horizontal, 18).padding(.bottom, 12)
            }
            if visibleProjects.isEmpty {
                ContentUnavailableView {
                    Label(projectsModel.workspaceRecords.isEmpty ? "尚未添加项目" : "没有匹配的项目", systemImage: "folder")
                } description: {
                    Text(projectsModel.workspaceRecords.isEmpty ? "添加项目目录，作为运行配置与环境变量注入的目录锚点。" : "试试其他关键词。")
                } actions: {
                    if !projectSearchText.isEmpty {
                        Button("清除筛选") { clearProjectFilters() }
                    } else {
                        Button("添加项目…") { chooseProjectDirectories() }
                            .disabled(projectsModel.mutationsArePaused)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    // Reserve the selection checkbox before adding run configuration count and Git branch.
                    let availableWidth = geometry.size.width - (isSelectingProjects ? 28 : 0)
                    let detailColumnCount = [320.0, 440.0].filter { availableWidth >= $0 }.count
                    VStack(spacing: 0) {
                        projectTableHeader(detailColumnCount: detailColumnCount)
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                ForEach(visibleProjects) { project in
                                    projectListRow(project, detailColumnCount: detailColumnCount)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
            HStack {
                Text("共 \(visibleProjects.count) 个项目")
                Spacer()
                Text("已选择 \(isSelectingProjects ? selectedProjectIDs.count : (selectedProject == nil ? 0 : 1)) 项")
            }
            .font(.caption).foregroundStyle(.secondary).padding(18)
        }
        .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.10)))
    }

    private var projectListFilters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                projectSearchField.frame(minWidth: 150)
                projectListActions
            }
            VStack(spacing: 10) {
                projectSearchField
                HStack { projectListActions; Spacer(minLength: 0) }
            }
        }
    }

    private var projectSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索项目名称、路径…", text: $projectSearchText)
                .textFieldStyle(.plain).focused($projectSearchIsFocused)
                .accessibilityLabel("搜索项目标题或路径")
            if !projectSearchText.isEmpty {
                Button { projectSearchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("清除项目搜索")
            }
        }
        .padding(.horizontal, 10).frame(height: 34)
        .background(AppTheme.innerCard.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.primary.opacity(0.08)))
    }

    private var projectListActions: some View {
        HStack(spacing: 8) {
            Button { chooseProjectDirectories() } label: {
                Label("添加项目", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent).focused($projectAddIsFocused)
            Button(isSelectingProjects ? "取消多选" : "多选") {
                selectedProjectIDs.removeAll()
                isSelectingProjects.toggle()
            }
            .buttonStyle(.bordered)
        }
        .fixedSize().controlSize(.regular)
        .disabled(projectsModel.mutationsArePaused)
    }

    private func projectTableHeader(detailColumnCount: Int) -> some View {
        HStack(spacing: 10) {
            if isSelectingProjects { Color.clear.frame(width: 18) }
            Text("名称").frame(minWidth: detailColumnCount > 0 ? 148 : 0, maxWidth: .infinity, alignment: .leading)
            if detailColumnCount >= 1 {
                Text("运行配置数").frame(width: 72)
            }
            if detailColumnCount >= 2 {
                Text("Git").frame(width: 112, alignment: .leading)
            }
            Text("操作").frame(width: 32)
        }
        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).frame(height: 36)
        .background(AppTheme.innerCard.opacity(0.45))
        .accessibilityHidden(true)
    }

    private func projectListRow(_ project: ProjectRecord, detailColumnCount: Int) -> some View {
        let isSelected = selectedProjectID == project.id
        let configurations = runCoordinator.runConfigurations(projectID: project.id)
        let hasActiveSession = configurations.contains { runCoordinator.session(for: $0.id)?.state.isLive == true }
        let repository = projectsModel.repositoryState(for: project)
        return HStack(spacing: 10) {
            if isSelectingProjects {
                Toggle("", isOn: projectSelectionBinding(project.id))
                    .labelsHidden().toggleStyle(.checkbox).frame(width: 18)
                    .accessibilityLabel("选择 \(project.title)")
            }
            Button { selectedProjectID = project.id } label: {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill").font(.system(size: 22)).foregroundStyle(AppTheme.accent)
                        Text(project.title).fontWeight(.medium).lineLimit(1)
                        if case let .unavailable(reason) = project.availability {
                            projectUnavailableBadge(reason: reason)
                        }
                    }
                    .frame(minWidth: detailColumnCount > 0 ? 148 : 0, maxWidth: .infinity, alignment: .leading)
                    if detailColumnCount >= 1 {
                        HStack(spacing: 5) {
                            Text("\(configurations.count)")
                            if hasActiveSession { Circle().fill(.green).frame(width: 5, height: 5) }
                        }
                        .frame(width: 72)
                        .accessibilityLabel("\(configurations.count) 个运行配置\(hasActiveSession ? "，含活动运行" : "")")
                    }
                    if detailColumnCount >= 2 {
                        let showsGitLogo = if case .branch = repository { true } else if case .detached = repository { true } else { false }
                        let branchText: String = switch repository {
                        case let .branch(branch): branch
                        case let .detached(commit): "detached \(commit)"
                        case .nonGit, .unknown: "—"
                        }
                        HStack(spacing: 6) {
                            if showsGitLogo { gitLogo(size: 20) }
                            Text(branchText).lineLimit(1)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(width: 112, alignment: .leading)
                        .help(repositoryStateText(repository))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(project.path)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            projectActionsMenu(project).frame(width: 32)
        }
        .padding(.horizontal, 12)
        .background(isSelected ? AppTheme.accent.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if isSelected { RoundedRectangle(cornerRadius: 8).stroke(AppTheme.accent.opacity(0.75)) }
        }
        .overlay(alignment: .bottom) { if !isSelected { Divider().opacity(0.45) } }
    }

    private func projectUnavailableBadge(reason: String) -> some View {
        Text("不可用")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.14), in: Capsule())
            .fixedSize()
            .help(reason)
            .accessibilityLabel("项目不可用：\(reason)")
    }

    private var workspaceMoveUnavailable: Bool {
        projectsModel.document.workspaces.count < 2 || projectsModel.mutationsArePaused
            || runCoordinator.activeDeletion != nil
    }

    private func workspaceMoveButton(_ target: WorkspaceMoveTarget) -> some View {
        Button("移动到工作区…") {
            moveDestinationID = projectsModel.document.workspaces.first { $0.id != projectsModel.currentWorkspace.id }?.id ?? ""
            moveIncludingRelated = true
            moveError = nil
            movingTarget = target
        }
        .disabled(workspaceMoveUnavailable)
        .help(projectsModel.document.workspaces.count < 2 ? "请先创建其他工作区" : "移动到另一个工作区，保持当前运行")
    }

    private func workspaceMoveSheet(_ target: WorkspaceMoveTarget) -> some View {
        let single = projectsModel.document.moveContents(for: target, includingRelated: false)
        let related = projectsModel.document.moveContents(for: target, includingRelated: true)
        let contents = moveIncludingRelated ? related : single
        let movesProject: Bool = if case .project = target { true } else { false }
        let hasRelated = movesProject ? related?.configurations.isEmpty == false : related?.project != nil
        let name = single?.project?.title ?? single?.configurations.first?.name ?? ""
        let sourceID = single?.project?.workspaceID ?? single?.configurations.first?.workspaceID
        let destinations = projectsModel.document.workspaces.filter { $0.id != sourceID }
        return VStack(alignment: .leading, spacing: 16) {
            Text("移动到工作区").font(.headline)
            Text(name).font(.subheadline).lineLimit(2)
            Picker("目标工作区", selection: $moveDestinationID) {
                ForEach(destinations) { Text($0.name).tag($0.id) }
            }
            if hasRelated {
                Toggle(movesProject ? "同时移动项目相关的配置" : "同时移动关联项目及项目相关的其他配置", isOn: $moveIncludingRelated)
            }
            Text("将移动 \(contents?.project == nil ? 0 : 1) 个项目、\(contents?.configurations.count ?? 0) 个运行配置。")
            if hasRelated && !moveIncludingRelated {
                Label(movesProject
                    ? "留在原工作区的 \(related?.configurations.count ?? 0) 个配置将失去项目关联。"
                    : "移动的配置将失去项目关联。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text("当前运行继续；后续启动或重启前，需显式解除或重新关联项目。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("不会修改磁盘目录或中断运行。完成后留在当前工作区。")
                .font(.caption).foregroundStyle(.secondary)
            if let moveError { Text(moveError).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { movingTarget = nil }
                    .keyboardShortcut(.cancelAction)
                Button("移动") {
                    if runCoordinator.move(target, to: moveDestinationID, includingRelated: moveIncludingRelated) {
                        movingTarget = nil
                    } else {
                        moveError = projectsModel.operationError ?? "内容或工作区已变化，请重新选择后重试。"
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(workspaceMoveUnavailable || contents == nil || !destinations.contains { $0.id == moveDestinationID })
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    private func moreActionsMenuLabel() -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(AppTheme.accent.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppTheme.accent.opacity(0.18))
                )
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
        }
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }

    private func projectActionsMenu(_ project: ProjectRecord) -> some View {
        Menu {
            Button("查看运行配置") { openRuns(for: project) }
            Button("重命名项目") {
                projectNameDraft = project.title
                renamingProject = project
            }
            .disabled(projectsModel.mutationsArePaused)
            Button("环境变量注入…") {
                environmentInjectionDraft = project.normalizedEnvironmentInjectionCommand ?? ""
                environmentInjectionProject = project
            }
            .disabled(projectsModel.mutationsArePaused)
            workspaceMoveButton(.project(project.id))
            Divider()
            Button("移除项目记录", role: .destructive) { pendingProjectRemovalIDs = [project.id] }
                .disabled(projectsModel.mutationsArePaused)
        } label: {
            moreActionsMenuLabel()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
        .help("项目操作")
        .accessibilityLabel("项目操作：\(project.title)")
    }

    private func environmentInjectionEditor(project: ProjectRecord) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "terminal")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(AppTheme.accent.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("环境变量注入").font(.headline.weight(.semibold))
                    Text(project.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            Text("为该项目下的所有运行配置设置一段前置命令。每次启动配置命令前，会先在对应工作目录执行它。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $environmentInjectionDraft)
                .font(.body.monospaced())
                .scrollContentBackground(.hidden)
                .frame(height: 120)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.11))
                }
                .accessibilityLabel("环境变量注入命令")
            Text("例如：source .env，或 export API_BASE=http://localhost:3000。相对路径基于运行配置的工作目录；留空表示不注入。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = projectsModel.operationError {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { environmentInjectionProject = nil }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    if projectsModel.updateProjectEnvironmentInjection(project.id, command: environmentInjectionDraft) {
                        environmentInjectionProject = nil
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(projectsModel.mutationsArePaused)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    @ViewBuilder
    private func projectEnvironmentInjectionRow(_ project: ProjectRecord) -> some View {
        let command = project.normalizedEnvironmentInjectionCommand
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text("环境变量注入").font(.subheadline.weight(.semibold))
                if let command {
                    Text(command)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Text("每次启动此项目的运行配置前先执行")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("未设置。可为该项目下所有运行配置统一注入环境变量。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(command == nil ? "设置…" : "编辑…") {
                environmentInjectionDraft = command ?? ""
                environmentInjectionProject = project
            }
            .buttonStyle(.bordered)
            .fixedSize()
            .disabled(projectsModel.mutationsArePaused)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var projectDetail: some View {
        if let project = selectedProject {
            VStack(spacing: 0) {
                VStack(spacing: 14) {
                    projectDetailHeader(project)
                    projectGitCard(project)
                    if case let .unavailable(reason) = project.availability {
                        Label("项目目录不可用：\(reason)", systemImage: "folder.badge.questionmark")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                    projectEnvironmentInjectionRow(project)
                }
                .padding(20)
                Divider().opacity(0.6)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        projectRunConfigurations(project)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
                Divider().opacity(0.6)
                projectStatusBar
            }
            .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.10)))
            .id(project.id)
        } else {
            ContentUnavailableView {
                Label("选择一个项目", systemImage: "sidebar.left")
            } description: {
                Text("从列表中选择项目以查看目录路径、Git 分支、环境变量注入与关联运行配置。")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.10)))
        }
    }

    private func projectGitCard(_ project: ProjectRecord) -> some View {
        let repository = projectsModel.repositoryState(for: project)
        let isRefreshing = projectsModel.refreshingProjectIDs.contains(project.id)
        let value: String
        let detail: String
        let tint: Color
        switch repository {
        case let .branch(branch):
            value = branch
            detail = "当前 Git 分支"
            tint = .primary
        case let .detached(commit):
            value = "游离 HEAD (\(commit))"
            detail = "当前处于游离提交状态"
            tint = .orange
        case .nonGit:
            value = "非 Git 仓库"
            detail = "未检测到 .git 目录"
            tint = .secondary
        case .unknown:
            value = isRefreshing ? "正在检查…" : "状态未知"
            detail = project.availability.isUnavailable ? "目录不可访问，无法读取 Git 信息" : "点击刷新获取当前 Git 分支"
            tint = .secondary
        }
        return HStack(spacing: 10) {
            gitLogo(size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Git 仓库")
                    .font(.subheadline.weight(.semibold))
                Text(value)
                    .font(.caption.monospaced())
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var projectStatusBar: some View {
        if let project = selectedProject {
            HStack(spacing: 8) {
                switch project.availability {
                case .available:
                    Label("项目目录可访问", systemImage: "checkmark.shield")
                        .foregroundStyle(Color.green)
                case let .unavailable(reason):
                    Label("项目目录不可访问（\(reason)）", systemImage: "exclamationmark.shield")
                        .foregroundStyle(Color.orange)
                case .unknown:
                    Label(
                        projectsModel.refreshingProjectIDs.contains(project.id) ? "正在检查项目目录…" : "目录状态待刷新",
                        systemImage: "shield"
                    )
                    .foregroundStyle(Color.secondary)
                }
                Spacer(minLength: 0)
                if projectsModel.refreshingProjectIDs.contains(project.id) {
                    ProgressView().controlSize(.mini)
                }
            }
            .font(.caption).padding(16)
        }
    }

    private var selectedProject: ProjectRecord? {
        guard let selectedProjectID else { return nil }
        return visibleProjects.first { $0.id == selectedProjectID }
    }

    private var visibleProjectRecordIDs: Set<String> {
        Set(visibleProjects.map(\.id))
    }

    private func projectSelectionBinding(_ projectID: String) -> Binding<Bool> {
        Binding(
            get: { selectedProjectIDs.contains(projectID) },
            set: { isSelected in
                if isSelected {
                    selectedProjectIDs.insert(projectID)
                } else {
                    selectedProjectIDs.remove(projectID)
                }
            }
        )
    }

    private func projectDetailHeader(_ project: ProjectRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.system(size: 28, weight: .medium)).foregroundStyle(AppTheme.accent)
                .frame(width: 50, height: 50)
                .background(AppTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(project.title).font(.title3.bold())
                    if case let .unavailable(reason) = project.availability {
                        projectUnavailableBadge(reason: reason)
                    }
                }
                Text(project.path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(project.path)
                    .accessibilityLabel("项目路径 \(project.path)")
            }
            Spacer(minLength: 0)
            Button { openRuns(for: project) } label: { Label("运行", systemImage: "play.rectangle") }
                .buttonStyle(.borderedProminent).fixedSize()
                .accessibilityLabel("管理 \(project.title) 的运行配置")
                .help("在运行页面管理此项目的运行配置")
            projectActionsMenu(project)
        }
        .accessibilityElement(children: .contain)
    }

    private func clearProjectFilters() {
        projectSearchText = ""
    }

    private func openProject(_ project: ProjectRecord) {
        clearProjectFilters()
        selectedProjectID = project.id
        requestPage(.projects)
    }

    private func openRuns(for project: ProjectRecord) {
        runSearchText = ""
        runStatusFilter = .all
        runProjectFilterID = project.id
        selectPage(.runs)
    }

    private func projectRunConfigurations(_ project: ProjectRecord) -> some View {
        let configurations = runCoordinator.runConfigurations(projectID: project.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("运行配置 (\(configurations.count))").font(.headline)
                Spacer()
                Button("新建配置") {
                    beginCreatingRunConfiguration()
                    runConfigurationProjectID = project.id
                }
                .disabled(projectsModel.mutationsArePaused)
            }
            if configurations.isEmpty {
                ContentUnavailableView("尚无运行配置", systemImage: "play.rectangle", description: Text("为此项目保存启动命令与工作目录。"))
            }
            ForEach(configurations) { configuration in
                Button {
                    selectedRunConfigurationID = configuration.id
                    isRunDetailVisible = true
                    openRuns(for: project)
                } label: {
                    HStack(spacing: 12) {
                        runConfigurationLogo(configuration, size: 32)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(configuration.name).fontWeight(.medium)
                            Text(configuration.command).font(.caption.monospaced())
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        projectRunStatusBadge(runCoordinator.session(for: configuration.id)?.state ?? .inactive, isEnabled: configuration.isEnabled)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(14).contentShape(Rectangle())
                    .background(AppTheme.innerCard.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看运行配置 \(configuration.name)")
            }
        }
    }

    private func selectFirstProjectIfNeeded() {
        if let selectedProjectID, visibleProjects.contains(where: { $0.id == selectedProjectID }) {
            return
        }
        selectedProjectID = visibleProjects.first?.id
    }

    private func chooseProjectDirectories() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = "添加"
        panel.message = "选择一个或多个项目目录作为工作区目录锚点。"
        panel.begin { response in
            guard response == .OK else { return }
            projectsModel.addDirect(panel.urls)
        }
    }

    private var settingsPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    Text("外观")
                        .font(.headline)
                    Text("选择应用界面的显示模式")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("主题模式")
                            .fontWeight(.medium)
                        Text("选择后立即生效")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("主题模式", selection: $appAppearance) {
                        ForEach(AppAppearance.allCases, id: \.self) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                }
                .padding(10)
            }

            HStack(spacing: 12) {
                Image(systemName: "terminal")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 技能与本地控制")
                        .font(.headline)
                    Text("向本机 AI 工具暴露受限控制接口并自动同步 devenv SKILL")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("启用本地控制服务")
                                .fontWeight(.medium)
                            Text(localControlStatusSubtitle)
                                .font(.callout)
                                .foregroundStyle(localControlController.lastError != nil ? .red : .secondary)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Toggle("启用本地控制服务", isOn: localControlEnabledBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("允许 AI 读取工作区账号凭证")
                                .fontWeight(.medium)
                            Text("允许本地控制接口在显式传参（--reveal）时返回工作区关联账号密码；关闭后仍可查询脱敏账号摘要")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("允许 AI 读取工作区账号凭证", isOn: localControlAllowAccountCredentialsBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!localControlController.isEnabled)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("启动时自动同步 AI SKILL")
                                .fontWeight(.medium)
                            Text("将 devenv SKILL 同步到 ~/.agents/skills/devenv 并为已检测到的 Agent 工具建立软链")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("启动时自动同步 AI SKILL", isOn: autoSyncSkillBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text("devenv SKILL")
                                        .fontWeight(.medium)
                                    Text(skillController.report.primaryState.displayTitle)
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(skillStatusColor.opacity(0.14), in: Capsule())
                                        .foregroundStyle(skillStatusColor)
                                }
                                Text(skillVersionSummary)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Text(skillController.report.primaryPath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Spacer()
                            HStack(spacing: 8) {
                                if skillController.report.hasAnyConflict {
                                    Button("覆盖更新") {
                                        skillController.sync(force: true)
                                    }
                                    .buttonStyle(.borderedProminent)
                                } else if skillController.report.primaryState == .notInstalled
                                    || skillController.report.primaryState == .updateAvailable {
                                    Button(skillController.report.primaryState == .notInstalled ? "安装" : "更新") {
                                        skillController.sync(force: false)
                                    }
                                    .buttonStyle(.borderedProminent)
                                } else {
                                    Button("重新安装") {
                                        skillController.sync(force: true)
                                    }
                                }
                                if skillController.report.primaryState != .notInstalled {
                                    Button("卸载", role: .destructive) {
                                        skillController.uninstall(force: false)
                                    }
                                    .disabled(skillController.report.primaryState.isConflict || skillController.isBusy)
                                }
                            }
                            .disabled(skillController.isBusy)
                        }

                        if let message = skillController.lastError ?? skillController.report.actionMessage,
                           !message.isEmpty {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(skillController.lastError != nil ? .red : .secondary)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("CLI 软链")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Text(skillController.report.cliLink.linkPath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(skillController.report.cliLink.state.displayTitle)
                                    .font(.caption)
                                    .foregroundStyle(linkStatusColor(skillController.report.cliLink.state))
                            }
                            let detectedAgents = skillController.report.agentLinks.filter { $0.state != .notDetected }
                            if !detectedAgents.isEmpty {
                                ForEach(detectedAgents) { agent in
                                    HStack(spacing: 8) {
                                        Text(agent.displayName)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                        Text(agent.linkPath)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(agent.state.displayTitle)
                                            .font(.caption)
                                            .foregroundStyle(linkStatusColor(agent.state))
                                    }
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 6)
                }
                .padding(10)
            }

            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    Text("端口刷新设置")
                        .font(.headline)
                    Text("在存在运行中服务或查看端口占用页时，定时更新 TCP 监听端口状态")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("定时刷新")
                                .fontWeight(.medium)
                            Text("关闭后保留当前的刷新间隔；空闲时不会轮询端口")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("定时刷新", isOn: $settingsDraft.isEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("前台刷新间隔")
                                .fontWeight(.medium)
                            Text("应用处于活动状态时")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Stepper(value: foregroundSeconds, in: AutoRefreshSettings.foregroundRange) {
                            Text("\(settingsDraft.foregroundSeconds) 秒")
                                .monospacedDigit()
                                .frame(width: 64, alignment: .trailing)
                        }
                        .fixedSize()
                        .accessibilityLabel("前台刷新间隔")
                        .accessibilityValue("\(settingsDraft.foregroundSeconds) 秒")
                    }
                    .disabled(!settingsDraft.isEnabled)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("后台刷新间隔")
                                .fontWeight(.medium)
                            Text("应用非活动、隐藏或最小化时")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Stepper(value: backgroundSeconds, in: AutoRefreshSettings.backgroundRange) {
                            Text("\(settingsDraft.backgroundSeconds) 秒")
                                .monospacedDigit()
                                .frame(width: 64, alignment: .trailing)
                        }
                        .fixedSize()
                        .accessibilityLabel("后台刷新间隔")
                        .accessibilityValue("\(settingsDraft.backgroundSeconds) 秒")
                    }
                    .disabled(!settingsDraft.isEnabled)
                }
                .padding(10)
            }

            if settingsDraft != autoRefreshSettings {
                HStack {
                    Text("端口刷新设置尚未保存")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("保存") {
                        saveSettings()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    Text("检查更新")
                        .font(.headline)
                    Text("从 GitHub Releases 检查并下载新版本")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("自动检查更新")
                                .fontWeight(.medium)
                            Text("启动时检查一次，发现新版本时提示")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("自动检查更新", isOn: $autoCheckForUpdates)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("当前版本")
                                .fontWeight(.medium)
                            Text(appVersionDisplay)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("立即检查更新…") {
                            NotificationCenter.default.post(name: .devEnvCheckForUpdates, object: nil)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .padding(10)
            }
        }
        .frame(maxWidth: 640)
    }

    private var localControlEnabledBinding: Binding<Bool> {
        Binding(
            get: { localControlController.isEnabled },
            set: { localControlController.setEnabled($0) }
        )
    }

    private var localControlAllowAccountCredentialsBinding: Binding<Bool> {
        Binding(
            get: { localControlController.allowAccountCredentials },
            set: { localControlController.setAllowAccountCredentials($0) }
        )
    }

    private var autoSyncSkillBinding: Binding<Bool> {
        Binding(
            get: { skillController.autoSyncOnLaunch },
            set: { skillController.setAutoSyncOnLaunch($0) }
        )
    }

    private var localControlStatusSubtitle: String {
        if let error = localControlController.lastError {
            return "启动失败：\(error)"
        }
        if !localControlController.isEnabled {
            return "已停用（仅允许当前用户通过私有 Socket 0600 访问，不含删除操作）"
        }
        let state = localControlController.isListening ? "监听中" : "未监听"
        return "\(state) · \(localControlController.socketURL.path)"
    }

    private var skillVersionSummary: String {
        let bundled = "内置 v\(skillController.report.bundledVersion)（Build \(skillController.report.bundledBuild)）"
        if let installed = skillController.report.installedVersion {
            return "已安装 v\(installed)（Build \(skillController.report.installedBuild ?? "?")） · \(bundled)"
        }
        return bundled
    }

    private var skillStatusColor: Color {
        switch skillController.report.primaryState {
        case .upToDate: .green
        case .updateAvailable: .blue
        case .locallyModified, .unmanagedConflict: .orange
        case .notInstalled: .secondary
        case .bundleSourceMissing: .red
        }
    }

    private func linkStatusColor(_ state: SkillLinkState) -> Color {
        switch state {
        case .linked: .green
        case .conflict: .orange
        case .missing, .skippedMountedVolume, .unavailable, .notDetected: .secondary
        }
    }

    private var appVersionDisplay: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, !build.isEmpty {
            return "\(version)（Build \(build)）"
        }
        return version
    }

    private var foregroundSeconds: Binding<Int> {
        Binding(
            get: { settingsDraft.foregroundSeconds },
            set: { value in
                settingsDraft.foregroundSeconds = value
                settingsDraft.backgroundSeconds = max(settingsDraft.backgroundSeconds, value)
            }
        )
    }

    private var backgroundSeconds: Binding<Int> {
        Binding(
            get: { settingsDraft.backgroundSeconds },
            set: { settingsDraft.backgroundSeconds = max($0, settingsDraft.foregroundSeconds) }
        )
    }

    private func saveSettings() {
        let normalized = AutoRefreshSettings(
            isEnabled: settingsDraft.isEnabled,
            foregroundSeconds: settingsDraft.foregroundSeconds,
            backgroundSeconds: settingsDraft.backgroundSeconds
        )
        normalized.save()
        autoRefreshSettings = normalized
        settingsDraft = normalized
        if autoRefreshSettings.isEnabled {
            refreshDynamicPortsIfNeeded()
        }
    }

    private var settingsExitConfirmation: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("设置尚未保存")
                    .font(.title3.bold())
                Spacer()
                Button {
                    isShowingSettingsExitConfirmation = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭并继续编辑")
            }

            Text("修改需要保存后才会生效。直接离开将放弃已修改的内容。")
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("放弃修改", role: .destructive) {
                    leaveSettings(saving: false)
                }
                Button("保存并离开") {
                    leaveSettings(saving: true)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 430)
    }

    private func leaveSettings(saving: Bool) {
        guard let pendingPage else { return }
        if saving {
            saveSettings()
        } else {
            settingsDraft = autoRefreshSettings
        }
        isShowingSettingsExitConfirmation = false
        selectPage(pendingPage)
        self.pendingPage = nil
    }

    private var activeRunsPage: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let workspaceNameByID = Dictionary(
                uniqueKeysWithValues: projectsModel.document.workspaces.map { ($0.id, $0.name) }
            )
            let items = ActiveRunMonitorProjection.items(
                configurations: runCoordinator.runConfigurations(),
                sessionForID: { runCoordinator.session(for: $0) },
                projectForConfig: { $0.associatedProject(in: projectsModel.records) },
                workspaceNameForID: { workspaceNameByID[$0] ?? "未知工作区" },
                bindingsForConfig: { runCoordinator.listenerBindings(for: $0) },
                repositoryStateForProject: { projectsModel.repositoryState(for: $0) },
                workspaceFilterID: activeRunsWorkspaceFilterID
            )
            let failedItems = ActiveRunMonitorProjection.failedItems(from: items)
            let liveCount = items.count { $0.session.state.isLive }

            VStack(alignment: .leading, spacing: 14) {
                activeRunsHeader(liveCount: liveCount, failedCount: failedItems.count)

                if !failedItems.isEmpty {
                    activeRunsFailureBanner(failedItems)
                }

                activeRunsCard(items, now: context.date)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: 1100, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(AppTheme.canvas)
    }

    private func activeRunsHeader(liveCount: Int, failedCount: Int) -> some View {
        let isRefreshing = projectsModel.isRefreshingProjects || runCoordinator.isRefreshingListeningPorts
        return HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("全部运行中")
                    .font(.system(size: 30, weight: .bold))
                HStack(spacing: 8) {
                    Text("\(liveCount) 个运行中")
                    if failedCount > 0 {
                        Text("· \(failedCount) 个运行失败")
                            .foregroundStyle(.red)
                    }
                    if let lastPortScanAt = runCoordinator.lastPortScanAt {
                        Text("· 端口刷新于 \(formatted(lastPortScanAt))")
                    }
                    if isRefreshing {
                        Label("正在刷新", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("所属工作区", selection: $activeRunsWorkspaceFilterID) {
                Text("全部工作区").tag(nil as String?)
                ForEach(projectsModel.document.workspaces) { workspace in
                    Text(workspace.name).tag(Optional(workspace.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 152)
            .controlSize(.large)
            .onChange(of: projectsModel.document.workspaces.map(\.id)) { _, ids in
                if let selected = activeRunsWorkspaceFilterID, !ids.contains(selected) {
                    activeRunsWorkspaceFilterID = nil
                }
            }

            Button {
                runCoordinator.refreshProjects()
                if runCoordinator.hasActivePortTrackingSessions {
                    runCoordinator.refreshListeningPorts(force: true)
                }
            } label: {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 34, height: 34)
                        .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.10)))
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 34, height: 34)
                        .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.10)))
                }
            }
            .buttonStyle(.plain)
            .disabled(isRefreshing)
            .help("刷新运行会话与端口状态")
            .accessibilityLabel("刷新运行会话")
        }
    }

    private func activeRunsFailureBanner(_ failedItems: [ActiveRunMonitorItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .foregroundStyle(.red)
                Text("有 \(failedItems.count) 个运行会话出现异常")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.red)
                Spacer()
            }
            if failedItems.count > 3 {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(failedItems) { item in
                            activeRunsFailureBannerRow(item)
                        }
                    }
                }
                .frame(maxHeight: 132)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(failedItems) { item in
                        activeRunsFailureBannerRow(item)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.red.opacity(0.24))
        }
    }

    private func activeRunsFailureBannerRow(_ item: ActiveRunMonitorItem) -> some View {
        Button {
            openActiveRun(item)
        } label: {
            HStack(spacing: 10) {
                Text(item.configuration.name)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(item.workspaceName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                Text(item.session.failureMessage ?? projectRunStateTitle(item.session.state))
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text("查看")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(AppTheme.cardSurface.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看异常运行 \(item.configuration.name)")
    }

    private func activeRunsCard(_ runs: [ActiveRunMonitorItem], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("运行会话")
                            .font(.title3.bold())
                        Text(runs.count.formatted())
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    Text("跨工作区活动会话与运行失败记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 62)

            Divider()

            if runs.isEmpty {
                VStack(spacing: 10) {
                    ContentUnavailableView {
                        Label(
                            activeRunsWorkspaceFilterID == nil ? "当前没有运行会话" : "此工作区没有运行会话",
                            systemImage: "waveform.path.ecg"
                        )
                    } description: {
                        Text("在工作区启动运行配置后，会在这里统一监控状态、端口与内存占用。")
                    } actions: {
                        Button("前往工作区") {
                            if let workspaceID = activeRunsWorkspaceFilterID {
                                _ = projectsModel.selectWorkspace(workspaceID)
                            }
                            selectPage(.runs)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                GeometryReader { geometry in
                    let columns = ActiveRunTableColumns(availableWidth: geometry.size.width)
                    VStack(spacing: 0) {
                        activeRunTableHeader(columns)
                        Divider()
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(runs) { run in
                                    activeRunRow(run, columns: columns, now: now)
                                }
                            }
                        }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overviewCard(cornerRadius: 12)
    }

    private func activeRunTableHeader(_ columns: ActiveRunTableColumns) -> some View {
        HStack(spacing: columns.spacing) {
            Text("运行配置")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("所属工作区")
                .frame(width: columns.workspace, alignment: .leading)
            Text("关联项目")
                .frame(width: columns.project, alignment: .leading)
            Text("端口")
                .frame(width: columns.port)
            Text("状态")
                .frame(width: columns.status)
            Text("运行时长")
                .frame(width: columns.duration)
            Text("内存")
                .frame(width: columns.memory)
            Text("操作")
                .frame(width: columns.actions)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(Color.primary.opacity(0.025))
        .accessibilityHidden(true)
    }

    private func activeRunRow(
        _ run: ActiveRunMonitorItem,
        columns: ActiveRunTableColumns,
        now: Date
    ) -> some View {
        let tint = overviewRunColor(run.session.state)
        let canStop = run.session.state.isLive && run.session.state != .stopping

        return HStack(spacing: columns.spacing) {
            Button {
                openActiveRun(run)
            } label: {
                HStack(spacing: columns.spacing) {
                    activeRunConfigurationCell(run)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Label {
                        Text(run.workspaceName)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    } icon: {
                        Image(systemName: "folder").foregroundStyle(AppTheme.accent)
                    }
                    .font(.callout)
                    .frame(width: columns.workspace, alignment: .leading)
                    .help(run.workspaceName)
                    activeRunProjectCell(run)
                        .frame(width: columns.project, alignment: .leading)
                    Text(activeRunPortsText(run))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(width: columns.port)
                    activeRunStatusBadge(run.session.state, tint: tint)
                        .frame(width: columns.status)
                    Text(activeRunDurationText(run, now: now))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: columns.duration)
                    TimelineView(.periodic(from: .now, by: 2)) { _ in
                        Text(activeRunMemoryText(run))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: columns.memory)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 68)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(run.project?.title ?? "独立运行")，\(run.configuration.name)，\(projectRunStateTitle(run.session.state))")
            .accessibilityHint("打开运行会话")

            HStack(spacing: 6) {
                Button {
                    openActiveRun(run)
                } label: {
                    Label("终端", systemImage: "terminal")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(AppTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.accent.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .help("进入会话")
                .accessibilityLabel("打开 \(run.configuration.name) 的终端")

                Button(role: .destructive) {
                    runCoordinator.stopOrCloseTerminal(configurationID: run.configuration.id)
                } label: {
                    Image(systemName: run.session.state == .stopping ? "hourglass" : run.session.state.stopActionSymbol)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(canStop ? Color.red : Color.secondary)
                        .frame(width: 30, height: 32)
                        .background(
                            (canStop ? Color.red : Color.secondary).opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canStop)
                .help(run.session.state == .stopping ? "正在停止" : (run.session.state == .ready ? "关闭终端" : "停止"))
                .accessibilityLabel("\(run.session.state.stopActionTitle) \(run.configuration.name)")
            }
            .frame(width: columns.actions)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, run.hasFailure ? 6 : 0)
        .frame(maxWidth: .infinity, minHeight: 68)
        .background(run.hasFailure ? Color.red.opacity(0.03) : Color.primary.opacity(0.012))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func activeRunProjectCell(_ run: ActiveRunMonitorItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "folder.fill")
                .font(.system(size: 17))
                .foregroundStyle(AppTheme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(run.project?.title ?? "未关联项目")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if run.project != nil {
                    HStack(spacing: 5) {
                        Circle().fill(.secondary).frame(width: 6, height: 6)
                        Text(repositoryStateText(run.repositoryState))
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .help(run.project.map { "\($0.path)\n\(repositoryStateText(run.repositoryState))" } ?? "未关联项目")
    }

    private func activeRunConfigurationCell(_ run: ActiveRunMonitorItem) -> some View {
        HStack(spacing: 12) {
            runConfigurationLogo(run.configuration, size: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(run.configuration.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(run.session.lastSuccessfulCommand ?? run.configuration.command)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let failureMessage = run.session.failureMessage {
                    Text(failureMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .help(
            run.session.failureMessage.map {
                "\(run.configuration.name)\n\(run.session.lastSuccessfulCommand ?? run.configuration.command)\n错误：\($0)"
            } ?? "\(run.configuration.name)\n\(run.session.lastSuccessfulCommand ?? run.configuration.command)"
        )
    }

    private func activeRunStatusBadge(_ state: ProjectRunSessionState, tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Text(projectRunStateTitle(state))
                .lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(tint.opacity(0.10), in: Capsule())
        .fixedSize()
    }

    private func openActiveRun(_ run: ActiveRunMonitorItem) {
        openManagedRun(run.configuration)
    }

    private func openManagedRun(_ configuration: ProjectRunConfiguration) {
        guard selectWorkspaceForRun(configuration.id) else { return }
        selectedRunConfigurationID = configuration.id
        isRunDetailVisible = true
        runDetailTab = "终端"
        selectPage(.runs)
    }

    // MARK: - 端口占用

    private var portOccupancyPage: some View {
        let listeners = runCoordinator.liveListeners ?? []
        let ownedByPID = runCoordinator.ownedConfigurationByPID()
        let workspaces = projectsModel.document.workspaces
        let allRows = PortOccupancyProjection.rows(
            from: listeners,
            ownedByPID: ownedByPID,
            workspaces: workspaces
        )
        let managedCount = allRows.count(where: \.isManaged)
        let externalCount = allRows.count - managedCount
        let visibleRows = PortOccupancyProjection.rows(
            from: listeners,
            ownedByPID: ownedByPID,
            workspaces: workspaces,
            filter: portOccupancyFilter,
            query: portSearchText
        )

        return VStack(alignment: .leading, spacing: 14) {
            portOccupancyHeader(
                totalCount: allRows.count,
                managedCount: managedCount,
                externalCount: externalCount
            )

            if let error = runCoordinator.portScanError {
                portScanErrorBanner(error)
            }

            portOccupancyToolbar(
                totalCount: allRows.count,
                managedCount: managedCount,
                externalCount: externalCount
            )

            Group {
                if runCoordinator.liveListeners == nil && runCoordinator.isRefreshingListeningPorts {
                    VStack {
                        ProgressView("正在扫描端口监听…")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if runCoordinator.liveListeners == nil {
                    ContentUnavailableView {
                        Label("尚未读取端口占用", systemImage: "network")
                    } description: {
                        Text("点击立即扫描当前本机 TCP 监听端口。")
                    } actions: {
                        Button("立即扫描") {
                            runCoordinator.refreshListeningPorts(force: true)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if visibleRows.isEmpty {
                    let hasFilter = portOccupancyFilter != .all
                        || !portSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ContentUnavailableView {
                        Label(
                            hasFilter ? "没有匹配的监听端口" : "当前没有可见的 TCP 监听端口",
                            systemImage: hasFilter ? "magnifyingglass" : "network.slash"
                        )
                    } description: {
                        Text(hasFilter ? "尝试调整筛选条件或清空搜索关键词。" : "启动本地服务后，端口占用会实时显示在这里。")
                    } actions: {
                        if hasFilter {
                            Button("重置筛选") {
                                portOccupancyFilter = .all
                                portSearchText = ""
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(visibleRows) { row in
                                portOccupancyRow(row)
                            }
                        }
                        .padding(.bottom, 12)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: 1100, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppTheme.canvas)
    }

    private func portOccupancyHeader(totalCount: Int, managedCount: Int, externalCount: Int) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("端口占用")
                    .font(.system(size: 30, weight: .bold))
                HStack(spacing: 8) {
                    Text(runCoordinator.lastPortScanAt.map { "最近刷新：\(formatted($0))" } ?? "尚未刷新")
                    if runCoordinator.liveListeners != nil {
                        Text("· 共 \(totalCount) 项（\(managedCount) 个 DevEnv 托管 · \(externalCount) 个外部进程）")
                    }
                    if runCoordinator.isRefreshingListeningPorts {
                        Label("正在扫描", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                runCoordinator.refreshListeningPorts(force: true)
            } label: {
                if runCoordinator.isRefreshingListeningPorts {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 34, height: 34)
                        .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.10)))
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 34, height: 34)
                        .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.10)))
                }
            }
            .buttonStyle(.plain)
            .disabled(runCoordinator.isRefreshingListeningPorts)
            .help("刷新 TCP 监听端口")
            .accessibilityLabel("刷新端口占用")
        }
    }

    private func portScanErrorBanner(_ error: String) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(runCoordinator.liveListeners != nil ? "端口扫描失败，继续显示上次结果" : "端口扫描失败")
                        .fontWeight(.semibold)
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("重试") {
                    runCoordinator.refreshListeningPorts(force: true)
                }
                .disabled(runCoordinator.isRefreshingListeningPorts)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func portOccupancyToolbar(totalCount: Int, managedCount: Int, externalCount: Int) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                portFilterButton(.all, count: totalCount)
                portFilterButton(.managed, count: managedCount)
                portFilterButton(.external, count: externalCount)
            }
            .padding(4)
            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.primary.opacity(0.09))
            }

            Spacer(minLength: 8)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索端口、进程名、PID 或运行配置…", text: $portSearchText)
                    .textFieldStyle(.plain)
                    .focused($portSearchIsFocused)
                if !portSearchText.isEmpty {
                    Button {
                        portSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空端口搜索")
                }
            }
            .padding(.horizontal, 10)
            .frame(width: 280, height: 34)
            .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.primary.opacity(0.10))
            }
        }
    }

    private func portFilterButton(_ filter: PortOccupancyFilter, count: Int) -> some View {
        let isSelected = portOccupancyFilter == filter
        return Button {
            portOccupancyFilter = filter
        } label: {
            HStack(spacing: 6) {
                Text(filter.title)
                    .font(.callout.weight(.medium))
                Text(count.formatted())
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(isSelected ? AppTheme.accent : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        isSelected ? Color.white : Color.secondary.opacity(0.12),
                        in: Capsule()
                    )
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSelected ? AppTheme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(filter.title)，\(count) 项")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func portOccupancyRow(_ row: PortOccupancyRow) -> some View {
        let pidText = row.pids.count == 1
            ? "PID \(row.pids[0].formatted())"
            : "\(row.pids.count) 个进程 · PID \(row.pids.map { $0.formatted() }.joined(separator: "、"))"

        return HStack(alignment: .center, spacing: 14) {
            if let config = row.managedConfiguration {
                runConfigurationLogo(config, size: 42)
            } else {
                externalProcessIcon(row, size: 42)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(row.isManaged ? Color.green : Color.secondary.opacity(0.65))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(row.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(row.isManaged ? "DevEnv 托管" : "外部进程")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(row.isManaged ? AppTheme.accent : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (row.isManaged ? AppTheme.accent : Color.secondary).opacity(0.12),
                            in: Capsule()
                        )
                    if let workspaceName = row.workspaceName {
                        Label(workspaceName, systemImage: "folder")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(row.isManaged ? "\(row.processName) · \(pidText)" : pidText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2),
                alignment: .trailing,
                spacing: 6
            ) {
                ForEach(row.bindings, id: \.self) { binding in
                    listenerBindingBadge(binding)
                }
            }
            .frame(minWidth: 190, maxWidth: 420, alignment: .trailing)

            if let config = row.managedConfiguration {
                let sessionState = runCoordinator.session(for: config.id)?.state ?? .inactive
                let canStop = sessionState.isLive && sessionState != .stopping
                HStack(spacing: 6) {
                    Button {
                        openManagedRun(config)
                    } label: {
                        Label("终端", systemImage: "terminal")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(AppTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.accent.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .help("打开 \(config.name) 终端")

                    Button(role: .destructive) {
                        runCoordinator.stopOrCloseTerminal(configurationID: config.id)
                    } label: {
                        Image(systemName: sessionState == .stopping ? "hourglass" : sessionState.stopActionSymbol)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(canStop ? Color.red : Color.secondary)
                            .frame(width: 30, height: 30)
                            .background(
                                (canStop ? Color.red : Color.secondary).opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canStop)
                    .help(sessionState == .stopping ? "正在停止" : "停止 \(config.name)")
                    .accessibilityLabel("停止 \(config.name)")
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.cardSurface)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(row.isManaged ? AppTheme.accent.opacity(0.20) : Color.primary.opacity(0.09))
                }
        }
    }

    @ViewBuilder
    private func externalProcessIcon(_ row: PortOccupancyRow, size: CGFloat) -> some View {
        if let brand = devEnvRuntimeBrandForProcessName(row.processName) {
            devEnvRuntimeLogo(brand, size: size, padding: size * 7 / 40, cornerRadius: size * 9 / 40)
        } else if let appIcon = runningApplicationIcon(for: row.pids) {
            Image(nsImage: appIcon)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "network")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: size * 9 / 40, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    // MARK: - 通用辅助

    @discardableResult
    private func selectWorkspaceForRun(_ configurationID: String) -> Bool {
        guard let configuration = runCoordinator.runConfigurations().first(where: { $0.id == configurationID }) else {
            return false
        }
        guard projectsModel.selectWorkspace(configuration.workspaceID) else {
            return false
        }
        runProjectFilterID = nil
        runSearchText = ""
        runStatusFilter = .all
        return true
    }

    private func runConfigurationBrand(_ configuration: ProjectRunConfiguration) -> (assetName: String, color: Color)? {
        devEnvRunConfigurationBrand(configuration)
    }

    private func overviewRunColor(_ state: ProjectRunSessionState) -> Color {
        switch state {
        case .starting: .blue
        case .running: .green
        case .ready: .blue
        case .stopping: .orange
        case .stopFailed: .red
        case .restarting: .blue
        case .restartFailed: .red
        case .stopped: .secondary
        case .launchFailed: .red
        case let .exited(code): code == 0 ? .secondary : .red
        case .inactive: .secondary
        }
    }

    private func projectRunStateTitle(_ state: ProjectRunSessionState) -> String {
        switch state {
        case .inactive: "未启动"
        case .starting: "启动中"
        case .running: "执行中"
        case .ready: "终端就绪"
        case .stopping: "停止中"
        case .stopFailed: "停止失败"
        case .restarting: "重启中"
        case .restartFailed: "重启失败"
        case .stopped: "已结束"
        case let .exited(code): code == 0 ? "已退出" : "异常退出"
        case .launchFailed: "启动失败"
        }
    }

    private func repositoryStateText(_ state: ProjectRepositoryState) -> String {
        switch state {
        case let .branch(branch): branch
        case let .detached(commit): "detached \(commit)"
        case .nonGit: "非 Git 项目"
        case .unknown: "Git 未知"
        }
    }

    private func activeRunPortsText(_ run: ActiveRunMonitorItem) -> String {
        guard run.session.state == .running || run.session.state == .ready else { return "—" }
        guard let bindings = run.bindings else { return "未知" }
        let ports = Set(bindings.map(\.port)).sorted()
        return ports.isEmpty ? "无监听端口" : ports.map { ":\($0)" }.joined(separator: " · ")
    }

    private func activeRunMemoryText(_ run: ActiveRunMonitorItem) -> String {
        guard run.session.state == .running || run.session.state == .ready else { return "—" }
        guard let bytes = run.session.physicalMemoryBytes else { return "未知" }
        return byteCount(bytes)
    }

    private func activeRunDurationText(_ run: ActiveRunMonitorItem, now: Date) -> String {
        guard run.session.state == .running, let startedAt = run.session.startedAt else { return "—" }
        return runDuration(from: startedAt, now: now)
    }

    private func runDuration(from start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds < 60 { return "<1 分钟" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remainder) 分"
    }

    private func gitLogo(size: CGFloat) -> some View {
        runtimeLogo((assetName: "GitLogo", color: .orange), size: size, padding: size * 0.2, cornerRadius: size * 0.22)
    }

    private func runtimeLogo(
        _ brand: (assetName: String, color: Color), size: CGFloat = 48,
        padding: CGFloat = 8, cornerRadius: CGFloat = 11
    ) -> some View {
        devEnvRuntimeLogo(brand, size: size, padding: padding, cornerRadius: cornerRadius)
    }

    private func runningApplicationIcon(for pids: [Int32]) -> NSImage? {
        for pid in pids {
            if let icon = NSRunningApplication(processIdentifier: pid)?.icon { return icon }
        }
        return nil
    }

    private func listenerBindingBadge(_ binding: ListenerBinding) -> some View {
        let tint = binding.family == .ipv4 ? Color.blue : Color.purple

        return HStack(spacing: 6) {
            Text(binding.family.rawValue)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .fixedSize(horizontal: true, vertical: false)
            Text(listenerBindingText(binding))
                .font(.caption.monospaced())
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .layoutPriority(1)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            if !binding.isLoopback {
                ListenerExposureIcon()
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.primary.opacity(0.08))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func copyButton(_ value: String, help: String) -> some View {
        Button {
            copy(value)
        } label: {
            Label(copiedPath == value ? "已复制" : "复制", systemImage: copiedPath == value ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .focused($focusedCopyPath, equals: value)
        .help(help)
    }

    private func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        copiedPath = path
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedPath == path { copiedPath = nil }
        }
    }

    private func formatted(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private func byteCount(_ bytes: UInt64?) -> String {
        guard let bytes else { return "读取失败" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}

private struct ListenerExposureIcon: View {
    @State private var isShowingExplanation = false

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.caption.weight(.bold))
            .foregroundStyle(.orange)
            .padding(7)
            .background(Color.orange.opacity(0.17), in: Circle())
            .contentShape(Circle())
            .onHover { isShowingExplanation = $0 }
            .popover(isPresented: $isShowingExplanation, arrowEdge: .bottom) {
                Text("可能可被局域网访问。仅依据监听地址范围判断，未验证防火墙或其他设备的实际可达性。")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(width: 280, alignment: .leading)
            }
            .accessibilityLabel("可能可被局域网访问")
            .accessibilityHint("仅依据监听地址范围判断，未验证实际可达性")
    }
}

func devEnvRuntimeBrandForProcessName(_ processName: String) -> (assetName: String, color: Color)? {
    let trimmed = processName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let executable = URL(fileURLWithPath: trimmed).lastPathComponent.lowercased()
    guard !executable.isEmpty else { return nil }
    return devEnvRuntimeBrandID(forExecutable: executable).flatMap(devEnvRuntimeBrand)
}

func devEnvRunConfigurationBrand(_ configuration: ProjectRunConfiguration) -> (assetName: String, color: Color)? {
    devEnvRuntimeBrandID(forCommand: configuration.command).flatMap(devEnvRuntimeBrand)
}

func devEnvRuntimeBrandID(forCommand command: String) -> String? {
    let segments = devEnvCommandSegments(command)
    for tokens in segments {
        guard let executable = devEnvSegmentExecutable(tokens) else { continue }
        if let brandID = devEnvRuntimeBrandID(forExecutable: executable) {
            return brandID
        }
    }
    return nil
}

private func devEnvCommandSegments(_ command: String) -> [[String]] {
    var segments: [[String]] = []
    var currentSegment: [String] = []
    var currentToken = ""
    var quote: Character?
    var escaping = false

    func flushToken() {
        guard !currentToken.isEmpty else { return }
        currentSegment.append(currentToken)
        currentToken = ""
    }

    func flushSegment() {
        flushToken()
        guard !currentSegment.isEmpty else { return }
        segments.append(currentSegment)
        currentSegment = []
    }

    let chars = Array(command)
    var index = 0
    while index < chars.count {
        let ch = chars[index]
        if escaping {
            currentToken.append(ch)
            escaping = false
            index += 1
            continue
        }
        if let activeQuote = quote {
            if ch == "\\" && activeQuote == "\"" {
                escaping = true
            } else if ch == activeQuote {
                quote = nil
            } else {
                currentToken.append(ch)
            }
            index += 1
            continue
        }
        if ch == "\\" {
            escaping = true
            index += 1
            continue
        }
        if ch == "\"" || ch == "'" {
            quote = ch
            index += 1
            continue
        }
        if ch == "\n" || ch == "\r" || ch == ";" || ch == "|" {
            flushSegment()
            if ch == "|", index + 1 < chars.count, chars[index + 1] == "|" {
                index += 2
            } else {
                index += 1
            }
            continue
        }
        if ch == "&", index + 1 < chars.count, chars[index + 1] == "&" {
            flushSegment()
            index += 2
            continue
        }
        if ch.isWhitespace {
            flushToken()
            index += 1
            continue
        }
        currentToken.append(ch)
        index += 1
    }
    flushSegment()
    return segments
}

private func devEnvSegmentExecutable(_ tokens: [String]) -> String? {
    let wrappers: Set<String> = [
        "env", "nohup", "exec", "time", "command", "caffeinate", "sudo", "arch",
    ]
    let wrappersWithValueFlag: Set<String> = ["-u", "-C", "-S", "-g", "-p"]
    let setupBuiltins: Set<String> = [
        "source", ".", "export", "unset", "cd", "set", "eval", "alias",
        "ulimit", "umask", "mkdir", "rm", "cp", "mv", "chmod", "true", "false",
        "echo", "printf", "sleep", "nvm", "fnm", "mise", "asdf", "rbenv", "pyenv", "conda",
    ]

    var index = 0
    while index < tokens.count {
        let token = tokens[index]
        if token == "--" {
            index += 1
            continue
        }
        if devEnvIsEnvAssignment(token) {
            index += 1
            continue
        }
        let base = URL(fileURLWithPath: token).lastPathComponent.lowercased()
        if wrappers.contains(base) {
            index += 1
            while index < tokens.count {
                let next = tokens[index]
                if next == "--" {
                    index += 1
                    break
                }
                if devEnvIsEnvAssignment(next) {
                    index += 1
                    continue
                }
                if next.hasPrefix("-") {
                    index += 1
                    if wrappersWithValueFlag.contains(next), index < tokens.count {
                        index += 1
                    }
                    continue
                }
                break
            }
            continue
        }
        if base == "dotenv" || base == "dotenvx" {
            index += 1
            while index < tokens.count {
                let next = tokens[index]
                if next == "--" {
                    index += 1
                    break
                }
                if next == "run" {
                    index += 1
                    continue
                }
                if next.hasPrefix("-") {
                    index += 1
                    if ["-e", "-f", "-p", "--env", "--env-file"].contains(next), index < tokens.count {
                        index += 1
                    }
                    continue
                }
                break
            }
            continue
        }
        if setupBuiltins.contains(base) {
            return nil
        }
        return base
    }
    return nil
}

private func devEnvIsEnvAssignment(_ token: String) -> Bool {
    guard let equalIndex = token.firstIndex(of: "="), equalIndex > token.startIndex else { return false }
    let key = token[..<equalIndex]
    guard let first = key.first, first.isLetter || first == "_" else { return false }
    return key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
}

private func devEnvRuntimeBrandID(forExecutable executable: String) -> String? {
    let nodeExecutables: Set<String> = [
        "node", "nodejs", "npm", "npx", "pnpm", "pnpx", "yarn", "yarnpkg", "bun", "bunx", "deno",
        "vite", "next", "nuxt", "tsx", "ts-node", "nest", "webpack", "turbo", "esbuild", "rollup",
        "parcel", "astro", "svelte-kit", "remix", "react-scripts", "ng", "vue-cli-service",
        "nodemon", "pm2", "umi", "taro", "dumi", "storybook",
    ]
    if nodeExecutables.contains(executable) || devEnvMatchesVersionedBinary(executable, prefix: "node") {
        return "node"
    }

    let pythonExecutables: Set<String> = [
        "python", "python2", "python3", "pypy", "pypy3", "uv", "poetry", "pipenv", "pdm", "hatch",
        "rye", "pip", "pip3", "uvicorn", "gunicorn", "hypercorn", "daphne", "fastapi", "flask",
        "django-admin", "manage.py", "celery", "pytest", "streamlit", "gradio", "jupyter", "mkdocs",
    ]
    if pythonExecutables.contains(executable) || devEnvMatchesVersionedBinary(executable, prefix: "python") {
        return "python"
    }

    let goExecutables: Set<String> = [
        "go", "air", "golangci-lint", "gin", "realize", "templ", "dlv",
    ]
    if goExecutables.contains(executable) {
        return "go"
    }

    let javaExecutables: Set<String> = [
        "java", "javac", "mvn", "mvnw", "gradle", "gradlew", "sbt", "jbang", "spring", "quarkus",
    ]
    if javaExecutables.contains(executable) {
        return "java"
    }

    let rustExecutables: Set<String> = [
        "cargo", "rustc", "trunk", "dx", "bacon",
    ]
    if rustExecutables.contains(executable) {
        return "rust"
    }

    let rubyExecutables: Set<String> = [
        "ruby", "bundle", "bundler", "rails", "rake", "puma", "unicorn", "thin", "sidekiq",
        "foreman", "jekyll", "rspec",
    ]
    if rubyExecutables.contains(executable) || devEnvMatchesVersionedBinary(executable, prefix: "ruby") {
        return "ruby"
    }

    let luaExecutables: Set<String> = [
        "lua", "luajit", "openresty", "resty", "luarocks", "lapis",
    ]
    if luaExecutables.contains(executable) || devEnvMatchesVersionedBinary(executable, prefix: "lua") {
        return "lua"
    }

    return nil
}

private func devEnvMatchesVersionedBinary(_ executable: String, prefix: String) -> Bool {
    guard executable.hasPrefix(prefix), executable.count > prefix.count else { return false }
    let suffix = executable.dropFirst(prefix.count)
    guard let first = suffix.first, first.isNumber else { return false }
    return suffix.allSatisfy { $0.isNumber || $0 == "." }
}

func devEnvRuntimeBrand(_ id: String) -> (assetName: String, color: Color)? {
        switch id {
        case "node": ("RuntimeNodeLogo", Color(red: 0.37, green: 0.63, blue: 0.31))
        case "python": ("RuntimePythonLogo", Color(red: 0.22, green: 0.46, blue: 0.67))
        case "go": ("RuntimeGoLogo", Color(red: 0, green: 0.68, blue: 0.85))
        case "java": ("RuntimeJavaLogo", Color(red: 0.26, green: 0.45, blue: 0.57))
        case "rust": ("RuntimeRustLogo", .primary)
        case "ruby": ("RuntimeRubyLogo", Color(red: 0.80, green: 0.20, blue: 0.18))
        case "lua": ("RuntimeLuaLogo", Color(red: 0.17, green: 0.18, blue: 0.45))
        default: nil
        }
    }

func devEnvRuntimeLogo(
        _ brand: (assetName: String, color: Color),
        size: CGFloat = 48,
        padding: CGFloat = 8,
        cornerRadius: CGFloat = 11
    ) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(brand.color.opacity(0.10))
            Image(brand.assetName)
                .resizable()
                .scaledToFit()
                .foregroundStyle(brand.color)
                .padding(padding)
        }
        .frame(width: size, height: size)
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(brand.color.opacity(0.12))
        }
        .accessibilityHidden(true)
    }

/// Drop delegate for the run configuration tile grid.
///
/// The grid does not reorder cards while the pointer moves. Instead it records
/// which card (and which side) is under the pointer and only commits the move
/// when the user releases the drag, so the result matches the drop position.
struct RunTileDropDelegate: DropDelegate {
    let targetID: String
    let cardWidth: CGFloat
    @Binding var draggingID: String?
    @Binding var dropTargetID: String?
    @Binding var dropAfter: Bool
    let move: (String, String, Bool) -> Void

    private func updateTarget(_ info: DropInfo) {
        guard let draggingID, draggingID != targetID else {
            if dropTargetID == targetID { dropTargetID = nil }
            return
        }
        if dropTargetID != targetID { dropTargetID = targetID }
        let newAfter = info.location.x > cardWidth / 2
        if dropAfter != newAfter { dropAfter = newAfter }
    }

    func dropEntered(info: DropInfo) { updateTarget(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateTarget(info)
        return DropProposal(operation: .move)
    }

    func performDrop(info _: DropInfo) -> Bool {
        defer {
            draggingID = nil
            dropTargetID = nil
        }
        guard let draggingID, draggingID != targetID else { return false }
        move(draggingID, targetID, dropAfter)
        return true
    }

    func dropExited(info _: DropInfo) {
        if dropTargetID == targetID { dropTargetID = nil }
    }
}
