import AppKit
import SwiftUI

extension ContentView {
    var workspaceTreeSnapshot: WorkspaceTreeSnapshot {
        let projectsByID = Dictionary(uniqueKeysWithValues: projectsModel.records.map { ($0.id, $0) })
        return WorkspaceTreeProjection.build(
            workspaces: projectsModel.document.workspaces,
            configurations: runCoordinator.runConfigurations(),
            projectsByID: projectsByID,
            stateForConfig: { runCoordinator.session(for: $0)?.state ?? .inactive },
            hasFailureForConfig: { runCoordinator.session(for: $0)?.failureMessage != nil },
            portsForConfig: { runCoordinator.listeningPorts(for: $0) },
            filter: sidebarTreeFilter,
            query: sidebarTreeSearchText
        )
    }

    var sidebarPortCount: Int? {
        guard let listeners = runCoordinator.liveListeners else { return nil }
        return PortOccupancyProjection.rows(
            from: listeners,
            ownedByPID: runCoordinator.ownedConfigurationByPID(),
            workspaces: projectsModel.document.workspaces
        ).count
    }

    var workspaceTreeSidebar: some View {
        let snapshot = workspaceTreeSnapshot
        let currentWorkspaceAccountsCount = projectsModel.currentWorkspaceAccounts.count
        let currentWorkspaceProjectsCount = projectsModel.workspaceRecords.count
        let currentWorkspaceConfigsCount = WorkspaceTreeProjection.currentWorkspaceConfigurationCount(
            in: runCoordinator.runConfigurations(),
            workspaceID: projectsModel.currentWorkspace.id
        )

        return VStack(spacing: 0) {
            // 单行 46pt 融合顶栏（DEC-017: A，对齐 Magpie 实拍）：
            // [红绿灯] [◫ 收起侧栏] [DevEnv Logo] DevEnv，与右侧 46pt 顶栏齐平、折叠/展开按钮原地重合。
            HStack(spacing: 0) {
                Button {
                    toggleSidebar()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .blocksWindowFillDoubleClick()
                .help("折叠侧边栏 (⌘\\)")
                .accessibilityLabel("折叠侧边栏")

                HStack(spacing: 6) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Text("DevEnv")
                        .font(.system(size: 13.5, weight: .bold))
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.leading, 8)

                Spacer(minLength: 0)
            }
            .padding(.leading, WindowChromeLayout.sidebarHeaderLeadingPadding(isFullScreen: isMainWindowFullScreen))
            .padding(.trailing, 10)
            .frame(height: WindowChromeLayout.topBarHeight)
            .overlay(alignment: .bottom) { Divider().opacity(0.45) }

            // 活跃终端 / 全部 切换 + 快速定位搜索框
            VStack(spacing: 7) {
                HStack(spacing: 2) {
                    sidebarFilterTab(
                        .active,
                        title: "活跃终端",
                        count: snapshot.activeTotalCount
                    )
                    sidebarFilterTab(
                        .all,
                        title: "全部",
                        count: snapshot.allTotalCount
                    )
                }
                .padding(2)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("快速定位终端…", text: $sidebarTreeSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .focused($sidebarSearchIsFocused)
                        .onSubmit {
                            submitSidebarSearchSelection(in: snapshot)
                        }
                        .onKeyPress(.downArrow) {
                            stepSidebarSearchHighlight(delta: 1, in: snapshot)
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            stepSidebarSearchHighlight(delta: -1, in: snapshot)
                            return .handled
                        }
                        .onExitCommand {
                            sidebarSearchIsFocused = false
                            sidebarHighlightedConfigurationID = nil
                        }
                        .accessibilityLabel("快速定位终端或工作区")
                    if !sidebarTreeSearchText.isEmpty {
                        Button {
                            sidebarTreeSearchText = ""
                            sidebarHighlightedConfigurationID = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空侧栏搜索")
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 27)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(sidebarSearchIsFocused ? AppTheme.accent.opacity(0.55) : AppTheme.border)
                }
                .onChange(of: sidebarTreeSearchText) { _, _ in
                    let visibleIDs = visibleSidebarEntryIDs(in: workspaceTreeSnapshot)
                    sidebarHighlightedConfigurationID = SidebarKeyboardNavigator.resolvedEnterTarget(
                        highlightedID: sidebarHighlightedConfigurationID,
                        in: visibleIDs
                    )
                }
                .onChange(of: sidebarSearchIsFocused) { _, focused in
                    if focused {
                        let visibleIDs = visibleSidebarEntryIDs(in: workspaceTreeSnapshot)
                        sidebarHighlightedConfigurationID = SidebarKeyboardNavigator.resolvedEnterTarget(
                            highlightedID: sidebarHighlightedConfigurationID,
                            in: visibleIDs
                        )
                    } else {
                        sidebarHighlightedConfigurationID = nil
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 10)
            .blocksWindowFillDoubleClick()

            Divider().opacity(0.55)

            // 工作区服务树主列表
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if snapshot.sections.isEmpty {
                        sidebarTreeEmptyState(snapshot: snapshot)
                    } else {
                        ForEach(snapshot.sections) { section in
                            sidebarWorkspaceSection(section)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 跨工作区运行监控快捷条（有运行或异常时直接一步进入「全部运行中」）
            if snapshot.activeTotalCount > 0 || selectedRoute == .activeRuns {
                Divider().opacity(0.45)
                Button {
                    requestRoute(.activeRuns)
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(snapshot.totalFailedCount > 0 ? AppTheme.statusError : AppTheme.statusRunning)
                            .frame(width: 6, height: 6)
                        Text("全部运行中")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer(minLength: 4)
                        if snapshot.totalRunningCount > 0 {
                            Text("\(snapshot.totalRunningCount) 运行")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(AppTheme.statusRunning)
                        }
                        if snapshot.totalFailedCount > 0 {
                            Text("\(snapshot.totalFailedCount) 异常")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(AppTheme.statusError)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        selectedRoute == .activeRuns
                            ? AppTheme.accent.opacity(0.14)
                            : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .blocksWindowFillDoubleClick()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }

            Divider().opacity(0.55)

            // 底部单行紧凑管理图标栏（DEC-010: A）：释放纵向空间给终端树，+ 新建归回管理页与工作区右键菜单
            HStack(spacing: 4) {
                sidebarCompactManagementButton(
                    route: .configurations,
                    title: "运行配置",
                    symbol: "slider.horizontal.3",
                    countText: "\(currentWorkspaceConfigsCount)"
                )
                sidebarCompactManagementButton(
                    route: .projects,
                    title: "项目",
                    symbol: "folder",
                    countText: "\(currentWorkspaceProjectsCount)"
                )
                sidebarCompactManagementButton(
                    route: .accounts,
                    title: "关联账号",
                    symbol: "person.2",
                    countText: "\(currentWorkspaceAccountsCount)"
                )
                sidebarCompactManagementButton(
                    route: .portOccupancy,
                    title: "端口占用",
                    symbol: "network",
                    countText: sidebarPortCount.map(String.init)
                )

                Divider()
                    .frame(height: 16)
                    .opacity(0.5)
                    .padding(.horizontal, 2)

                sidebarCompactManagementButton(
                    route: .settings,
                    title: "设置",
                    symbol: "gearshape",
                    countText: nil
                )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(AppTheme.innerCard.opacity(0.35))
            .blocksWindowFillDoubleClick()
        }
        .frame(minWidth: 224)
        .background(AppTheme.sidebar)
    }

    private func sidebarFilterTab(_ filter: SidebarTreeFilter, title: String, count: Int) -> some View {
        let isSelected = sidebarTreeFilter == filter
        return Button {
            sidebarTreeFilter = filter
            filter.save()
        } label: {
            Text("\(title) (\(count))")
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(
                    isSelected ? AppTheme.cardRaised : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func sidebarWorkspaceSection(_ section: WorkspaceTreeSection) -> some View {
        let isCollapsed = collapsedWorkspaceIDs.contains(section.workspace.id)
        let isCurrentWorkspace = section.workspace.id == projectsModel.currentWorkspace.id

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Button {
                    if isCollapsed {
                        collapsedWorkspaceIDs.remove(section.workspace.id)
                    } else {
                        collapsedWorkspaceIDs.insert(section.workspace.id)
                    }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCollapsed ? "展开工作区 \(section.workspace.name)" : "折叠工作区 \(section.workspace.name)")

                Button {
                    _ = projectsModel.selectWorkspace(section.workspace.id)
                } label: {
                    HStack(spacing: 5) {
                        Text(section.workspace.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(isCurrentWorkspace ? .primary : .secondary)
                            .lineLimit(1)
                        if section.workspace.id == Workspace.defaultWorkspace.id {
                            Text("默认")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 3))
                        }
                        Spacer(minLength: 4)
                        if section.runningCount > 0 {
                            Text("\(section.runningCount) 运行")
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(AppTheme.statusRunning)
                        }
                        if section.failedCount > 0 {
                            Text("\(section.failedCount) 异常")
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(AppTheme.statusError)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
            .padding(.top, 5)
            .blocksWindowFillDoubleClick()
            .contextMenu {
                sidebarWorkspaceContextMenu(section.workspace)
            }

            if !isCollapsed {
                if section.entries.isEmpty {
                    Text("暂无运行配置")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 22)
                        .padding(.vertical, 4)
                } else {
                    ForEach(section.entries) { entry in
                        sidebarServiceRow(entry)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sidebarWorkspaceContextMenu(_ workspace: Workspace) -> some View {
        Button("新建运行配置") {
            _ = projectsModel.selectWorkspace(workspace.id)
            beginCreatingRunConfiguration()
        }
        .disabled(projectsModel.mutationsArePaused)
        Button("重命名工作区") {
            renamingWorkspaceID = workspace.id
            workspaceNameDraft = workspace.name
            isShowingWorkspaceEditor = true
        }
        .disabled(projectsModel.mutationsArePaused)
        Button("添加项目…") {
            _ = projectsModel.selectWorkspace(workspace.id)
            chooseProjectDirectories()
        }
        .disabled(projectsModel.mutationsArePaused)
        Button("管理关联账号") {
            _ = projectsModel.selectWorkspace(workspace.id)
            requestRoute(.accounts)
        }
        Divider()
        Button("删除工作区", role: .destructive) {
            runCoordinator.requestDeletion(workspaceID: workspace.id)
        }
        .disabled(projectsModel.mutationsArePaused || runCoordinator.activeDeletion != nil)
    }

    private func sidebarServiceRow(_ entry: WorkspaceTreeEntry) -> some View {
        let config = entry.configuration
        let isFocusedInStage = selectedRoute == .terminalStage
            && selectedRunConfigurationID == config.id
        let isKeyboardHighlighted = sidebarSearchIsFocused
            && sidebarHighlightedConfigurationID == config.id
        let isGridActive = selectedRoute == .terminalStage
            && terminalStageLayout == .grid
            && entry.isLiveOrFailed
            && (terminalGridScope == .crossWorkspaceActive || config.workspaceID == projectsModel.currentWorkspace.id)

        let rowBackground: Color = if isKeyboardHighlighted {
            AppTheme.accent.opacity(0.22)
        } else if entry.hasFailure {
            AppTheme.statusError.opacity(isFocusedInStage ? 0.18 : 0.10)
        } else if isFocusedInStage {
            AppTheme.accent.opacity(0.15)
        } else if isGridActive {
            AppTheme.accent.opacity(0.08)
        } else {
            .clear
        }

        let rowBorder: Color = if isKeyboardHighlighted {
            AppTheme.accent.opacity(0.60)
        } else if entry.hasFailure {
            AppTheme.statusError.opacity(isFocusedInStage ? 0.45 : 0.24)
        } else if isFocusedInStage {
            AppTheme.accent.opacity(0.32)
        } else {
            .clear
        }

        return Button {
            sidebarSearchIsFocused = false
            sidebarHighlightedConfigurationID = nil
            focusTerminal(configuration: config, exitGridIfNeeded: true)
        } label: {
            HStack(spacing: 8) {
                runConfigurationLogo(config, size: 20)
                Text(config.name)
                    .font(.system(size: 12.5, weight: isFocusedInStage ? .semibold : .medium))
                    .foregroundStyle(
                        entry.hasFailure
                            ? AppTheme.statusError
                            : (config.isEnabled ? .primary : .secondary)
                    )
                    .lineLimit(1)
                Spacer(minLength: 4)
                sidebarServiceTrailingIndicator(entry)
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background(rowBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(rowBorder)
            }
            .opacity(config.isEnabled ? 1 : 0.55)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .blocksWindowFillDoubleClick()
        .contextMenu {
            runConfigurationMenu(config)
        }
        .help("\(config.name) · \(config.isEnabled ? projectRunStateTitle(entry.state) : "已禁用")")
        .accessibilityLabel("\(config.name)，\(config.isEnabled ? projectRunStateTitle(entry.state) : "已禁用")")
        .accessibilityAddTraits(isFocusedInStage ? .isSelected : [])
    }

    @ViewBuilder
    private func sidebarServiceTrailingIndicator(_ entry: WorkspaceTreeEntry) -> some View {
        if entry.hasFailure {
            Circle()
                .fill(AppTheme.statusError)
                .frame(width: 6.5, height: 6.5)
        } else if entry.state == .running, let firstPort = entry.ports.first {
            Text(formattedPort(firstPort))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(AppTheme.accent)
        } else if entry.state == .running {
            Circle()
                .fill(AppTheme.statusRunning)
                .frame(width: 6.5, height: 6.5)
        } else if entry.state == .ready {
            Text("就绪")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(AppTheme.statusReady)
        } else if entry.state == .starting || entry.state == .restarting {
            ProgressView()
                .controlSize(.mini)
        } else if !entry.configuration.isEnabled {
            Text("禁用")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
    }

    private func sidebarTreeEmptyState(snapshot: WorkspaceTreeSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !sidebarTreeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("没有匹配的终端或工作区")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("清空搜索") {
                    sidebarTreeSearchText = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if sidebarTreeFilter == .active && snapshot.allTotalCount > 0 {
                Text("当前没有活跃终端")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("共 \(snapshot.allTotalCount) 个已保存配置，切换至「全部」可一键启动。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("查看全部 (\(snapshot.allTotalCount))") {
                    sidebarTreeFilter = .all
                    SidebarTreeFilter.all.save()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Text("尚无运行配置")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Button("新建运行配置") {
                    beginCreatingRunConfiguration()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.innerCard.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
    }

    private func sidebarCompactManagementButton(
        route: MainRoute,
        title: String,
        symbol: String,
        countText: String?
    ) -> some View {
        let isSelected = selectedRoute == route
        let tooltip = countText.map { "\(title) (\($0))" } ?? title
        return Button {
            requestRoute(route)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isSelected ? AppTheme.accent : .secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    isSelected ? AppTheme.accent.opacity(0.14) : AppTheme.cardSurface.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isSelected ? AppTheme.accent.opacity(0.34) : AppTheme.border)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityLabel(countText.map { "\(title)，\($0)" } ?? title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func visibleSidebarEntryIDs(in snapshot: WorkspaceTreeSnapshot) -> [String] {
        snapshot.sections.flatMap { section in
            collapsedWorkspaceIDs.contains(section.workspace.id) ? [] : section.entries.map(\.id)
        }
    }

    private func stepSidebarSearchHighlight(delta: Int, in snapshot: WorkspaceTreeSnapshot) {
        let visibleIDs = visibleSidebarEntryIDs(in: snapshot)
        sidebarHighlightedConfigurationID = SidebarKeyboardNavigator.stepSelection(
            currentID: sidebarHighlightedConfigurationID,
            in: visibleIDs,
            delta: delta
        )
    }

    private func submitSidebarSearchSelection(in snapshot: WorkspaceTreeSnapshot) {
        let visibleIDs = visibleSidebarEntryIDs(in: snapshot)
        guard let targetID = SidebarKeyboardNavigator.resolvedEnterTarget(
            highlightedID: sidebarHighlightedConfigurationID,
            in: visibleIDs
        ),
        let configuration = runCoordinator.runConfigurations().first(where: { $0.id == targetID }) else {
            return
        }
        sidebarSearchIsFocused = false
        sidebarHighlightedConfigurationID = nil
        focusTerminal(configuration: configuration, exitGridIfNeeded: true)
    }

    func toggleSidebar() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
        }
    }

    func focusTerminal(configuration: ProjectRunConfiguration, exitGridIfNeeded: Bool = false) {
        if selectedRoute == .settings, settingsDraft != autoRefreshSettings {
            pendingRoute = .terminalStage
            pendingTerminalFocus = (configuration, exitGridIfNeeded)
            isShowingSettingsExitConfirmation = true
            return
        }
        applyTerminalFocus(configuration: configuration, exitGridIfNeeded: exitGridIfNeeded)
    }

    func applyTerminalFocus(configuration: ProjectRunConfiguration, exitGridIfNeeded: Bool) {
        clearTerminalLogSearchState()
        if configuration.workspaceID != projectsModel.currentWorkspace.id {
            _ = projectsModel.selectWorkspace(configuration.workspaceID)
        }
        fullscreenRunConfigurationID = nil
        if exitGridIfNeeded, terminalStageLayout == .grid {
            setTerminalStageLayout(.single)
        }
        switch terminalStageLayout {
        case .single, .grid:
            selectedRunConfigurationID = configuration.id
        case .split:
            let current = currentSplitAssignment
            let updated = TerminalStageSlots.assignSplitSlot(
                activeSplitSlot,
                configurationID: configuration.id,
                current: current
            )
            selectedRunConfigurationID = updated.primaryID
            secondarySplitConfigurationID = updated.secondaryID
        case .director:
            let current = currentDirectorAssignment
            let updated = TerminalStageSlots.promoteToMaster(configuration.id, current: current)
            selectedRunConfigurationID = updated.masterID
            directorStackOrder = updated.stackIDs
        }
        selectRoute(.terminalStage)
    }

    func setTerminalStageLayout(_ layout: TerminalStageLayout) {
        terminalStageLayout = layout
        layout.save()
        if layout == .single {
            fullscreenRunConfigurationID = nil
        }
    }
}
