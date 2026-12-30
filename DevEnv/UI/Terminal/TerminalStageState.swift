import SwiftUI

enum TerminalSplitSlot: Equatable, Sendable {
    case primary
    case secondary
}

struct TerminalSplitAssignment: Equatable, Sendable {
    let primaryID: String?
    let secondaryID: String?
}

struct TerminalDirectorAssignment: Equatable, Sendable {
    let masterID: String?
    let stackIDs: [String]
}

/// 双屏模式左右分隔比例约束（DEC-012: A）。
enum TerminalSplitRatio {
    static let defaultRatio: CGFloat = 0.5
    static let minRatio: CGFloat = 0.25
    static let maxRatio: CGFloat = 0.75

    static func clamped(_ ratio: CGFloat) -> CGFloat {
        guard ratio.isFinite else { return defaultRatio }
        return min(max(ratio, minRatio), maxRatio)
    }
}

/// 终端舞台日志搜索准入策略（REV-002）：未全屏网格态不允许打开悬浮搜索或执行 `⌘G`/`⇧⌘G`，防止幽灵搜索态与高亮残留。
enum TerminalStageSearchPolicy {
    static func canSearchTerminalLogs(
        layout: TerminalStageLayout,
        fullscreenConfigurationID: String?,
        hasTerminal: Bool
    ) -> Bool {
        guard hasTerminal else { return false }
        if layout == .grid {
            return fullscreenConfigurationID != nil
        }
        return true
    }
}

/// 终端舞台全屏卡片 ID 生命周期校验策略（REV-002）：
/// 按全局配置集合与当前网格可见卡片集合联合校验，跨工作区全屏不会因当前工作区配置变动被误踢出，
/// 且当全屏卡片停止并移出当前网格列表时立即清零。
enum TerminalGridFullscreenPolicy {
    static func validatedFullscreenID(
        _ fullscreenID: String?,
        layout: TerminalStageLayout,
        gridConfigurationIDs: [String],
        allConfigurationIDs: Set<String>
    ) -> String? {
        guard let fullscreenID, allConfigurationIDs.contains(fullscreenID) else {
            return nil
        }
        if layout == .grid {
            return gridConfigurationIDs.contains(fullscreenID) ? fullscreenID : nil
        }
        return fullscreenID
    }
}

/// 终端快捷键（`⌘K` / 菜单「滚至终端底部」）的目标会话解析策略（REV-003）：
/// 1. 优先命中当前 `firstResponder` 所在的托管终端视图（支持未全屏网格卡片、双屏副槽、导播台副屏）；
/// 2. 未命中具体终端视图时，未全屏网格态返回 `nil` 防止误操作旧焦点终端，其余布局回退至 `activeStageConfigurationID`。
enum TerminalFocusedCommandTarget {
    @MainActor
    static func resolveConfigurationID(
        firstResponder: NSResponder?,
        terminalViewsByConfigurationID: [String: NSView],
        layout: TerminalStageLayout,
        fullscreenConfigurationID: String?,
        activeStageConfigurationID: String?
    ) -> String? {
        if let responderView = firstResponder as? NSView {
            for (configurationID, terminalView) in terminalViewsByConfigurationID {
                if responderView === terminalView || responderView.isDescendant(of: terminalView) {
                    return configurationID
                }
            }
        }
        if layout == .grid && fullscreenConfigurationID == nil {
            return nil
        }
        return activeStageConfigurationID
    }
}

/// 终端舞台独立「✕ 关闭终端」图标按钮显示策略（DEC-006）：
/// `.ready` 态下主操作按钮本身已切换为「✕ 关闭」，不得再在同栏重复展示第二个「✕」关闭按钮。
enum TerminalCloseButtonPolicy {
    static func showsStandaloneCloseButton(
        hasTerminal: Bool,
        state: ProjectRunSessionState
    ) -> Bool {
        hasTerminal && state != .ready
    }
}

/// 终端舞台右侧 `⌘I` Inspector 抽屉控件策略（DEC-009）：
/// 单屏顶栏已常驻完整 `⋯` 更多菜单，抽屉底部仅在非单屏（双屏/导播台）时展示 `⋯` 菜单。
enum TerminalInspectorPolicy {
    static func showsMoreMenu(for layout: TerminalStageLayout) -> Bool {
        layout != .single
    }
}

/// 终端舞台顶栏与卡片头宽度自适应密度策略（DEC-004: A / DEC-005: A）。
/// 纯逻辑函数，供单屏顶栏、导播台主/副屏卡片头与双屏窗格头共享，并由 `WorkspaceNavigationTests` 覆盖边界。
enum TerminalStageHeaderDensity {
    /// 单屏主顶栏密度档位（`terminalStageSingleHeader`）。
    enum SingleHeader: Equatable, Sendable {
        /// 宽幅充裕（≥ 1000pt，含默认 1280pt 窗口展开侧栏）：保留全部中文标签。
        case regular
        /// 中等宽度（780pt ..< 1000pt）：次要操作（打开网页 / 搜日志 / 跟随）收折为纯图标+Tooltip，保留主启停与账号文字。
        case compact
        /// 极窄宽度（< 780pt，如 1020pt 最小窗口展开侧栏）：账号按钮一并收折为图标；< 680pt 时主启停进一步紧凑。
        case minimal

        var showsSecondaryLabels: Bool { self == .regular }
        var showsAccountLabel: Bool { self != .minimal }
    }

    /// 导播台主屏卡片头密度档位（`directorMasterPane`）。
    enum DirectorMaster: Equatable, Sendable {
        /// 宽幅充裕（≥ 680pt）：保留全部中文标签与状态胶囊。
        case regular
        /// 中等宽度（450pt ..< 680pt，含默认窗口导播台主屏）：次要操作（打开网页 / 跟随 / 搜日志）收折为纯图标+Tooltip，保留主启停文字与状态胶囊。
        case compact
        /// 较窄宽度（340pt ..< 450pt，如展开 288pt Inspector 抽屉）：主启停转纯图标、状态胶囊转圆点、复制/清空收进 `⋯` 菜单。
        case tight
        /// 极窄宽度（< 340pt，如最小窗口同时展开侧栏与 Inspector）：仅外显 Logo、标题、状态点、主启停图标与 `⋯` 全量次要菜单。
        case minimal

        var showsSecondaryLabels: Bool { self == .regular }
        var showsPrimaryRunLabel: Bool { self == .regular || self == .compact }
        var showsStatusBadge: Bool { self == .regular || self == .compact }
        var collapsesUtilityActionsIntoMenu: Bool { self == .tight || self == .minimal }
        var collapsesAllSecondaryActionsIntoMenu: Bool { self == .minimal }
    }

    static let singleRegularMinWidth: CGFloat = 1000
    static let singleCompactMinWidth: CGFloat = 780
    static let singlePrimaryIconOnlyMaxWidth: CGFloat = 680

    static let directorMasterRegularMinWidth: CGFloat = 680
    static let directorMasterCompactMinWidth: CGFloat = 450
    static let directorMasterTightMinWidth: CGFloat = 340

    static let directorStackMinLabelWidth: CGFloat = 260
    static let directorStackCrowdedLabelMinWidth: CGFloat = 360

    static let splitPaneCompactActionsThreshold: CGFloat = 320

    static func singleHeader(for width: CGFloat) -> SingleHeader {
        if width == .infinity { return .regular }
        guard width.isFinite, width > 0 else { return .minimal }
        if width >= singleRegularMinWidth {
            return .regular
        }
        if width >= singleCompactMinWidth {
            return .compact
        }
        return .minimal
    }

    static func singleHeaderShowsPrimaryRunLabel(for width: CGFloat) -> Bool {
        if width == .infinity { return true }
        guard width.isFinite, width > 0 else { return false }
        return width >= singlePrimaryIconOnlyMaxWidth
    }

    static func directorMaster(for width: CGFloat) -> DirectorMaster {
        if width == .infinity { return .regular }
        guard width.isFinite, width > 0 else { return .minimal }
        if width >= directorMasterRegularMinWidth {
            return .regular
        }
        if width >= directorMasterCompactMinWidth {
            return .compact
        }
        if width >= directorMasterTightMinWidth {
            return .tight
        }
        return .minimal
    }

    /// 导播台副屏是否展示完整「推入主屏」文字（DEC-005: A）：
    /// 常态完整显示；仅在副屏较窄且叠加端口/异常/就绪徽标与重启按钮（或极端窄度）时收折为 `⇄` 图标+Tooltip。
    static func directorStackShowsPromoteLabel(
        cardWidth: CGFloat,
        hasSupplementalBadge: Bool,
        showsRestartButton: Bool
    ) -> Bool {
        if cardWidth == .infinity { return true }
        guard cardWidth.isFinite, cardWidth > 0 else { return false }
        if cardWidth < directorStackMinLabelWidth {
            return false
        }
        if hasSupplementalBadge && showsRestartButton && cardWidth < directorStackCrowdedLabelMinWidth {
            return false
        }
        return true
    }

    /// 双屏窗格被拖窄时是否将低频次要图标收进 `⋯` 菜单防溢出裁剪。
    static func splitPaneCollapsesSecondaryActions(paneWidth: CGFloat) -> Bool {
        if paneWidth == .infinity { return false }
        guard paneWidth.isFinite, paneWidth > 0 else { return true }
        return paneWidth < splitPaneCompactActionsThreshold
    }
}

/// 终端舞台多槽位单宿主解析与去重状态机（阶段 2 核心铁律）：
/// 保证在双屏 / 导播台 / 网格任意形态下，同一 `configuration.id` 绝不同时出现在两个可见终端槽位。
enum TerminalStageSlots {
    static func resolveSplit(
        primaryID: String?,
        secondaryID: String?,
        currentWorkspaceID: String,
        allConfigurations: [ProjectRunConfiguration],
        isLiveOrFailed: (String) -> Bool
    ) -> TerminalSplitAssignment {
        let resolvedPrimary = WorkspaceTreeProjection.resolveFocusedConfigurationID(
            currentSelection: primaryID,
            currentWorkspaceID: currentWorkspaceID,
            allConfigurations: allConfigurations,
            isLiveOrFailed: isLiveOrFailed
        )
        guard let resolvedPrimary else {
            return TerminalSplitAssignment(primaryID: nil, secondaryID: nil)
        }

        let candidates = prioritizedCandidates(
            excluding: [resolvedPrimary],
            currentWorkspaceID: currentWorkspaceID,
            allConfigurations: allConfigurations,
            isLiveOrFailed: isLiveOrFailed
        )

        let resolvedSecondary: String? = if let secondaryID,
                                            secondaryID != resolvedPrimary,
                                            allConfigurations.contains(where: { $0.id == secondaryID }) {
            secondaryID
        } else {
            candidates.first
        }

        return TerminalSplitAssignment(primaryID: resolvedPrimary, secondaryID: resolvedSecondary)
    }

    static func swapSplit(_ assignment: TerminalSplitAssignment) -> TerminalSplitAssignment {
        guard let primary = assignment.primaryID, let secondary = assignment.secondaryID else {
            return assignment
        }
        return TerminalSplitAssignment(primaryID: secondary, secondaryID: primary)
    }

    /// 在双屏的指定槽位切换配置：若选中配置已挂载在另一槽位，则原子互换，杜绝双挂载。
    static func assignSplitSlot(
        _ slot: TerminalSplitSlot,
        configurationID: String,
        current: TerminalSplitAssignment
    ) -> TerminalSplitAssignment {
        switch slot {
        case .primary:
            if configurationID == current.secondaryID {
                return TerminalSplitAssignment(primaryID: configurationID, secondaryID: current.primaryID)
            }
            return TerminalSplitAssignment(primaryID: configurationID, secondaryID: current.secondaryID)
        case .secondary:
            if configurationID == current.primaryID {
                return TerminalSplitAssignment(primaryID: current.secondaryID, secondaryID: configurationID)
            }
            return TerminalSplitAssignment(primaryID: current.primaryID, secondaryID: configurationID)
        }
    }

    static func resolveDirector(
        masterID: String?,
        preferredStackIDs: [String],
        currentWorkspaceID: String,
        allConfigurations: [ProjectRunConfiguration],
        isLiveOrFailed: (String) -> Bool,
        maxStackCount: Int = 3
    ) -> TerminalDirectorAssignment {
        let resolvedMaster = WorkspaceTreeProjection.resolveFocusedConfigurationID(
            currentSelection: masterID,
            currentWorkspaceID: currentWorkspaceID,
            allConfigurations: allConfigurations,
            isLiveOrFailed: isLiveOrFailed
        )
        guard let resolvedMaster else {
            return TerminalDirectorAssignment(masterID: nil, stackIDs: [])
        }
        let validIDs = Set(allConfigurations.map(\.id))
        var stack: [String] = []
        var used: Set<String> = [resolvedMaster]

        // 先保留已排定且仍然有效的副屏槽位，保持用户推入/互换后的视觉稳定性
        for id in preferredStackIDs where stack.count < maxStackCount {
            if validIDs.contains(id), used.insert(id).inserted {
                stack.append(id)
            }
        }

        if stack.count < maxStackCount {
            let candidates = prioritizedCandidates(
                excluding: used,
                currentWorkspaceID: currentWorkspaceID,
                allConfigurations: allConfigurations,
                isLiveOrFailed: isLiveOrFailed
            )
            for id in candidates where stack.count < maxStackCount {
                if used.insert(id).inserted {
                    stack.append(id)
                }
            }
        }

        return TerminalDirectorAssignment(masterID: resolvedMaster, stackIDs: stack)
    }

    /// 导播台「⇄ 推入主屏」：原子互换主屏与目标副屏槽位，确保零重复与零白屏。
    static func promoteToMaster(
        _ promotedID: String,
        current: TerminalDirectorAssignment
    ) -> TerminalDirectorAssignment {
        guard current.masterID != promotedID else { return current }
        var nextStack = current.stackIDs
        if let oldMaster = current.masterID {
            if let index = nextStack.firstIndex(of: promotedID) {
                nextStack[index] = oldMaster
            } else {
                nextStack.insert(oldMaster, at: 0)
            }
        } else {
            nextStack.removeAll { $0 == promotedID }
        }
        // 严格去重并剔除新主屏 ID
        var deduped: [String] = []
        var seen: Set<String> = [promotedID]
        for id in nextStack where seen.insert(id).inserted {
            deduped.append(id)
        }
        return TerminalDirectorAssignment(masterID: promotedID, stackIDs: deduped)
    }

    /// 导播台副屏指定槽位换槽（DEC-012: A）：
    /// - 若目标配置已在主屏，则原子互换主屏与该副屏；
    /// - 若目标配置已在另一副屏槽位，则原子互换两个副屏；
    /// - 否则将目标配置替换进该副屏槽位，严格保证全舞台零重复挂载。
    static func assignDirectorStackSlot(
        at index: Int,
        configurationID: String,
        current: TerminalDirectorAssignment
    ) -> TerminalDirectorAssignment {
        guard current.stackIDs.indices.contains(index) else { return current }
        let existingAtSlot = current.stackIDs[index]
        guard existingAtSlot != configurationID else { return current }

        if configurationID == current.masterID {
            var nextStack = current.stackIDs
            // 主屏与该副屏原子互换：原副屏成为主屏，原主屏落入该副屏槽位
            nextStack[index] = configurationID
            return TerminalDirectorAssignment(masterID: existingAtSlot, stackIDs: nextStack)
        }

        var nextStack = current.stackIDs
        if let otherIndex = nextStack.firstIndex(of: configurationID) {
            nextStack[otherIndex] = existingAtSlot
            nextStack[index] = configurationID
        } else {
            nextStack[index] = configurationID
        }

        var deduped: [String] = []
        var seen: Set<String> = []
        if let masterID = current.masterID {
            seen.insert(masterID)
        }
        for id in nextStack where seen.insert(id).inserted {
            deduped.append(id)
        }
        return TerminalDirectorAssignment(masterID: current.masterID, stackIDs: deduped)
    }

    private static func prioritizedCandidates(
        excluding excluded: Set<String>,
        currentWorkspaceID: String,
        allConfigurations: [ProjectRunConfiguration],
        isLiveOrFailed: (String) -> Bool
    ) -> [String] {
        let workspaceConfigs = allConfigurations.filter { $0.workspaceID == currentWorkspaceID }
        let otherConfigs = allConfigurations.filter { $0.workspaceID != currentWorkspaceID }

        let orderedGroups: [[ProjectRunConfiguration]] = [
            workspaceConfigs.filter { isLiveOrFailed($0.id) },
            otherConfigs.filter { isLiveOrFailed($0.id) },
            workspaceConfigs.filter { !isLiveOrFailed($0.id) },
            otherConfigs.filter { !isLiveOrFailed($0.id) },
        ]

        var result: [String] = []
        var seen = excluded
        for group in orderedGroups {
            for config in group where seen.insert(config.id).inserted {
                result.append(config.id)
            }
        }
        return result
    }
}

/// 终端缓冲区日志搜索计数与索引循环辅助（纯逻辑，供悬浮搜索条与单测使用）。
enum TerminalBufferSearchHelper {
    struct MatchResult: Equatable, Sendable {
        let count: Int
        let hasInvalidRegex: Bool
    }

    static func matchCount(in text: String, query: String, caseSensitive: Bool) -> Int {
        evaluateMatches(in: text, query: query, caseSensitive: caseSensitive, regex: false, wholeWord: false).count
    }

    static func evaluateMatches(
        in text: String,
        query: String,
        caseSensitive: Bool,
        regex: Bool,
        wholeWord: Bool
    ) -> MatchResult {
        guard !query.isEmpty, !text.isEmpty else {
            return MatchResult(count: 0, hasInvalidRegex: false)
        }
        if !regex && !wholeWord {
            let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
            var count = 0
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text.range(of: query, options: options, range: searchStart ..< text.endIndex) {
                count += 1
                searchStart = range.upperBound
            }
            return MatchResult(count: count, hasInvalidRegex: false)
        }

        let basePattern = regex ? query : NSRegularExpression.escapedPattern(for: query)
        let pattern = wholeWord ? "\\b(?:\(basePattern))\\b" : basePattern
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options) else {
            return MatchResult(count: 0, hasInvalidRegex: true)
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        let count = expression.numberOfMatches(in: text, options: [], range: range)
        return MatchResult(count: count, hasInvalidRegex: false)
    }

    static func initialIndex(total: Int, newestFirst: Bool) -> Int {
        guard total > 0 else { return 0 }
        return newestFirst ? total : 1
    }

    static func stepIndex(current: Int, total: Int, forward: Bool) -> Int {
        guard total > 0 else { return 0 }
        if current <= 0 || current > total {
            return forward ? 1 : total
        }
        if forward {
            return current >= total ? 1 : current + 1
        } else {
            return current <= 1 ? total : current - 1
        }
    }
}

/// 悬浮在终端画布右上角的日志搜索条（DEC-012: A，支持大小写、正则、整词与 ⌘G/⇧⌘G）。
struct TerminalLogSearchBar: View {
    @Binding var query: String
    @Binding var caseSensitive: Bool
    @Binding var useRegex: Bool
    @Binding var wholeWord: Bool
    let hasInvalidRegex: Bool
    let currentMatch: Int
    let totalMatches: Int
    let terminalColorScheme: ColorScheme
    let isSearchFocused: FocusState<Bool>.Binding
    let onSubmitNext: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(hasInvalidRegex ? AppTheme.statusError : .secondary)

            TextField("搜索终端日志…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 152)
                .focused(isSearchFocused)
                .onSubmit { onSubmitNext() }
                .accessibilityLabel("搜索终端日志")

            Text(countLabel)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(hasInvalidRegex ? AppTheme.statusError : (totalMatches > 0 ? AppTheme.statusWarning : .secondary))
                .frame(minWidth: 38, alignment: .trailing)

            searchOptionToggle(
                label: "Aa",
                isActive: caseSensitive,
                help: caseSensitive ? "区分大小写（已开启）" : "区分大小写（已关闭）",
                accessibilityLabel: "切换区分大小写"
            ) {
                caseSensitive.toggle()
            }

            searchOptionToggle(
                label: ".*",
                isActive: useRegex,
                help: useRegex ? "正则表达式（已开启）" : "正则表达式（已关闭）",
                accessibilityLabel: "切换正则表达式搜索"
            ) {
                useRegex.toggle()
            }

            searchOptionToggle(
                label: "W",
                isActive: wholeWord,
                help: wholeWord ? "整词匹配（已开启）" : "整词匹配（已关闭）",
                accessibilityLabel: "切换整词匹配"
            ) {
                wholeWord.toggle()
            }

            searchIconButton("chevron.up", help: "上一处匹配 (⇧⌘G)", disabled: query.isEmpty || hasInvalidRegex, action: onPrevious)
            searchIconButton("chevron.down", help: "下一处匹配 (⌘G)", disabled: query.isEmpty || hasInvalidRegex, action: onNext)
            searchIconButton("xmark", help: "关闭搜索 (Esc)", disabled: false, action: onClose)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(AppTheme.terminalHeader.opacity(0.96), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(hasInvalidRegex ? AppTheme.statusError.opacity(0.65) : AppTheme.accent.opacity(0.38))
        }
        .shadow(
            color: .black.opacity(terminalColorScheme == .dark ? 0.42 : 0.14),
            radius: terminalColorScheme == .dark ? 14 : 10,
            x: 0,
            y: 6
        )
        .environment(\.colorScheme, terminalColorScheme)
        .onExitCommand(perform: onClose)
        .blocksWindowFillDoubleClick()
    }

    private var countLabel: String {
        if query.isEmpty { return "" }
        if hasInvalidRegex { return "正则无效" }
        if totalMatches == 0 { return "0/0" }
        let displayedCurrent = max(1, min(currentMatch, totalMatches))
        return "\(displayedCurrent)/\(totalMatches)"
    }

    private func searchOptionToggle(
        label: String,
        isActive: Bool,
        help: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(isActive ? AppTheme.accent : .secondary)
                .frame(width: 24, height: 22)
                .background(
                    isActive ? AppTheme.accent.opacity(0.18) : AppTheme.terminalControlFill,
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func searchIconButton(
        _ symbol: String,
        help: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(disabled ? 0.35 : 0.85))
                .frame(width: 22, height: 22)
                .background(AppTheme.terminalControlFill, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}
