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
    static func matchCount(in text: String, query: String, caseSensitive: Bool) -> Int {
        guard !query.isEmpty, !text.isEmpty else { return 0 }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var count = 0
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: query, options: options, range: searchStart ..< text.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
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

/// 悬浮在终端画布右上角的日志搜索条（对齐 t1-tree-focus.png）。
struct TerminalLogSearchBar: View {
    @Binding var query: String
    @Binding var caseSensitive: Bool
    let currentMatch: Int
    let totalMatches: Int
    let terminalColorScheme: ColorScheme
    let isSearchFocused: FocusState<Bool>.Binding
    let onSubmitNext: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("搜索终端日志…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 156)
                .focused(isSearchFocused)
                .onSubmit { onSubmitNext() }
                .accessibilityLabel("搜索终端日志")

            Text(countLabel)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(totalMatches > 0 ? AppTheme.statusWarning : .secondary)
                .frame(minWidth: 36, alignment: .trailing)

            Button {
                caseSensitive.toggle()
            } label: {
                Text("Aa")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(caseSensitive ? AppTheme.accent : .secondary)
                    .frame(width: 24, height: 22)
                    .background(
                        caseSensitive ? AppTheme.accent.opacity(0.18) : AppTheme.terminalControlFill,
                        in: RoundedRectangle(cornerRadius: 5)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(caseSensitive ? "区分大小写（已开启）" : "区分大小写（已关闭）")
            .accessibilityLabel("切换区分大小写")

            searchIconButton("chevron.up", help: "上一处匹配", disabled: query.isEmpty, action: onPrevious)
            searchIconButton("chevron.down", help: "下一处匹配", disabled: query.isEmpty, action: onNext)
            searchIconButton("xmark", help: "关闭搜索 (Esc)", disabled: false, action: onClose)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(AppTheme.terminalHeader.opacity(0.96), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(AppTheme.accent.opacity(0.38))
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
        if totalMatches == 0 { return "0/0" }
        let displayedCurrent = max(1, min(currentMatch, totalMatches))
        return "\(displayedCurrent)/\(totalMatches)"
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
