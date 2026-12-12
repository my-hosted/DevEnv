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

    var aiControlBadgeState: AIControlBadgeState {
        let linkedAgents = skillController.report.agentLinks.filter { $0.state == .linked }.count
        return AIControlBadgeState.evaluate(
            localControlEnabled: localControlController.isEnabled,
            localControlListening: localControlController.isListening,
            localControlError: localControlController.lastError,
            skillPrimaryState: skillController.report.primaryState,
            skillHasAnyConflict: skillController.report.hasAnyConflict,
            linkedAgentCount: linkedAgents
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
        let badge = aiControlBadgeState
        let currentWorkspaceAccountsCount = projectsModel.currentWorkspaceAccounts.count
        let currentWorkspaceProjectsCount = projectsModel.workspaceRecords.count
        let currentWorkspaceConfigsCount = WorkspaceTreeProjection.currentWorkspaceConfigurationCount(
            in: runCoordinator.runConfigurations(),
            workspaceID: projectsModel.currentWorkspace.id
        )

        return VStack(spacing: 0) {
            // 顶部 46pt 留白避开系统交通灯并与右侧 46pt 顶栏水平对齐，右侧提供折叠侧栏按钮 (⌘\)
            HStack(spacing: 8) {
                Spacer(minLength: 8)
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
            }
            .padding(.horizontal, 12)
            .frame(height: 46)

            // 品牌头 + 极克制 AI 控制面状态徽标
            HStack(spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                Text("DevEnv")
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                aiControlBadgeButton(badge)
                    .fixedSize()
            }
            .padding(.horizontal, 13)
            .padding(.bottom, 10)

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
                        .accessibilityLabel("快速定位终端或工作区")
                    if !sidebarTreeSearchText.isEmpty {
                        Button {
                            sidebarTreeSearchText = ""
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
                        .stroke(AppTheme.border)
                }
            }
            .padding(.horizontal, 10)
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

            // 底部 2×2 紧凑管理入口（不抢占终端面积，一点直达全幅管理页）
            VStack(spacing: 6) {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 5),
                        GridItem(.flexible(), spacing: 5),
                    ],
                    spacing: 5
                ) {
                    sidebarManagementTile(
                        route: .configurations,
                        title: "配置",
                        symbol: "slider.horizontal.3",
                        countText: "\(currentWorkspaceConfigsCount)"
                    )
                    sidebarManagementTile(
                        route: .projects,
                        title: "项目",
                        symbol: "folder",
                        countText: "\(currentWorkspaceProjectsCount)"
                    )
                    sidebarManagementTile(
                        route: .accounts,
                        title: "账号",
                        symbol: "person.2",
                        countText: "\(currentWorkspaceAccountsCount)"
                    )
                    sidebarManagementTile(
                        route: .portOccupancy,
                        title: "端口",
                        symbol: "network",
                        countText: sidebarPortCount.map(String.init)
                    )
                }

                HStack(spacing: 8) {
                    Button {
                        requestRoute(.settings)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 12))
                            Text("设置")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(selectedRoute == .settings ? AppTheme.accent : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            selectedRoute == .settings ? AppTheme.accent.opacity(0.12) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 4)

                    Menu {
                        Button("新建运行配置") {
                            beginCreatingRunConfiguration()
                        }
                        .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
                        Button("新建工作区") {
                            renamingWorkspaceID = nil
                            workspaceNameDraft = ""
                            isShowingWorkspaceEditor = true
                        }
                        .disabled(projectsModel.mutationsArePaused)
                        Button("添加项目目录…") {
                            chooseProjectDirectories()
                        }
                        .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                            Text("新建")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(projectsModel.mutationsArePaused)
                    .accessibilityLabel("新建运行配置、工作区或添加项目")
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .background(AppTheme.innerCard.opacity(0.35))
            .blocksWindowFillDoubleClick()
        }
        .frame(minWidth: 224)
        .background(AppTheme.sidebar)
    }

    private func aiControlBadgeButton(_ badge: AIControlBadgeState) -> some View {
        let tint: Color = switch badge {
        case .ready: AppTheme.statusRunning
        case .attention: AppTheme.statusWarning
        case .disabled: .secondary
        }
        return Button {
            requestRoute(.settings)
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                Text(badge.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.13), in: Capsule())
            .overlay(Capsule().stroke(tint.opacity(0.24)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .blocksWindowFillDoubleClick()
        .help(badge.summary)
        .accessibilityLabel("\(badge.title)，\(badge.summary)")
    }

    private func sidebarFilterTab(_ filter: SidebarTreeFilter, title: String, count: Int) -> some View {
        let isSelected = sidebarTreeFilter == filter
        return Button {
            sidebarTreeFilter = filter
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
        let isGridActive = selectedRoute == .terminalStage
            && terminalStageLayout == .grid
            && config.workspaceID == projectsModel.currentWorkspace.id
            && entry.isLiveOrFailed

        let rowBackground: Color = if entry.hasFailure {
            AppTheme.statusError.opacity(isFocusedInStage ? 0.18 : 0.10)
        } else if isFocusedInStage {
            AppTheme.accent.opacity(0.15)
        } else if isGridActive {
            AppTheme.accent.opacity(0.08)
        } else {
            .clear
        }

        let rowBorder: Color = if entry.hasFailure {
            AppTheme.statusError.opacity(isFocusedInStage ? 0.45 : 0.24)
        } else if isFocusedInStage {
            AppTheme.accent.opacity(0.32)
        } else {
            .clear
        }

        return Button {
            sidebarSearchIsFocused = false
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
            Text(":\(firstPort)")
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

    private func sidebarManagementTile(
        route: MainRoute,
        title: String,
        symbol: String,
        countText: String?
    ) -> some View {
        let isSelected = selectedRoute == route
        return Button {
            requestRoute(route)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isSelected ? AppTheme.accent : .secondary)
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? AppTheme.accent : .primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let countText {
                    Text(countText)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? AppTheme.accent : .secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                isSelected ? AppTheme.accent.opacity(0.14) : AppTheme.cardSurface.opacity(0.65),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? AppTheme.accent.opacity(0.32) : AppTheme.border)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(countText.map { "\(title)，\($0)" } ?? title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
