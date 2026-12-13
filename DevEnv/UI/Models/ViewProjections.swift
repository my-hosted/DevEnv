import Foundation
import SwiftUI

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
        )
        return queryTokens.allSatisfy { token in
            candidates.contains { fieldMatches($0.field, value: $0.value, token: token) }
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
        let visibleEntries = allFields.filter { visibleSet.contains($0.field) }

        guard let hiddenOnlyToken = queryTokens.first(where: { token in
            !visibleEntries.contains { fieldMatches($0.field, value: $0.value, token: token) }
        }) else {
            return nil
        }

        guard let matched = allFields.first(where: {
            !visibleSet.contains($0.field) && fieldMatches($0.field, value: $0.value, token: hiddenOnlyToken)
        }) else {
            return nil
        }

        let normalized = collapseWhitespace(matched.value)
        let snippetToken = (matched.field == .ports && hiddenOnlyToken.hasPrefix(":"))
            ? String(hiddenOnlyToken.dropFirst())
            : hiddenOnlyToken
        return RunSearchMatchHint(
            field: matched.field,
            label: matched.field.hintLabel,
            snippet: snippet(in: normalized, matching: snippetToken),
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

    private static func fieldMatches(_ field: RunSearchMatchField, value: String, token: String) -> Bool {
        if value.localizedCaseInsensitiveContains(token) {
            return true
        }
        if field == .ports, token.hasPrefix(":"), token.count > 1 {
            let portToken = String(token.dropFirst())
            if portToken.allSatisfy(\.isNumber) {
                return value.localizedCaseInsensitiveContains(portToken)
            }
        }
        return false
    }

    private static func searchableFields(
        for configuration: ProjectRunConfiguration,
        projectTitle: String,
        projectPath: String,
        ports: [Int]
    ) -> [(field: RunSearchMatchField, value: String)] {
        let portsText = formattedPortList(ports)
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

struct ActiveRunMonitorSummary: Equatable, Sendable {
    let runningCount: Int
    let readyCount: Int
    let failedCount: Int
}

enum ActiveRunMonitorProjection {
    @MainActor
    static func summary(from items: [ActiveRunMonitorItem]) -> ActiveRunMonitorSummary {
        ActiveRunMonitorSummary(
            runningCount: items.count { $0.session.state == .running },
            readyCount: items.count { $0.session.state == .ready },
            failedCount: items.count(where: \.hasFailure)
        )
    }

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
