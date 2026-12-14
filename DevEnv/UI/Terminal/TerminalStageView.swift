import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension ContentView {
    var isAnyTextInputFocused: Bool {
        sidebarSearchIsFocused
            || terminalSearchIsFocused
            || runSearchIsFocused
            || projectSearchIsFocused
            || portSearchIsFocused
    }

    /// 终端舞台当前主聚焦配置。
    var focusedTerminalConfiguration: ProjectRunConfiguration? {
        let allConfigs = runCoordinator.runConfigurations()
        guard let targetID = WorkspaceTreeProjection.resolveFocusedConfigurationID(
            currentSelection: selectedRunConfigurationID,
            currentWorkspaceID: projectsModel.currentWorkspace.id,
            allConfigurations: allConfigs,
            isLiveOrFailed: isConfigurationLiveOrFailed
        ) else {
            return nil
        }
        return allConfigs.first { $0.id == targetID }
    }

    /// 当前双屏槽位解析结果（严格单宿主去重）。
    var currentSplitAssignment: TerminalSplitAssignment {
        TerminalStageSlots.resolveSplit(
            primaryID: selectedRunConfigurationID,
            secondaryID: secondarySplitConfigurationID,
            currentWorkspaceID: projectsModel.currentWorkspace.id,
            allConfigurations: runCoordinator.runConfigurations(),
            isLiveOrFailed: isConfigurationLiveOrFailed
        )
    }

    /// 当前导播台主/副槽位解析结果（严格单宿主去重，副屏最多 3 路）。
    var currentDirectorAssignment: TerminalDirectorAssignment {
        TerminalStageSlots.resolveDirector(
            masterID: selectedRunConfigurationID,
            preferredStackIDs: directorStackOrder,
            currentWorkspaceID: projectsModel.currentWorkspace.id,
            allConfigurations: runCoordinator.runConfigurations(),
            isLiveOrFailed: isConfigurationLiveOrFailed,
            maxStackCount: 3
        )
    }

    /// 当前用于 Inspector 抽屉、日志搜索与账号速查的激活配置（双屏跟随当前激活窗格，网格放大态跟随全屏卡片）。
    var activeStageConfiguration: ProjectRunConfiguration? {
        let allConfigs = runCoordinator.runConfigurations()
        switch terminalStageLayout {
        case .split:
            let assignment = currentSplitAssignment
            let targetID = activeSplitSlot == .secondary
                ? (assignment.secondaryID ?? assignment.primaryID)
                : assignment.primaryID
            return targetID.flatMap { id in allConfigs.first { $0.id == id } }
        case .director:
            return currentDirectorAssignment.masterID.flatMap { id in allConfigs.first { $0.id == id } }
        case .grid:
            if let fullscreenID = fullscreenRunConfigurationID,
               let zoomed = allConfigs.first(where: { $0.id == fullscreenID }) {
                return zoomed
            }
            return focusedTerminalConfiguration
        case .single:
            return focusedTerminalConfiguration
        }
    }

    /// 跨工作区活跃/异常会话（供底部活跃会话秒切条与 ⌘1–⌘9 使用）。
    var crossWorkspaceActiveSessionItems: [ActiveRunMonitorItem] {
        let workspaceNameByID = Dictionary(
            uniqueKeysWithValues: projectsModel.document.workspaces.map { ($0.id, $0.name) }
        )
        return ActiveRunMonitorProjection.items(
            configurations: runCoordinator.runConfigurations(),
            sessionForID: { runCoordinator.session(for: $0) },
            projectForConfig: { $0.associatedProject(in: projectsModel.records) },
            workspaceNameForID: { workspaceNameByID[$0] ?? "未知工作区" },
            bindingsForConfig: { runCoordinator.listenerBindings(for: $0) },
            repositoryStateForProject: { projectsModel.repositoryState(for: $0) }
        )
    }

    /// 网格模式下展示的配置集合（DEC-012: A）：默认展示跨工作区全部活跃/异常终端，可一键切回当前工作区全部配置。
    var stageGridConfigurations: [ProjectRunConfiguration] {
        switch terminalGridScope {
        case .crossWorkspaceActive:
            return crossWorkspaceActiveSessionItems.map(\.configuration)
        case .currentWorkspaceAll:
            let base = runCoordinator.activeConfigurationsFirst(
                runCoordinator.runConfigurations(workspaceID: projectsModel.currentWorkspace.id)
            )
            return RunTileOrder.arrange(base, storedOrder: runTileOrder)
        }
    }

    private func isConfigurationLiveOrFailed(_ configurationID: String) -> Bool {
        guard let session = runCoordinator.session(for: configurationID) else { return false }
        return session.state.isLive || session.failureMessage != nil
    }

    private func configurationByID(_ id: String?) -> ProjectRunConfiguration? {
        guard let id else { return nil }
        return runCoordinator.runConfigurations().first { $0.id == id }
    }

    @ViewBuilder
    private var terminalStageActiveDeletionBanner: some View {
        if runCoordinator.activeDeletion != nil {
            activeDeletionBanner
        }
    }

    var terminalStageView: some View {
        VStack(spacing: 0) {
            if let storageError = projectsModel.storageError {
                managementTopBar {
                    Text("终端舞台")
                        .font(.system(size: 13.5, weight: .bold))
                } trailing: {
                    EmptyView()
                }
                terminalStageActiveDeletionBanner
                runStorageErrorView(storageError)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                switch terminalStageLayout {
                case .single:
                    terminalStageSingleContent
                case .split:
                    terminalStageSplitContent
                case .director:
                    terminalStageDirectorContent
                case .grid:
                    terminalStageGridContent
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppTheme.canvas)
        .onAppear {
            if selectedRunConfigurationID == nil {
                selectedRunConfigurationID = focusedTerminalConfiguration?.id
            }
            loadRunTileOrder()
        }
        .onChange(of: projectsModel.currentWorkspace.id) { _, _ in
            loadRunTileOrder()
            draggingRunConfigurationID = nil
            runTileDropTargetID = nil
            revalidateGridFullscreenCard()
        }
        .onChange(of: workspaceRunConfigurationIDs) { _, ids in
            let existing = Set(ids)
            let pruned = RunTileOrder.pruning(runTileOrder, to: existing)
            if pruned != runTileOrder {
                runTileOrder = pruned
                persistRunTileOrder()
            }
        }
        .onChange(of: stageGridConfigurations.map(\.id)) { _, _ in
            revalidateGridFullscreenCard()
        }
        .onChange(of: projectsModel.document.runConfigurations.map(\.id)) { _, _ in
            revalidateGridFullscreenCard()
        }
        .onChange(of: terminalSearchQuery) { _, _ in
            performTerminalLogSearch(forward: false, resetIndex: true)
        }
        .onChange(of: terminalSearchCaseSensitive) { _, _ in
            performTerminalLogSearch(forward: false, resetIndex: true)
        }
        .onChange(of: terminalSearchRegex) { _, _ in
            performTerminalLogSearch(forward: false, resetIndex: true)
        }
        .onChange(of: terminalSearchWholeWord) { _, _ in
            performTerminalLogSearch(forward: false, resetIndex: true)
        }
        .onChange(of: fullscreenRunConfigurationID) { _, newValue in
            if terminalStageLayout == .grid {
                clearOwnerSearchHighlightsIfNeeded(excluding: newValue)
                if newValue == nil {
                    closeTerminalLogSearch()
                }
            }
        }
        .onChange(of: terminalStageLayout) { _, newLayout in
            fullscreenRunConfigurationID = nil
            if newLayout == .grid {
                clearTerminalLogSearchState()
            } else if isTerminalSearchVisible {
                if let active = activeStageConfiguration,
                   runCoordinator.session(for: active.id)?.hasTerminal == true {
                    clearOwnerSearchHighlightsIfNeeded(excluding: active.id)
                    performTerminalLogSearch(forward: false, resetIndex: true)
                } else {
                    closeTerminalLogSearch()
                }
            }
        }
        .onChange(of: activeSplitSlot) { _, _ in
            guard terminalStageLayout == .split else { return }
            let nextID = activeStageConfiguration?.id
            clearOwnerSearchHighlightsIfNeeded(excluding: nextID)
            if isTerminalSearchVisible {
                if let nextID, runCoordinator.session(for: nextID)?.hasTerminal == true {
                    performTerminalLogSearch(forward: false, resetIndex: true)
                } else {
                    closeTerminalLogSearch()
                }
            }
        }
    }

    // MARK: - 终端内日志搜索逻辑（SwiftTerm 1.11.2 公开 API）

    private func clearTerminalSearchHighlights(for configurationID: String?) {
        guard let configurationID,
              let terminal = runCoordinator.session(for: configurationID)?.terminalView as? AdaptiveProjectRunTerminalView else {
            return
        }
        terminal.clearLogSearch()
    }

    private func clearOwnerSearchHighlightsIfNeeded(excluding keepID: String? = nil) {
        guard let ownerID = terminalSearchOwnerConfigurationID, ownerID != keepID else { return }
        clearTerminalSearchHighlights(for: ownerID)
        terminalSearchOwnerConfigurationID = nil
    }

    private func revalidateGridFullscreenCard() {
        let validated = TerminalGridFullscreenPolicy.validatedFullscreenID(
            fullscreenRunConfigurationID,
            layout: terminalStageLayout,
            gridConfigurationIDs: stageGridConfigurations.map(\.id),
            allConfigurationIDs: Set(projectsModel.document.runConfigurations.map(\.id))
        )
        if validated != fullscreenRunConfigurationID {
            fullscreenRunConfigurationID = validated
            if validated == nil, terminalStageLayout == .grid {
                closeTerminalLogSearch()
            }
        }
    }

    func openTerminalLogSearch() {
        guard let config = activeStageConfiguration,
              let hasTerminal = runCoordinator.session(for: config.id)?.hasTerminal,
              TerminalStageSearchPolicy.canSearchTerminalLogs(
                  layout: terminalStageLayout,
                  fullscreenConfigurationID: fullscreenRunConfigurationID,
                  hasTerminal: hasTerminal
              ) else { return }
        clearOwnerSearchHighlightsIfNeeded(excluding: config.id)
        terminalSearchOwnerConfigurationID = config.id
        isTerminalSearchVisible = true
        if !terminalSearchQuery.isEmpty {
            performTerminalLogSearch(forward: false, resetIndex: true)
        }
        DispatchQueue.main.async {
            terminalSearchIsFocused = true
        }
    }

    func closeTerminalLogSearch() {
        let ownerID = terminalSearchOwnerConfigurationID
        clearTerminalSearchHighlights(for: ownerID)
        if let activeID = activeStageConfiguration?.id, activeID != ownerID {
            clearTerminalSearchHighlights(for: activeID)
        }
        terminalSearchOwnerConfigurationID = nil
        isTerminalSearchVisible = false
        terminalSearchIsFocused = false
        terminalSearchHasInvalidRegex = false
        terminalSearchCurrentIndex = 0
        terminalSearchTotalMatches = 0
    }

    func clearTerminalLogSearchState() {
        if isTerminalSearchVisible || terminalSearchOwnerConfigurationID != nil {
            closeTerminalLogSearch()
        } else {
            terminalSearchHasInvalidRegex = false
            terminalSearchCurrentIndex = 0
            terminalSearchTotalMatches = 0
        }
    }

    func performTerminalLogSearch(forward: Bool, resetIndex: Bool = false) {
        guard let config = activeStageConfiguration,
              let session = runCoordinator.session(for: config.id),
              TerminalStageSearchPolicy.canSearchTerminalLogs(
                  layout: terminalStageLayout,
                  fullscreenConfigurationID: fullscreenRunConfigurationID,
                  hasTerminal: session.hasTerminal
              ),
              let terminal = session.terminalView as? AdaptiveProjectRunTerminalView else {
            clearOwnerSearchHighlightsIfNeeded()
            terminalSearchHasInvalidRegex = false
            terminalSearchTotalMatches = 0
            terminalSearchCurrentIndex = 0
            return
        }
        clearOwnerSearchHighlightsIfNeeded(excluding: config.id)
        terminalSearchOwnerConfigurationID = config.id
        let query = terminalSearchQuery
        guard !query.isEmpty else {
            terminal.clearLogSearch()
            terminalSearchHasInvalidRegex = false
            terminalSearchTotalMatches = 0
            terminalSearchCurrentIndex = 0
            return
        }
        let bufferText = terminal.copyableBufferText()
        let evaluation = TerminalBufferSearchHelper.evaluateMatches(
            in: bufferText,
            query: query,
            caseSensitive: terminalSearchCaseSensitive,
            regex: terminalSearchRegex,
            wholeWord: terminalSearchWholeWord
        )
        terminalSearchHasInvalidRegex = evaluation.hasInvalidRegex
        if evaluation.hasInvalidRegex {
            terminal.clearLogSearch()
            terminalSearchTotalMatches = 0
            terminalSearchCurrentIndex = 0
            return
        }
        let total = evaluation.count
        terminalSearchTotalMatches = total
        if resetIndex {
            terminal.clearLogSearch()
        }
        let found = forward
            ? terminal.searchNext(
                query,
                caseSensitive: terminalSearchCaseSensitive,
                regex: terminalSearchRegex,
                wholeWord: terminalSearchWholeWord
            )
            : terminal.searchPrevious(
                query,
                caseSensitive: terminalSearchCaseSensitive,
                regex: terminalSearchRegex,
                wholeWord: terminalSearchWholeWord
            )
        if found && total > 0 {
            terminalSearchCurrentIndex = resetIndex
                ? TerminalBufferSearchHelper.initialIndex(total: total, newestFirst: !forward)
                : TerminalBufferSearchHelper.stepIndex(
                    current: terminalSearchCurrentIndex,
                    total: total,
                    forward: forward
                )
        } else if found {
            terminalSearchTotalMatches = max(total, 1)
            terminalSearchCurrentIndex = 1
        } else {
            terminalSearchCurrentIndex = 0
        }
    }

    // MARK: - 模式 1：单屏专注终端态

    @ViewBuilder
    private var terminalStageSingleContent: some View {
        if let configuration = focusedTerminalConfiguration {
            VStack(spacing: 0) {
                terminalStageSingleHeader(configuration)
                Divider().opacity(0.4)
                terminalStageActiveDeletionBanner

                // HStack 稳定包裹终端画布与右侧条件 Inspector 抽屉，展开/收起绝不卸载重建终端
                HStack(spacing: 0) {
                    ZStack(alignment: .topTrailing) {
                        VStack(spacing: 0) {
                            if let failure = runCoordinator.session(for: configuration.id)?.failureMessage {
                                terminalFailureInlineBanner(configuration: configuration, message: failure)
                            }
                            terminalStageCanvas(configuration, autoFocus: !isAnyTextInputFocused)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .background(AppTheme.terminalCanvas)
                        .environment(\.colorScheme, resolvedTerminalColorScheme)

                        if isTerminalSearchVisible {
                            floatingTerminalSearchBar
                                .padding(.top, 10)
                                .padding(.trailing, 18)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if isTerminalInspectorVisible {
                        terminalInspectorDrawer(
                            configuration,
                            showsMoreMenu: TerminalInspectorPolicy.showsMoreMenu(for: .single)
                        )
                    }
                }

                Divider().opacity(0.4)
                terminalStageSessionStrip(focusedConfiguration: configuration)
                    .environment(\.colorScheme, resolvedTerminalColorScheme)
            }
        } else {
            terminalStageEmptyWorkspaceView(showsHeader: true)
        }
    }

    private func terminalStageSingleHeader(_ configuration: ProjectRunConfiguration) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let hasOutput = session?.hasTerminal == true
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let canStart = state.canStart && configuration.isEnabled && !projectUnavailable
        let canStop = state.isLive && session?.isClosing != true
        let canRestart = configuration.isEnabled && state.canRestart && session?.isClosing != true && !projectUnavailable
        let ports = runListeningPorts(configuration)
        let workspaceName = projectsModel.document.workspaces.first(where: { $0.id == configuration.workspaceID })?.name

        return HStack(spacing: 8) {
            if columnVisibility == .detailOnly {
                sidebarExpandTopBarButton
            }

            runConfigurationLogo(configuration, size: 24)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 7) {
                    Text(configuration.name)
                        .font(.system(size: 13.5, weight: .bold))
                        .lineLimit(1)
                    projectRunStatusBadge(state, isEnabled: configuration.isEnabled)
                    stageWebOrPortBadge(configuration: configuration, ports: ports)
                }
                if let workspaceName {
                    let projectPart = project.map { " / \($0.title)" } ?? (configuration.projectID == nil ? " · 独立运行" : " · \(configuration.missingProjectTitle)")
                    Text("\(workspaceName)\(projectPart)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                stagePrimaryRunButton(
                    configuration: configuration,
                    project: project,
                    state: state,
                    canStart: canStart,
                    canStop: canStop
                )

                stageHeaderIconButton(
                    systemImage: "arrow.clockwise",
                    help: "重启运行配置",
                    accessibilityLabel: "重启 \(configuration.name)",
                    disabled: !canRestart
                ) {
                    runCoordinator.restart(configuration, project: project)
                }

                Divider().frame(height: 16).opacity(0.5)

                // 终端内搜日志 (⌘F)
                stageHeaderTogglePill(
                    title: "搜日志",
                    systemImage: "magnifyingglass",
                    isActive: isTerminalSearchVisible,
                    tint: AppTheme.accent,
                    disabled: !hasOutput
                ) {
                    if isTerminalSearchVisible {
                        closeTerminalLogSearch()
                    } else {
                        openTerminalLogSearch()
                    }
                }
                .help("在终端缓冲区搜索日志 (⌘F)")

                // 自动滚动 / 暂停跟随锁
                stageAutoScrollButton(session: session, hasOutput: hasOutput)

                // 🔑 账号速查 Popover
                stageAccountQuickButton(forWorkspaceID: configuration.workspaceID)

                // 低频终端维护动作（复制输出 / 清空 ⌘K / 关闭终端）与配置操作统一收进 ⋯（DEC-011: A）
                stageMoreActionsMenu(configuration, includeTerminalActions: true)

                stageInspectorToggleButton

                Divider().frame(height: 16).opacity(0.5)

                terminalStageLayoutPicker
            }
            .blocksWindowFillDoubleClick()
        }
        .padding(.leading, topBarLeadingPadding(base: 14))
        .padding(.trailing, 14)
        .frame(height: 46)
        .background(AppTheme.toolbar)
    }

    // MARK: - 模式 2：双屏并排终端态（Split）

    @ViewBuilder
    private var terminalStageSplitContent: some View {
        let assignment = currentSplitAssignment
        if let primary = configurationByID(assignment.primaryID) {
            let secondary = configurationByID(assignment.secondaryID)
            let inspectorTarget = activeStageConfiguration ?? primary

            VStack(spacing: 0) {
                terminalStageSplitHeader(assignment: assignment, primary: primary, secondary: secondary)
                Divider().opacity(0.4)
                terminalStageActiveDeletionBanner

                HStack(spacing: 0) {
                    if let fullscreenID = fullscreenRunConfigurationID,
                       let zoomed = configurationByID(fullscreenID),
                       fullscreenID == primary.id || fullscreenID == secondary?.id {
                        splitPaneCard(
                            configuration: zoomed,
                            slot: fullscreenID == secondary?.id ? .secondary : .primary,
                            isFocusedPane: true,
                            isZoomed: true,
                            assignment: assignment
                        )
                        .onExitCommand { fullscreenRunConfigurationID = nil }
                    } else if let secondary {
                        GeometryReader { geometry in
                            let dividerWidth: CGFloat = 6
                            let usableWidth = max(geometry.size.width - dividerWidth, 0)
                            let ratio = TerminalSplitRatio.clamped(terminalSplitPrimaryRatio)
                            let primaryWidth = usableWidth * ratio
                            let secondaryWidth = max(0, usableWidth - primaryWidth)

                            HStack(spacing: 0) {
                                splitPaneCard(
                                    configuration: primary,
                                    slot: .primary,
                                    isFocusedPane: activeSplitSlot == .primary,
                                    isZoomed: false,
                                    assignment: assignment
                                )
                                .frame(width: primaryWidth)
                                .frame(maxHeight: .infinity)

                                terminalSplitHandle(usableWidth: usableWidth)
                                    .frame(width: dividerWidth)
                                    .frame(maxHeight: .infinity)

                                splitPaneCard(
                                    configuration: secondary,
                                    slot: .secondary,
                                    isFocusedPane: activeSplitSlot == .secondary,
                                    isZoomed: false,
                                    assignment: assignment
                                )
                                .frame(width: secondaryWidth)
                                .frame(maxHeight: .infinity)
                            }
                        }
                        .background(AppTheme.terminalCanvas)
                        .environment(\.colorScheme, resolvedTerminalColorScheme)
                    } else {
                        // 仅存在 1 个配置时优雅展示单屏并提示新建
                        VStack(spacing: 0) {
                            HStack(spacing: 8) {
                                Image(systemName: "rectangle.split.2x1")
                                    .foregroundStyle(AppTheme.accent)
                                Text("当前仅有 1 个运行配置，再新建一个配置即可开启左右双屏并排查看。")
                                    .font(.caption)
                                    .foregroundStyle(.primary.opacity(0.75))
                                Spacer()
                                Button("新建配置", action: beginCreatingRunConfiguration)
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(projectsModel.mutationsArePaused)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(AppTheme.terminalHeader)
                            .environment(\.colorScheme, resolvedTerminalColorScheme)

                            splitPaneCard(
                                configuration: primary,
                                slot: .primary,
                                isFocusedPane: true,
                                isZoomed: false,
                                assignment: assignment
                            )
                        }
                    }

                    if isTerminalInspectorVisible {
                        terminalInspectorDrawer(
                            inspectorTarget,
                            showsMoreMenu: TerminalInspectorPolicy.showsMoreMenu(for: .split)
                        )
                    }
                }

                Divider().opacity(0.4)
                terminalStageSessionStrip(focusedConfiguration: inspectorTarget)
                    .environment(\.colorScheme, resolvedTerminalColorScheme)
            }
        } else {
            terminalStageEmptyWorkspaceView(showsHeader: true)
        }
    }

    private func terminalStageSplitHeader(
        assignment: TerminalSplitAssignment,
        primary: ProjectRunConfiguration,
        secondary: ProjectRunConfiguration?
    ) -> some View {
        let activeConfig = activeStageConfiguration ?? primary
        return HStack(spacing: 8) {
            if columnVisibility == .detailOnly {
                sidebarExpandTopBarButton
            }
            Text("双屏终端")
                .font(.system(size: 13.5, weight: .bold))
            Text("\(primary.name)\(secondary.map { "  |  \($0.name)" } ?? "")")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if secondary != nil {
                    Button {
                        clearTerminalLogSearchState()
                        let swapped = TerminalStageSlots.swapSplit(assignment)
                        selectedRunConfigurationID = swapped.primaryID
                        secondarySplitConfigurationID = swapped.secondaryID
                        fullscreenRunConfigurationID = nil
                    } label: {
                        Label("左右互换", systemImage: "arrow.left.arrow.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 9)
                            .frame(height: 27)
                            .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
                    }
                    .buttonStyle(.plain)
                    .help("原子互换左右两个终端窗格")
                }

                stageAccountQuickButton(forWorkspaceID: activeConfig.workspaceID)
                stageInspectorToggleButton
                Divider().frame(height: 16).opacity(0.5)
                terminalStageLayoutPicker
            }
            .blocksWindowFillDoubleClick()
        }
        .padding(.leading, topBarLeadingPadding(base: 14))
        .padding(.trailing, 14)
        .frame(height: 46)
        .background(AppTheme.toolbar)
    }

    private func splitPaneCard(
        configuration: ProjectRunConfiguration,
        slot: TerminalSplitSlot,
        isFocusedPane: Bool,
        isZoomed: Bool,
        assignment: TerminalSplitAssignment
    ) -> some View {
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let hasFailure = session?.failureMessage != nil
        let hasOutput = session?.hasTerminal == true
        let project = configuration.associatedProject(in: projectsModel.records)
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let canStart = state.canStart && configuration.isEnabled && !projectUnavailable
        let canStop = state.isLive && session?.isClosing != true
        let canRestart = state.canRestart && configuration.isEnabled && !projectUnavailable && session?.isClosing != true
        let ports = runListeningPorts(configuration)
        let terminal = session?.terminalView as? AdaptiveProjectRunTerminalView

        return VStack(spacing: 0) {
            HStack(spacing: 7) {
                runConfigurationLogo(configuration, size: 18)
                Menu {
                    ForEach(runCoordinator.runConfigurations()) { candidate in
                        Button {
                            clearTerminalLogSearchState()
                            let updated = TerminalStageSlots.assignSplitSlot(
                                slot,
                                configurationID: candidate.id,
                                current: assignment
                            )
                            selectedRunConfigurationID = updated.primaryID
                            secondarySplitConfigurationID = updated.secondaryID
                            activeSplitSlot = slot
                            fullscreenRunConfigurationID = nil
                        } label: {
                            if candidate.id == configuration.id {
                                Label(candidate.name, systemImage: "checkmark")
                            } else {
                                Text(candidate.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(configuration.name)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.primary.opacity(0.55))
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Circle()
                    .fill(hasFailure ? AppTheme.statusError : overviewRunColor(state))
                    .frame(width: 6.5, height: 6.5)

                if let firstPort = ports.first {
                    Text(formattedPort(firstPort))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AppTheme.accent)
                }

                Spacer(minLength: 4)

                if configuration.webURL?.isEmpty == false {
                    stageTerminalIconButton("globe", tint: AppTheme.accent, disabled: !runCoordinator.canOpenWebPage(for: configuration), help: "打开网页") {
                        _ = runCoordinator.openWebPage(for: configuration)
                    }
                }

                stageTerminalIconButton(
                    session?.isAutoScrollLocked == true ? "arrow.down.to.line" : "arrow.down",
                    tint: session?.isAutoScrollLocked == true ? AppTheme.statusWarning : AppTheme.statusRunning,
                    disabled: !hasOutput,
                    help: session?.isAutoScrollLocked == true ? "已暂停自动跟随，点击滚到底部恢复" : "正在自动跟随最新输出，点击暂停锁定"
                ) {
                    session?.setAutoScrollLocked(!(session?.isAutoScrollLocked ?? false))
                }

                stageTerminalIconButton("magnifyingglass", tint: (isFocusedPane && isTerminalSearchVisible) ? AppTheme.accent : .primary.opacity(0.75), disabled: !hasOutput, help: "搜索日志 (⌘F)") {
                    activeSplitSlot = slot
                    if isFocusedPane && isTerminalSearchVisible {
                        closeTerminalLogSearch()
                    } else {
                        openTerminalLogSearch()
                    }
                }

                if state.isLive {
                    stageTerminalIconButton(state.stopActionSymbol, tint: AppTheme.statusError, disabled: !canStop, help: state == .ready ? "关闭终端" : "停止运行") {
                        runCoordinator.stopOrCloseTerminal(configurationID: configuration.id)
                    }
                } else {
                    stageTerminalIconButton("play.fill", tint: AppTheme.statusRunning, disabled: !canStart, help: "启动运行") {
                        run(configuration, project: project)
                    }
                }

                stageTerminalIconButton("arrow.clockwise", tint: .primary.opacity(0.78), disabled: !canRestart, help: "重启") {
                    runCoordinator.restart(configuration, project: project)
                }

                stageTerminalIconButton("doc.on.doc", tint: .primary.opacity(0.75), disabled: !hasOutput || terminal == nil, help: "复制终端输出") {
                    copyTerminalOutput(terminal)
                }

                stageTerminalIconButton(
                    isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    tint: .primary.opacity(0.78),
                    disabled: false,
                    help: isZoomed ? "还原双屏" : "放大此终端"
                ) {
                    activeSplitSlot = slot
                    fullscreenRunConfigurationID = isZoomed ? nil : configuration.id
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(hasFailure ? AppTheme.terminalErrorHeader : AppTheme.terminalHeader)
            .overlay(alignment: .top) {
                if isFocusedPane {
                    Rectangle().fill(AppTheme.accent).frame(height: 2)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                activeSplitSlot = slot
            }

            Divider().opacity(0.45)

            ZStack(alignment: .topTrailing) {
                VStack(spacing: 0) {
                    if let failure = session?.failureMessage {
                        terminalFailureInlineBanner(configuration: configuration, message: failure)
                    }
                    terminalStageCanvas(configuration, autoFocus: isFocusedPane && !isAnyTextInputFocused)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if isFocusedPane && isTerminalSearchVisible {
                    floatingTerminalSearchBar
                        .padding(.top, 10)
                        .padding(.trailing, 18)
                }
            }
            .simultaneousGesture(
                TapGesture().onEnded {
                    if activeSplitSlot != slot {
                        activeSplitSlot = slot
                    }
                }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.terminalCanvas)
        .environment(\.colorScheme, resolvedTerminalColorScheme)
    }

    // MARK: - 模式 3：主从导播台视图（Director，对齐 t3-master-stack.png）

    @ViewBuilder
    private var terminalStageDirectorContent: some View {
        let assignment = currentDirectorAssignment
        if let master = configurationByID(assignment.masterID) {
            let stackConfigs = assignment.stackIDs.compactMap { configurationByID($0) }

            VStack(spacing: 0) {
                terminalStageDirectorHeader(master: master, stackCount: stackConfigs.count)
                Divider().opacity(0.4)
                terminalStageActiveDeletionBanner

                HStack(spacing: 0) {
                    GeometryReader { geometry in
                        let hasStack = !stackConfigs.isEmpty
                        let stackWidth = hasStack ? min(max(geometry.size.width * 0.37, 300), 468) : 0
                        HStack(spacing: hasStack ? 10 : 0) {
                            directorMasterPane(master)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            if hasStack {
                                VStack(spacing: 10) {
                                    ForEach(Array(stackConfigs.enumerated()), id: \.element.id) { index, stackConfig in
                                        directorStackCard(stackConfig, stackIndex: index, assignment: assignment)
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    }
                                }
                                .frame(width: stackWidth)
                                .frame(maxHeight: .infinity)
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.canvas)

                    if isTerminalInspectorVisible {
                        terminalInspectorDrawer(
                            master,
                            showsMoreMenu: TerminalInspectorPolicy.showsMoreMenu(for: .director)
                        )
                    }
                }

                Divider().opacity(0.4)
                terminalStageSessionStrip(focusedConfiguration: master)
                    .environment(\.colorScheme, resolvedTerminalColorScheme)
            }
        } else {
            terminalStageEmptyWorkspaceView(showsHeader: true)
        }
    }

    private func terminalStageDirectorHeader(master: ProjectRunConfiguration, stackCount: Int) -> some View {
        let activeItems = crossWorkspaceActiveSessionItems
        let runningCount = activeItems.count { $0.session.state == .running }
        let failedCount = activeItems.count(where: \.hasFailure)

        return HStack(spacing: 8) {
            if columnVisibility == .detailOnly {
                sidebarExpandTopBarButton
            }
            Text("终端导播台")
                .font(.system(size: 13.5, weight: .bold))
            if runningCount > 0 {
                stageCountBadge("\(runningCount) 运行中", color: AppTheme.statusRunning)
            }
            if failedCount > 0 {
                stageCountBadge("\(failedCount) 异常", color: AppTheme.statusError)
            }
            if stackCount == 0 {
                Text("仅 1 个服务 · 完整主屏展示")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                stageAccountQuickButton(forWorkspaceID: master.workspaceID)
                stageInspectorToggleButton
                Divider().frame(height: 16).opacity(0.5)
                terminalStageLayoutPicker
            }
            .blocksWindowFillDoubleClick()
        }
        .padding(.leading, topBarLeadingPadding(base: 14))
        .padding(.trailing, 14)
        .frame(height: 46)
        .background(AppTheme.toolbar)
    }

    private func directorMasterPane(_ configuration: ProjectRunConfiguration) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let terminal = session?.terminalView as? AdaptiveProjectRunTerminalView
        let hasOutput = session?.hasTerminal == true
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let canStart = state.canStart && configuration.isEnabled && !projectUnavailable
        let canStop = state.isLive && session?.isClosing != true
        let canRestart = state.canRestart && configuration.isEnabled && !projectUnavailable && session?.isClosing != true
        let ports = runListeningPorts(configuration)

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                runConfigurationLogo(configuration, size: 22)
                Text(configuration.name)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                projectRunStatusBadge(state, isEnabled: configuration.isEnabled)
                stageWebOrPortBadge(configuration: configuration, ports: ports)

                Spacer(minLength: 6)

                stagePrimaryRunButton(
                    configuration: configuration,
                    project: project,
                    state: state,
                    canStart: canStart,
                    canStop: canStop
                )

                stageTerminalIconButton("arrow.clockwise", tint: .primary.opacity(0.8), disabled: !canRestart, help: "重启") {
                    runCoordinator.restart(configuration, project: project)
                }

                stageAutoScrollButton(session: session, hasOutput: hasOutput)

                stageHeaderTogglePill(
                    title: "搜日志",
                    systemImage: "magnifyingglass",
                    isActive: isTerminalSearchVisible,
                    tint: AppTheme.accent,
                    disabled: !hasOutput
                ) {
                    if isTerminalSearchVisible {
                        closeTerminalLogSearch()
                    } else {
                        openTerminalLogSearch()
                    }
                }

                stageTerminalIconButton("doc.on.doc", tint: .primary.opacity(0.78), disabled: !hasOutput || terminal == nil, help: "复制输出") {
                    copyTerminalOutput(terminal)
                }
                stageTerminalIconButton("trash", tint: .primary.opacity(0.78), disabled: !hasOutput, help: "清空终端") {
                    runCoordinator.clearTerminal(configurationID: configuration.id)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(AppTheme.terminalHeader)

            Divider().opacity(0.45)

            ZStack(alignment: .topTrailing) {
                VStack(spacing: 0) {
                    if let failure = session?.failureMessage {
                        terminalFailureInlineBanner(configuration: configuration, message: failure)
                    }
                    terminalStageCanvas(configuration, autoFocus: !isAnyTextInputFocused)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if isTerminalSearchVisible {
                    floatingTerminalSearchBar
                        .padding(.top, 10)
                        .padding(.trailing, 18)
                }
            }
        }
        .background(AppTheme.terminalCanvas)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(AppTheme.terminalBorder)
        }
        .environment(\.colorScheme, resolvedTerminalColorScheme)
    }

    private func directorStackCard(
        _ configuration: ProjectRunConfiguration,
        stackIndex: Int,
        assignment: TerminalDirectorAssignment
    ) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let hasFailure = session?.failureMessage != nil
        let hasOutput = session?.hasTerminal == true
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let canStart = state.canStart && configuration.isEnabled && !projectUnavailable
        let canStop = state.isLive && session?.isClosing != true
        let canRestart = state.canRestart && configuration.isEnabled && !projectUnavailable && session?.isClosing != true
        let ports = runListeningPorts(configuration)

        return VStack(spacing: 0) {
            HStack(spacing: 7) {
                runConfigurationLogo(configuration, size: 18)
                Menu {
                    ForEach(runCoordinator.runConfigurations()) { candidate in
                        Button {
                            clearTerminalLogSearchState()
                            let updated = TerminalStageSlots.assignDirectorStackSlot(
                                at: stackIndex,
                                configurationID: candidate.id,
                                current: assignment
                            )
                            selectedRunConfigurationID = updated.masterID
                            directorStackOrder = updated.stackIDs
                        } label: {
                            if candidate.id == configuration.id {
                                Label(candidate.name, systemImage: "checkmark")
                            } else {
                                Text(candidate.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(configuration.name)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(hasFailure ? AppTheme.terminalErrorText : .primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.primary.opacity(0.55))
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .blocksWindowFillDoubleClick()
                .help("切换此副屏槽位展示的服务终端")

                if hasFailure {
                    Text(session?.lastExitCode.map { "异常 exit \($0)" } ?? "异常")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(AppTheme.statusError)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.statusError.opacity(0.24), in: Capsule())
                } else {
                    Circle()
                        .fill(configuration.isEnabled ? overviewRunColor(state) : .secondary)
                        .frame(width: 6, height: 6)
                    if let firstPort = ports.first {
                        Text(formattedPort(firstPort))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(AppTheme.accent)
                    } else if state == .ready {
                        Text("终端就绪")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(AppTheme.statusReady)
                    }
                }

                Spacer(minLength: 4)

                // 核心导播动作：一键原子「⇄ 推入主屏」
                Button {
                    clearTerminalLogSearchState()
                    let promoted = TerminalStageSlots.promoteToMaster(configuration.id, current: assignment)
                    selectedRunConfigurationID = promoted.masterID
                    directorStackOrder = promoted.stackIDs
                } label: {
                    Label("推入主屏", systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(hasFailure ? AppTheme.terminalErrorText : AppTheme.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(
                            (hasFailure ? AppTheme.statusError : AppTheme.accent).opacity(0.18),
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke((hasFailure ? AppTheme.statusError : AppTheme.accent).opacity(0.34))
                        )
                }
                .buttonStyle(.plain)
                .help("将 \(configuration.name) 与主屏终端互换")

                if state.isLive {
                    stageTerminalIconButton(state.stopActionSymbol, tint: AppTheme.statusError, disabled: !canStop, help: state == .ready ? "关闭终端" : "停止运行") {
                        runCoordinator.stopOrCloseTerminal(configurationID: configuration.id)
                    }
                } else {
                    stageTerminalIconButton("play.fill", tint: AppTheme.statusRunning, disabled: !canStart, help: "启动运行") {
                        run(configuration, project: project)
                    }
                }

                if hasFailure || state.isLive {
                    stageTerminalIconButton("arrow.clockwise", tint: hasFailure ? AppTheme.statusRunning : .primary.opacity(0.75), disabled: !canRestart, help: "重启") {
                        runCoordinator.restart(configuration, project: project)
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(hasFailure ? AppTheme.terminalErrorHeader : AppTheme.terminalHeader)
            .contextMenu { runConfigurationMenu(configuration) }

            Divider().opacity(0.45)

            // 副屏固定 autoFocus: false，仅余光监控与按需点击交互
            runTileCardTerminal(
                configuration,
                session: session,
                hasOutput: hasOutput,
                autoFocus: false
            )
        }
        .background(AppTheme.terminalCardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    hasFailure ? AppTheme.statusError.opacity(0.75) : AppTheme.terminalBorder,
                    lineWidth: hasFailure ? 1.5 : 1
                )
        }
        .environment(\.colorScheme, resolvedTerminalColorScheme)
    }

    // MARK: - 模式 4：网格巡检终端态（Grid）

    private var terminalStageGridContent: some View {
        let gridConfigs = stageGridConfigurations
        let runningCount = gridConfigs.count { runCoordinator.session(for: $0.id)?.state == .running }
        let readyCount = gridConfigs.count { runCoordinator.session(for: $0.id)?.state == .ready }
        let failedCount = gridConfigs.count { runCoordinator.session(for: $0.id)?.failureMessage != nil }

        return VStack(spacing: 0) {
            terminalStageGridHeader(
                configurations: gridConfigs,
                runningCount: runningCount,
                readyCount: readyCount,
                failedCount: failedCount
            )
            Divider().opacity(0.4)
            terminalStageActiveDeletionBanner

            if let fullscreenConfig = fullscreenStageGridConfiguration(in: gridConfigs) {
                stageGridFullscreenCard(fullscreenConfig)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.canvas)
            } else if gridConfigs.isEmpty {
                if terminalGridScope == .crossWorkspaceActive {
                    let workspaceTotal = WorkspaceTreeProjection.currentWorkspaceConfigurationCount(
                        in: runCoordinator.runConfigurations(),
                        workspaceID: projectsModel.currentWorkspace.id
                    )
                    ContentUnavailableView {
                        Label("当前没有活跃终端", systemImage: "square.grid.2x2")
                    } description: {
                        Text("启动任意工作区的运行配置后，会在这里跨工作区同屏巡检；也可切换查看当前工作区的全部配置。")
                    } actions: {
                        if workspaceTotal > 0 {
                            Button("查看当前工作区全部 (\(workspaceTotal))") {
                                setTerminalGridScope(.currentWorkspaceAll)
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button("新建运行配置", action: beginCreatingRunConfiguration)
                                .buttonStyle(.borderedProminent)
                                .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.canvas)
                } else {
                    terminalStageEmptyWorkspaceView(showsHeader: false)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: tiledColumns, alignment: .leading, spacing: 10) {
                        ForEach(gridConfigs) { configuration in
                            stageGridCard(configuration)
                        }
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.canvas)
            }

            Divider().opacity(0.4)
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Circle().fill(AppTheme.statusRunning).frame(width: 6, height: 6)
                    Text(
                        terminalGridScope == .crossWorkspaceActive
                            ? "共 \(gridConfigs.count) 个跨工作区活跃终端"
                            : "共 \(gridConfigs.count) 个终端卡片"
                    )
                    .foregroundStyle(.primary.opacity(0.78))
                }
                Text(
                    terminalGridScope == .crossWorkspaceActive
                        ? "点击卡片右上放大按钮可原地全屏并按 ⌘F 搜日志"
                        : "点击卡片右上放大按钮可原地全屏并按 ⌘F 搜日志，拖动卡片头可调整顺序"
                )
                .foregroundStyle(.secondary)
                Spacer(minLength: 4)
            }
            .font(.system(size: 11, design: .monospaced))
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(AppTheme.terminalFooter)
            .environment(\.colorScheme, resolvedTerminalColorScheme)
        }
    }

    private func terminalStageGridHeader(
        configurations _: [ProjectRunConfiguration],
        runningCount: Int,
        readyCount: Int,
        failedCount: Int
    ) -> some View {
        HStack(spacing: 8) {
            if columnVisibility == .detailOnly {
                sidebarExpandTopBarButton
            }

            Text(
                terminalGridScope == .crossWorkspaceActive
                    ? "跨工作区活跃终端"
                    : "\(projectsModel.currentWorkspace.name) · 全部终端"
            )
            .font(.system(size: 13.5, weight: .bold))
            .lineLimit(1)

            if runningCount > 0 {
                stageCountBadge("\(runningCount) 运行中", color: AppTheme.statusRunning)
            }
            if readyCount > 0 {
                stageCountBadge("\(readyCount) 就绪", color: AppTheme.statusReady)
            }
            if failedCount > 0 {
                stageCountBadge("\(failedCount) 异常", color: AppTheme.statusError)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                terminalGridScopePicker

                runTiledColumnStepper

                stageAccountQuickButton(forWorkspaceID: projectsModel.currentWorkspace.id)

                terminalStageLayoutPicker
            }
            .blocksWindowFillDoubleClick()
        }
        .padding(.leading, topBarLeadingPadding(base: 14))
        .padding(.trailing, 14)
        .frame(height: 46)
        .background(AppTheme.toolbar)
    }

    private var terminalGridScopePicker: some View {
        HStack(spacing: 2) {
            ForEach(TerminalGridScope.allCases, id: \.self) { scope in
                let isSelected = terminalGridScope == scope
                Button {
                    setTerminalGridScope(scope)
                } label: {
                    Text(scope.title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 23)
                        .background(
                            isSelected ? AppTheme.cardRaised : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(AppTheme.border))
        .fixedSize()
    }

    func setTerminalGridScope(_ scope: TerminalGridScope) {
        guard terminalGridScope != scope else { return }
        fullscreenRunConfigurationID = nil
        clearTerminalLogSearchState()
        terminalGridScope = scope
        scope.save()
    }

    private func fullscreenStageGridConfiguration(in configurations: [ProjectRunConfiguration]) -> ProjectRunConfiguration? {
        guard let id = fullscreenRunConfigurationID else { return nil }
        return configurations.first { $0.id == id }
    }

    private func stageGridCard(_ configuration: ProjectRunConfiguration) -> some View {
        GeometryReader { geometry in
            stageGridCardBody(configuration, cardWidth: geometry.size.width)
        }
        .frame(height: runTileCardHeight)
    }

    private func stageGridCardBody(_ configuration: ProjectRunConfiguration, cardWidth: CGFloat) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let hasFailure = session?.failureMessage != nil
        let hasOutput = session?.hasTerminal == true
        let isDropTarget = runTileDropTargetID == configuration.id && draggingRunConfigurationID != configuration.id

        return VStack(spacing: 0) {
            stageGridCardHeader(
                configuration,
                project: project,
                state: state,
                hasFailure: hasFailure,
                cardWidth: cardWidth,
                fullscreen: false
            )
            .contextMenu { runConfigurationMenu(configuration) }

            Divider().opacity(0.45)

            runTileCardTerminal(
                configuration,
                session: session,
                hasOutput: hasOutput,
                autoFocus: false
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: runTileCardHeight)
        .background(AppTheme.terminalCardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    hasFailure ? AppTheme.statusError.opacity(0.68) : AppTheme.terminalBorder,
                    lineWidth: hasFailure ? 1.5 : 1
                )
        }
        .overlay(alignment: runTileDropAfter ? .trailing : .leading) {
            if isDropTarget {
                Capsule()
                    .fill(AppTheme.accent)
                    .frame(width: 4)
                    .padding(.vertical, 10)
            }
        }
        .environment(\.colorScheme, resolvedTerminalColorScheme)
        .onDrop(
            of: [UTType.text],
            delegate: RunTileDropDelegate(
                targetID: configuration.id,
                cardWidth: cardWidth,
                draggingID: $draggingRunConfigurationID,
                dropTargetID: $runTileDropTargetID,
                dropAfter: $runTileDropAfter,
                move: { dragged, target, after in
                    moveTiledConfiguration(
                        dragged,
                        onto: target,
                        after: after,
                        in: stageGridConfigurations.map(\.id)
                    )
                }
            )
        )
    }

    private func stageGridFullscreenCard(_ configuration: ProjectRunConfiguration) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let hasFailure = session?.failureMessage != nil
        let hasOutput = session?.hasTerminal == true

        return VStack(spacing: 0) {
            stageGridCardHeader(
                configuration,
                project: project,
                state: state,
                hasFailure: hasFailure,
                cardWidth: .greatestFiniteMagnitude,
                fullscreen: true
            )
            Divider().opacity(0.45)
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 0) {
                    if let failure = session?.failureMessage {
                        terminalFailureInlineBanner(configuration: configuration, message: failure)
                    }
                    runTileCardTerminal(
                        configuration,
                        session: session,
                        hasOutput: hasOutput,
                        autoFocus: !isAnyTextInputFocused,
                        paddingStyle: .regular
                    )
                }
                if isTerminalSearchVisible {
                    floatingTerminalSearchBar
                        .padding(.top, 10)
                        .padding(.trailing, 18)
                }
            }
        }
        .background(AppTheme.terminalCardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(hasFailure ? AppTheme.statusError.opacity(0.65) : AppTheme.terminalBorder)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, resolvedTerminalColorScheme)
        .onExitCommand {
            if isTerminalSearchVisible {
                closeTerminalLogSearch()
            } else {
                fullscreenRunConfigurationID = nil
            }
        }
    }

    private func stageGridCardHeader(
        _ configuration: ProjectRunConfiguration,
        project: ProjectRecord?,
        state: ProjectRunSessionState,
        hasFailure: Bool,
        cardWidth: CGFloat,
        fullscreen: Bool
    ) -> some View {
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let session = runCoordinator.session(for: configuration.id)
        let hasOutput = session?.hasTerminal == true
        let isClosing = session?.isClosing == true
        let canStart = state.canStart && configuration.isEnabled && !projectUnavailable
        let canStop = state.isLive && !isClosing
        let canRestart = state.canRestart && configuration.isEnabled && !projectUnavailable && !isClosing
        let ports = runListeningPorts(configuration)
        let workspaceName = projectsModel.document.workspaces.first(where: { $0.id == configuration.workspaceID })?.name
        let showsWorkspaceTag = terminalGridScope == .crossWorkspaceActive
            && configuration.workspaceID != projectsModel.currentWorkspace.id

        return HStack(spacing: 7) {
            if !fullscreen && terminalGridScope == .currentWorkspaceAll {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 22)
                    .contentShape(Rectangle())
                    .help("拖动调整卡片顺序")
                    .onDrag {
                        draggingRunConfigurationID = configuration.id
                        return NSItemProvider(object: configuration.id as NSString)
                    } preview: {
                        runTileCardDragPreview(configuration)
                    }
            }
            runConfigurationLogo(configuration, size: 18)
            Text(configuration.name)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(hasFailure ? AppTheme.terminalErrorText : .primary)
                .lineLimit(1)

            if showsWorkspaceTag, let workspaceName {
                Text(workspaceName)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(AppTheme.terminalControlFill, in: RoundedRectangle(cornerRadius: 4))
                    .lineLimit(1)
            }

            if hasFailure {
                Text(session?.lastExitCode.map { "exit \($0)" } ?? "异常")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(AppTheme.statusError)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.statusError.opacity(0.22), in: Capsule())
            } else {
                Circle()
                    .fill(configuration.isEnabled ? overviewRunColor(state) : Color.secondary)
                    .frame(width: 6.5, height: 6.5)
                if let firstPort = ports.first {
                    Text(formattedPort(firstPort))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AppTheme.accent)
                } else if state == .ready {
                    Text("终端就绪")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(AppTheme.statusReady)
                }
            }

            Spacer(minLength: 4)

            if fullscreen {
                stageTerminalIconButton(
                    session?.isAutoScrollLocked == true ? "arrow.down.to.line" : "arrow.down",
                    tint: session?.isAutoScrollLocked == true ? AppTheme.statusWarning : AppTheme.statusRunning,
                    disabled: !hasOutput,
                    help: session?.isAutoScrollLocked == true ? "已暂停自动跟随，点击滚到底部恢复 (⌘↓)" : "正在自动跟随最新输出，点击暂停锁定"
                ) {
                    session?.setAutoScrollLocked(!(session?.isAutoScrollLocked ?? false))
                }
                stageTerminalIconButton(
                    "magnifyingglass",
                    tint: isTerminalSearchVisible ? AppTheme.accent : .primary.opacity(0.78),
                    disabled: !hasOutput,
                    help: "搜索终端日志 (⌘F)"
                ) {
                    if isTerminalSearchVisible {
                        closeTerminalLogSearch()
                    } else {
                        openTerminalLogSearch()
                    }
                }
            }

            if configuration.webURL?.isEmpty == false {
                stageTerminalIconButton("globe", tint: AppTheme.accent, disabled: !runCoordinator.canOpenWebPage(for: configuration), help: "打开网页") {
                    _ = runCoordinator.openWebPage(for: configuration)
                }
            }
            if state.isLive {
                stageTerminalIconButton(state.stopActionSymbol, tint: AppTheme.statusError, disabled: !canStop, help: state == .ready ? "关闭终端" : "停止运行") {
                    runCoordinator.stopOrCloseTerminal(configurationID: configuration.id)
                }
            } else {
                stageTerminalIconButton("play.fill", tint: AppTheme.statusRunning, disabled: !canStart, help: "启动运行") {
                    run(configuration, project: project)
                }
            }
            if cardWidth >= 320 || fullscreen {
                stageTerminalIconButton("arrow.clockwise", tint: .primary.opacity(0.78), disabled: !canRestart, help: "重启") {
                    runCoordinator.restart(configuration, project: project)
                }
            }
            stageTerminalIconButton(
                fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                tint: .primary.opacity(0.78),
                disabled: false,
                help: fullscreen ? "退出全屏" : "放大此终端"
            ) {
                toggleRunTileFullscreen(configuration)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(hasFailure ? AppTheme.terminalErrorHeader : AppTheme.terminalHeader)
    }

    // MARK: - 共享终端组件与控件

    private var floatingTerminalSearchBar: some View {
        TerminalLogSearchBar(
            query: $terminalSearchQuery,
            caseSensitive: $terminalSearchCaseSensitive,
            useRegex: $terminalSearchRegex,
            wholeWord: $terminalSearchWholeWord,
            hasInvalidRegex: terminalSearchHasInvalidRegex,
            currentMatch: terminalSearchCurrentIndex,
            totalMatches: terminalSearchTotalMatches,
            terminalColorScheme: resolvedTerminalColorScheme,
            isSearchFocused: $terminalSearchIsFocused,
            onSubmitNext: { performTerminalLogSearch(forward: true) },
            onPrevious: { performTerminalLogSearch(forward: false) },
            onNext: { performTerminalLogSearch(forward: true) },
            onClose: closeTerminalLogSearch
        )
    }

    /// 双屏模式左右可拖拽分隔条（DEC-012: A，双击还原 50/50）。
    private func terminalSplitHandle(usableWidth: CGFloat) -> some View {
        let isActive = isTerminalSplitDividerHovering || terminalSplitResizeStartRatio != nil
        return ZStack {
            AppTheme.terminalCanvas
            Rectangle()
                .fill(isActive ? AppTheme.accent.opacity(0.75) : AppTheme.accent.opacity(0.24))
                .frame(width: isActive ? 2.5 : 1)
                .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .blocksWindowFillDoubleClick()
        .onHover { hovering in
            guard hovering != isTerminalSplitDividerHovering else { return }
            isTerminalSplitDividerHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .onDisappear {
            if isTerminalSplitDividerHovering {
                isTerminalSplitDividerHovering = false
                NSCursor.pop()
            }
            terminalSplitResizeStartRatio = nil
        }
        .onTapGesture(count: 2) {
            terminalSplitPrimaryRatio = TerminalSplitRatio.defaultRatio
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    guard usableWidth > 1 else { return }
                    if terminalSplitResizeStartRatio == nil {
                        terminalSplitResizeStartRatio = TerminalSplitRatio.clamped(terminalSplitPrimaryRatio)
                    }
                    let startRatio = terminalSplitResizeStartRatio ?? TerminalSplitRatio.defaultRatio
                    let deltaRatio = value.translation.width / usableWidth
                    terminalSplitPrimaryRatio = TerminalSplitRatio.clamped(startRatio + deltaRatio)
                }
                .onEnded { _ in
                    terminalSplitResizeStartRatio = nil
                }
        )
        .help("左右拖动调整双屏宽度比例，双击还原 1:1")
        .accessibilityLabel("调整双屏左右终端宽度")
    }

    @ViewBuilder
    private func stageWebOrPortBadge(configuration: ProjectRunConfiguration, ports: [Int]) -> some View {
        if let webURL = configuration.webURL, !webURL.isEmpty {
            Button {
                _ = runCoordinator.openWebPage(for: configuration)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(ports.first.map(formattedPort) ?? "打开网页")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                }
                .foregroundStyle(AppTheme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(AppTheme.accent.opacity(0.11), in: Capsule())
            }
            .buttonStyle(.plain)
            .blocksWindowFillDoubleClick()
            .disabled(!runCoordinator.canOpenWebPage(for: configuration))
            .help("在默认浏览器打开：\(webURL)")
        } else if let firstPort = ports.first {
            Text(formattedPort(firstPort))
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(AppTheme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(AppTheme.accent.opacity(0.10), in: Capsule())
        }
    }

    @ViewBuilder
    private func stagePrimaryRunButton(
        configuration: ProjectRunConfiguration,
        project: ProjectRecord?,
        state: ProjectRunSessionState,
        canStart: Bool,
        canStop: Bool
    ) -> some View {
        if state.isLive {
            Button {
                runCoordinator.stopOrCloseTerminal(configurationID: configuration.id)
            } label: {
                Label(state.stopActionTitle, systemImage: state.stopActionSymbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(AppTheme.statusError)
                    .padding(.horizontal, 9)
                    .frame(height: 27)
                    .background(AppTheme.statusError.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.statusError.opacity(0.24)))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(!canStop)
            .help(state == .ready ? "关闭终端" : "发送 Ctrl+C 停止命令并保留交互终端")
        } else {
            Button {
                run(configuration, project: project)
            } label: {
                Label("启动", systemImage: "play.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 27)
                    .background(AppTheme.accentProminent, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(!canStart)
            .help("启动运行配置")
        }
    }

    private func stageAutoScrollButton(session: ProjectRunSession?, hasOutput: Bool) -> some View {
        let isPaused = session?.isAutoScrollLocked == true
        return stageHeaderTogglePill(
            title: isPaused ? "滚到底部" : "跟随",
            systemImage: isPaused ? "arrow.down.to.line" : "arrow.down",
            isActive: true,
            tint: isPaused ? AppTheme.statusWarning : AppTheme.statusRunning,
            disabled: !hasOutput
        ) {
            session?.setAutoScrollLocked(!isPaused)
        }
        .help(isPaused ? "自动滚动已暂停，点击滚至最新输出并恢复跟随" : "正在跟随最新输出，点击锁定当前阅读位置")
    }

    private func stageAccountQuickButton(forWorkspaceID workspaceID: String) -> some View {
        let workspace = projectsModel.document.workspaces.first(where: { $0.id == workspaceID }) ?? projectsModel.currentWorkspace
        let accounts = workspace.accounts
        return Button {
            isShowingAccountQuickPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "key.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(accounts.isEmpty ? "账号" : "账号 (\(accounts.count))")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(isShowingAccountQuickPopover ? AppTheme.accent : .primary.opacity(0.85))
            .padding(.horizontal, 8)
            .frame(height: 27)
            .background(
                isShowingAccountQuickPopover ? AppTheme.accent.opacity(0.15) : AppTheme.innerCard,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isShowingAccountQuickPopover ? AppTheme.accent.opacity(0.32) : AppTheme.border)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("速查「\(workspace.name)」工作区关联账号")
        .popover(isPresented: $isShowingAccountQuickPopover, arrowEdge: .bottom) {
            TerminalAccountQuickPopover(
                workspaceName: workspace.name,
                accounts: accounts,
                onManageAll: {
                    isShowingAccountQuickPopover = false
                    _ = projectsModel.selectWorkspace(workspace.id)
                    requestRoute(.accounts)
                }
            )
        }
    }

    private var stageInspectorToggleButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                isTerminalInspectorVisible.toggle()
            }
        } label: {
            Image(systemName: "sidebar.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isTerminalInspectorVisible ? AppTheme.accent : .secondary)
                .frame(width: 27, height: 27)
                .background(
                    isTerminalInspectorVisible ? AppTheme.accent.opacity(0.15) : AppTheme.innerCard,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isTerminalInspectorVisible ? AppTheme.accent.opacity(0.34) : AppTheme.border)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isTerminalInspectorVisible ? "收起配置详情抽屉 (⌘I)" : "展开配置详情抽屉 (⌘I)")
        .accessibilityLabel(isTerminalInspectorVisible ? "收起配置详情抽屉" : "展开配置详情抽屉")
    }

    private func stageMoreActionsMenu(
        _ configuration: ProjectRunConfiguration,
        includeTerminalActions: Bool = false
    ) -> some View {
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let hasOutput = session?.hasTerminal == true
        let terminal = session?.terminalView as? AdaptiveProjectRunTerminalView

        return Menu {
            if includeTerminalActions {
                Button {
                    copyTerminalOutput(terminal)
                } label: {
                    Label("复制终端输出", systemImage: "doc.on.doc")
                }
                .disabled(!hasOutput || terminal == nil)

                Button {
                    clearTerminalLogSearchState()
                    runCoordinator.clearTerminal(configurationID: configuration.id)
                } label: {
                    Label("清空终端输出 (⌘K)", systemImage: "trash")
                }
                .disabled(!hasOutput)

                if TerminalCloseButtonPolicy.showsStandaloneCloseButton(hasTerminal: hasOutput, state: state) {
                    Button {
                        clearTerminalLogSearchState()
                        runCoordinator.closeTerminal(configurationID: configuration.id)
                    } label: {
                        Label("关闭终端会话", systemImage: "xmark")
                    }
                }

                Divider()
            }
            runConfigurationMenu(configuration)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 27, height: 27)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 27, height: 27)
        .help("更多终端与配置操作")
        .accessibilityLabel("\(configuration.name) 的更多操作")
    }

    private func stageHeaderTogglePill(
        title: String,
        systemImage: String,
        isActive: Bool,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(isActive ? tint : .primary.opacity(0.8))
            .padding(.horizontal, 8)
            .frame(height: 27)
            .background(
                isActive ? tint.opacity(0.14) : AppTheme.innerCard,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isActive ? tint.opacity(0.30) : AppTheme.border)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(disabled ? 0.42 : 1)
        .disabled(disabled)
    }

    private func copyTerminalOutput(_ terminal: AdaptiveProjectRunTerminalView?) {
        guard let terminal else { return }
        if terminal.selectedRange().length > 0 {
            terminal.copy(terminal)
        } else {
            let text = terminal.copyableBufferText()
            guard !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    private func terminalFailureInlineBanner(configuration: ProjectRunConfiguration, message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.statusError)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            Button("重新启动") {
                run(configuration, project: configuration.associatedProject(in: projectsModel.records))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!configuration.isEnabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(AppTheme.statusError.opacity(0.18))
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.statusError.opacity(0.32)).frame(height: 1)
        }
    }

    @ViewBuilder
    private func terminalStageCanvas(_ configuration: ProjectRunConfiguration, autoFocus: Bool) -> some View {
        let session = runCoordinator.session(for: configuration.id)
        let hasOutput = session?.hasTerminal == true
        let project = configuration.associatedProject(in: projectsModel.records)
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true

        if let session, hasOutput {
            ProjectTerminalView(
                terminalView: session.terminalView,
                autoFocus: autoFocus,
                paddingStyle: .regular
            )
                .id(configuration.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("运行配置 \(configuration.name) 的终端")
        } else {
            VStack(spacing: 14) {
                runConfigurationLogo(configuration, size: 46)
                Text(configuration.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.92))
                Text(configuration.command)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.68))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(AppTheme.terminalControlFill, in: RoundedRectangle(cornerRadius: 6))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text("终端会话尚未启动。点击「启动运行」执行配置命令，或直接打开空闲交互终端。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button {
                        run(configuration, project: project)
                    } label: {
                        Label("启动运行", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!configuration.isEnabled || projectUnavailable)

                    Button {
                        sidebarSearchIsFocused = false
                        runSearchIsFocused = false
                        terminalSearchIsFocused = false
                        runCoordinator.openTerminal(configuration)
                    } label: {
                        Label("打开空闲终端", systemImage: "terminal")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!configuration.isEnabled || projectUnavailable)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.terminalCanvas)
        }
    }

    @ViewBuilder
    private func terminalStageSessionStrip(focusedConfiguration: ProjectRunConfiguration) -> some View {
        let session = runCoordinator.session(for: focusedConfiguration.id)
        let state = session?.state ?? .inactive

        // 仅在存在活动会话时按 2 秒刷新内存与计时，空闲态零周期重绘（REV-007）
        if state.isLive {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                terminalStageSessionStripBody(focusedConfiguration: focusedConfiguration, session: session, state: state)
            }
        } else {
            terminalStageSessionStripBody(focusedConfiguration: focusedConfiguration, session: session, state: state)
        }
    }

    private func terminalStageSessionStripBody(
        focusedConfiguration: ProjectRunConfiguration,
        session: ProjectRunSession?,
        state: ProjectRunSessionState
    ) -> some View {
        let activeItems = crossWorkspaceActiveSessionItems
        return HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if activeItems.isEmpty {
                        Text("暂无活跃终端会话")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(activeItems.enumerated()), id: \.element.id) { index, item in
                            terminalSessionStripPill(
                                item: item,
                                shortcutNumber: index < 9 ? index + 1 : nil,
                                isSelected: item.configuration.id == focusedConfiguration.id
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().frame(height: 14).overlay(AppTheme.terminalBorder)

            HStack(spacing: 10) {
                if state == .running, let startedAt = session?.startedAt {
                    Text(startedAt, style: .timer)
                        .monospacedDigit()
                        .foregroundStyle(.primary.opacity(0.78))
                } else {
                    Text(focusedConfiguration.isEnabled ? state.statusTitle : "已禁用")
                        .foregroundStyle(.secondary)
                }
                if state.isLive, let bytes = session?.physicalMemoryBytes {
                    Text(byteCount(bytes))
                        .monospacedDigit()
                        .foregroundStyle(.primary.opacity(0.68))
                }
                if let exitCode = session?.lastExitCode {
                    Text("exit \(exitCode)")
                        .monospacedDigit()
                        .foregroundStyle(exitCode == 0 ? .secondary : AppTheme.statusError)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(AppTheme.terminalFooter)
    }

    private func terminalSessionStripPill(
        item: ActiveRunMonitorItem,
        shortcutNumber: Int?,
        isSelected: Bool
    ) -> some View {
        let firstPort = item.bindings?.map(\.port).min()
        let showsWorkspaceTag = item.configuration.workspaceID != projectsModel.currentWorkspace.id
        return Button {
            focusTerminal(configuration: item.configuration, exitGridIfNeeded: false)
        } label: {
            HStack(spacing: 5) {
                runConfigurationLogo(item.configuration, size: 14)
                Text(item.configuration.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(item.hasFailure ? AppTheme.statusError : (isSelected ? .primary : .primary.opacity(0.78)))
                    .lineLimit(1)
                if showsWorkspaceTag {
                    Text(item.workspaceName)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(AppTheme.terminalControlFill, in: RoundedRectangle(cornerRadius: 3))
                }
                if item.hasFailure {
                    Circle().fill(AppTheme.statusError).frame(width: 5.5, height: 5.5)
                } else if let firstPort {
                    Text(formattedPort(firstPort))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AppTheme.accent)
                } else if item.session.state == .ready {
                    Circle().fill(AppTheme.statusReady).frame(width: 5.5, height: 5.5)
                } else if item.session.state == .running {
                    Circle().fill(AppTheme.statusRunning).frame(width: 5.5, height: 5.5)
                }
                if let shortcutNumber {
                    Text("⌘\(shortcutNumber)")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(0.75))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                isSelected ? AppTheme.accent.opacity(0.18) : AppTheme.terminalControlFill,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(
                        item.hasFailure
                            ? AppTheme.statusError.opacity(0.45)
                            : (isSelected ? AppTheme.accent.opacity(0.40) : Color.clear)
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func stageTerminalIconButton(
        _ systemImage: String,
        tint: Color,
        disabled: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(AppTheme.terminalControlFill, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(disabled ? 0.38 : 1)
        .disabled(disabled)
        .help(help)
    }

    private var terminalStageLayoutPicker: some View {
        HStack(spacing: 2) {
            ForEach(TerminalStageLayout.allCases, id: \.self) { mode in
                let isSelected = terminalStageLayout == mode
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        clearTerminalLogSearchState()
                        setTerminalStageLayout(mode)
                    }
                } label: {
                    Label(mode.title, systemImage: mode.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(isSelected ? .white : .secondary)
                        .padding(.horizontal, 7)
                        .frame(height: 23)
                        .background(
                            isSelected ? AppTheme.accentProminent : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(AppTheme.border))
        .fixedSize()
    }

    private func stageHeaderIconButton(
        systemImage: String,
        help: String,
        accessibilityLabel: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary.opacity(disabled ? 0.35 : 0.8))
                .frame(width: 27, height: 27)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }

    private func stageCountBadge(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.13), in: Capsule())
    }

    private func terminalStageEmptyWorkspaceView(showsHeader: Bool) -> some View {
        VStack(spacing: 0) {
            if showsHeader {
                HStack {
                    if columnVisibility == .detailOnly {
                        sidebarExpandTopBarButton
                    }
                    Text("终端舞台")
                        .font(.system(size: 13.5, weight: .bold))
                    Spacer()
                }
                .padding(.leading, topBarLeadingPadding(base: 14))
                .padding(.trailing, 14)
                .frame(height: 46)
                .background(AppTheme.toolbar)

                Divider().opacity(0.45)
                terminalStageActiveDeletionBanner
            }

            ContentUnavailableView {
                Label("尚未保存运行配置", systemImage: "terminal")
            } description: {
                Text("创建长期常驻本地开发服务配置（或让 AI 通过 devenv CLI 自动创建启动），即可在此直接查看与操作实时交互终端。")
            } actions: {
                Button("新建运行配置", action: beginCreatingRunConfiguration)
                    .buttonStyle(.borderedProminent)
                    .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
