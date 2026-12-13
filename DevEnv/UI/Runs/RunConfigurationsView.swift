import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension ContentView {
    var workspaceNavigation: some View {
        managementTopBar {
            workspaceSwitcher
            workspaceSettingsMenu
            Divider().frame(height: 16).opacity(0.45)
            workspaceTabs
        } trailing: {
            switch selectedRoute {
            case .configurations:
                runBatchActions
                runTiledToggleButton
                if isRunTiled { runTiledColumnStepper }
                Button(action: beginCreatingRunConfiguration) {
                    Label("新建配置", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
            case .projects:
                Button(action: runCoordinator.refreshProjects) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 27, height: 27)
                        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
                }
                .buttonStyle(.plain)
                .disabled(projectsModel.isRefreshingProjects)
                .help("刷新项目状态")
                .accessibilityLabel("刷新项目状态")

                Button(action: chooseProjectDirectories) {
                    Label("添加项目", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .focused($projectAddIsFocused)
                .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
            case .accounts:
                Button(action: beginAddingWorkspaceAccount) {
                    Label("添加账号", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
            default:
                EmptyView()
            }
            returnToTerminalTopBarButton
        }
    }

    var runTiledToggleButton: some View {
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
        .controlSize(.small)
        .help(isRunTiled ? "恢复运行配置列表与详情" : "平铺所有运行配置（同时查看多个终端）")
        .accessibilityLabel(isRunTiled ? "恢复运行配置列表与详情" : "平铺所有运行配置")
    }

    var runTiledColumnStepper: some View {
        HStack(spacing: 4) {
            Text("列").font(.caption).foregroundStyle(.secondary)
            Stepper(value: $runTiledCardsPerRow, in: runTiledMinimumCardsPerRow...runTiledMaximumCardsPerRow) {
                Text("\(tiledColumnCount)")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 12)
            }
            .fixedSize()
        }
        .controlSize(.small)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("每行显示 \(tiledColumnCount) 个运行配置")
    }

    var workspaceSwitcher: some View {
        HStack(spacing: 6) {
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
                    Image(systemName: "folder.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AppTheme.accent)
                    Text(projectsModel.document.workspaces.isEmpty ? "无工作区" : projectsModel.currentWorkspace.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: 160)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("切换工作区")
        }
        .padding(.horizontal, 9)
        .frame(height: 27)
        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
        .contentShape(Rectangle())
        .disabled(projectsModel.mutationsArePaused)
    }

    var workspaceSettingsMenu: some View {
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
                requestRoute(.accounts)
            }
            .disabled(projectsModel.document.workspaces.isEmpty)
            Divider()
            Button("删除工作区", role: .destructive) {
                runCoordinator.requestDeletion(workspaceID: projectsModel.currentWorkspace.id)
            }
            .disabled(projectsModel.document.workspaces.isEmpty || runCoordinator.activeDeletion != nil)
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 27, height: 27)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("工作区设置")
        .accessibilityLabel("工作区设置")
        .disabled(projectsModel.mutationsArePaused)
    }

    var workspaceTabs: some View {
        HStack(spacing: 2) {
            workspaceTab(.configurations, title: "运行配置", count: projectsModel.document.runConfigurations.filter {
                $0.workspaceID == projectsModel.currentWorkspace.id
            }.count, symbol: "play")
            workspaceTab(.projects, title: "项目", count: projectsModel.workspaceRecords.count, symbol: "folder")
            workspaceTab(.accounts, title: "关联账号", count: projectsModel.currentWorkspaceAccounts.count, symbol: "person.2")
        }
        .padding(2)
        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(AppTheme.border))
    }

    func workspaceTab(_ route: MainRoute, title: String, count: Int, symbol: String) -> some View {
        let isSelected = selectedRoute == route
        return Button { requestRoute(route) } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text("\(title)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(isSelected ? .white : .primary.opacity(0.85))
            .padding(.horizontal, 9)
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

    var workspaceEditor: some View {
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


    var runsPage: some View {
        runsPageContent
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

    func runStorageErrorView(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .foregroundStyle(AppTheme.statusWarning)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("项目记录存储已暂停")
                    .font(.system(size: 13, weight: .semibold))
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Button("重新创建存储…") {
                isConfirmingProjectStoreReset = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: 720, alignment: .leading)
        .background(AppTheme.statusWarning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.statusWarning.opacity(0.24)))
        .padding(24)
    }

    @ViewBuilder
    var runsPageContent: some View {
        if let storageError = projectsModel.storageError {
            runStorageErrorView(storageError)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if isRunTiled {
            runTiledContent
                .padding(12)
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

    var runEmptyDescription: String {
        runProjectFilterID == nil ? "在工作区保存名称、命令和工作目录；项目关联可选。" : "当前项目尚未保存运行配置。"
    }

    var runSplitHandleWidth: CGFloat { 6 }
    var runSplitMinimumDetailWidth: CGFloat { 380 }
    var runSplitMinimumListWidth: CGFloat { 360 }

    func resolvedRunDetailWidth(totalWidth: CGFloat) -> CGFloat {
        let defaultWidth = min(max(totalWidth * 0.45, 420), 680)
        return clampedRunDetailWidth(runDetailWidth ?? defaultWidth, totalWidth: totalWidth)
    }

    func clampedRunDetailWidth(_ proposed: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let maxWidth = max(runSplitMinimumDetailWidth, totalWidth - runSplitMinimumListWidth - runSplitHandleWidth)
        return min(max(proposed, runSplitMinimumDetailWidth), maxWidth)
    }

    func runSplitHandle(totalWidth: CGFloat) -> some View {
        let isActive = isRunSplitterHovering || runResizeStartWidth != nil
        return ZStack {
            AppTheme.cardSurface
            Rectangle()
                .fill(isActive ? AppTheme.accent.opacity(0.65) : AppTheme.border)
                .frame(width: isActive ? 2.5 : 1)
                .frame(maxHeight: .infinity)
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

    var runTileCardHeight: CGFloat { 320 }
    var runTiledMinimumCardsPerRow: Int { 1 }
    var runTiledMaximumCardsPerRow: Int { 6 }

    var workspaceRunConfigurationIDs: [String] {
        projectsModel.document.runConfigurations
            .filter { $0.workspaceID == projectsModel.currentWorkspace.id }
            .map(\.id)
    }

    var runTileOrderStorageKey: String {
        "runTileOrder.\(projectsModel.currentWorkspace.id)"
    }

    var tiledColumnCount: Int {
        min(max(runTiledCardsPerRow, runTiledMinimumCardsPerRow), runTiledMaximumCardsPerRow)
    }

    var tiledColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: tiledColumnCount)
    }

    var tiledRunConfigurations: [ProjectRunConfiguration] {
        RunTileOrder.arrange(visibleRunConfigurations, storedOrder: runTileOrder)
    }

    func loadRunTileOrder() {
        runTileOrder = UserDefaults.standard.stringArray(forKey: runTileOrderStorageKey) ?? []
        if runTiledCardsPerRow != tiledColumnCount {
            runTiledCardsPerRow = tiledColumnCount
        }
    }

    func persistRunTileOrder() {
        UserDefaults.standard.set(runTileOrder, forKey: runTileOrderStorageKey)
    }

    func moveTiledConfiguration(
        _ draggedID: String,
        onto targetID: String,
        after: Bool,
        in currentOrder: [String]
    ) {
        let updated = WorkspaceTileOrderHelper.reordering(
            draggedID,
            onto: targetID,
            after: after,
            visibleOrder: currentOrder,
            storedOrder: runTileOrder,
            allWorkspaceIDs: workspaceRunConfigurationIDs
        )
        guard updated != runTileOrder else { return }
        runTileOrder = updated
        persistRunTileOrder()
    }

    func toggleRunTileFullscreen(_ configuration: ProjectRunConfiguration) {
        withAnimation(.easeInOut(duration: 0.18)) {
            fullscreenRunConfigurationID = fullscreenRunConfigurationID == configuration.id ? nil : configuration.id
        }
    }

    var fullscreenRunTiledConfiguration: ProjectRunConfiguration? {
        guard let id = fullscreenRunConfigurationID else { return nil }
        return tiledRunConfigurations.first { $0.id == id }
    }

    func openRunConfigurationDetail(_ configuration: ProjectRunConfiguration) {
        selectedRunConfigurationID = configuration.id
        isRunDetailVisible = true
        fullscreenRunConfigurationID = nil
        withAnimation(.easeInOut(duration: 0.18)) { isRunTiled = false }
    }

    var runTiledContent: some View {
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

    var runTiledFilterBar: some View {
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

    func runTileFullscreenCard(_ configuration: ProjectRunConfiguration) -> some View {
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
                autoFocus: !runSearchIsFocused && !sidebarSearchIsFocused,
                paddingStyle: .regular
            )
        }
        .background(AppTheme.terminalCardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(AppTheme.terminalBorder))
        .environment(\.colorScheme, resolvedTerminalColorScheme)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand { fullscreenRunConfigurationID = nil }
    }

    func runTileCard(_ configuration: ProjectRunConfiguration) -> some View {
        GeometryReader { geometry in
            runTileCardBody(configuration, cardWidth: geometry.size.width)
        }
        .frame(height: runTileCardHeight)
    }

    func runTileCardBody(_ configuration: ProjectRunConfiguration, cardWidth: CGFloat) -> some View {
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
        .background(AppTheme.terminalCardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(AppTheme.terminalBorder)
        }
        .environment(\.colorScheme, resolvedTerminalColorScheme)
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
                    moveTiledConfiguration(
                        dragged,
                        onto: target,
                        after: after,
                        in: tiledRunConfigurations.map(\.id)
                    )
                }
            )
        )
    }

    var runTileInlineActionsMinWidth: CGFloat { 430 }

    func runTileCardHeader(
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

    func runTileCardActions(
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

    func runTileActionButton(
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
    func runTileCardTerminal(
        _ configuration: ProjectRunConfiguration,
        session: ProjectRunSession?,
        hasOutput: Bool,
        expandedElsewhere: Bool,
        autoFocus: Bool = false,
        paddingStyle: TerminalContentPaddingStyle = .compact
    ) -> some View {
        if let session, hasOutput, !expandedElsewhere {
            ProjectTerminalView(
                terminalView: session.terminalView,
                autoFocus: autoFocus,
                paddingStyle: paddingStyle
            )
                .id(configuration.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("运行配置 \(configuration.name) 的终端")
        } else {
            VStack(spacing: 10) {
                Image(systemName: "terminal")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.secondary)
                Text(expandedElsewhere ? "终端已在独立窗口打开" : "终端会话尚未启动")
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.85))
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
            .background(AppTheme.terminalCanvas)
            .environment(\.colorScheme, resolvedTerminalColorScheme)
        }
    }

    /// A lightweight floating snapshot of the card shown under the cursor while
    /// dragging, so the user can see the card being moved and where it will land.
    func runTileCardDragPreview(_ configuration: ProjectRunConfiguration) -> some View {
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
                AppTheme.terminalCanvas
                Image(systemName: "terminal")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 300, height: 190)
        .background(AppTheme.terminalCardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(AppTheme.accent.opacity(0.45), lineWidth: 1.5))
        .environment(\.colorScheme, resolvedTerminalColorScheme)
        .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 8)
    }

    var hasActiveRunFilters: Bool {
        !runSearchText.isEmpty || runStatusFilter != .all || runProjectFilterID != nil
    }

    func clearRunFilters() {
        runSearchText = ""
        runStatusFilter = .all
        runProjectFilterID = nil
    }

    var workspaceRunConfigurations: [ProjectRunConfiguration] {
        runCoordinator.runConfigurations(projectID: runProjectFilterID, workspaceID: projectsModel.currentWorkspace.id)
    }

    var visibleRunConfigurations: [ProjectRunConfiguration] {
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

    var visibleRunConfigurationIDs: Set<String> {
        Set(visibleRunConfigurations.map(\.id))
    }

    var selectedRunConfigurations: [ProjectRunConfiguration] {
        visibleRunConfigurations.filter { selectedRunConfigurationIDs.contains($0.id) }
    }

    func runConfigurationSelectionBinding(_ configurationID: String) -> Binding<Bool> {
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

    var activeDeletionBanner: some View {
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

    var selectedRunConfiguration: ProjectRunConfiguration? {
        guard let selectedRunConfigurationID else { return visibleRunConfigurations.first }
        return visibleRunConfigurations.first { $0.id == selectedRunConfigurationID }
            ?? visibleRunConfigurations.first
    }

    func requestRunAll() {
        guard runCoordinator.canStartBatch(in: visibleRunConfigurations) else { return }
        runCoordinator.startBatch(in: visibleRunConfigurations)
    }

    func requestStopAll() {
        runCoordinator.stopBatch(in: visibleRunConfigurations, closeReadyTerminals: true)
    }

    func selectFirstRunConfigurationIfNeeded() {
        if selectedRunConfigurationID == nil {
            selectedRunConfigurationID = visibleRunConfigurations.first?.id
        }
    }

    var runConfigurationTable: some View {
        VStack(spacing: 0) {
            runListFilters
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            Divider().opacity(0.45)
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
                        Divider().opacity(0.45)
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                ForEach(visibleRunConfigurations) { configuration in
                                    runConfigurationRow(configuration, detailColumnCount: detailColumnCount)
                                }
                            }
                        }
                    }
                }
            }
            Divider().opacity(0.45)
            HStack {
                Text("共 \(visibleRunConfigurations.count) 个运行配置")
                Spacer()
                if isSelectingRunConfigurations {
                    Text("已选择 \(selectedRunConfigurationIDs.count) 项")
                } else {
                    Text("\(visibleRunConfigurations.filter { runCoordinator.session(for: $0.id)?.state.isLive == true }.count) 个活动会话")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(AppTheme.toolbar.opacity(0.65))
        }
        .background(AppTheme.cardSurface)
    }

    var runListFilters: some View {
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

    var runSearchField: some View {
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

    var runStatusPicker: some View {
        Picker("状态", selection: $runStatusFilter) {
            ForEach(RunListStatusFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden().frame(width: 96)
        .accessibilityLabel("按状态筛选运行配置")
    }

    var runProjectPicker: some View {
        Picker("筛选项目", selection: $runProjectFilterID) {
            Text("全部项目").tag(Optional<String>.none)
            ForEach(projectsModel.workspaceRecords) { Text($0.title).tag(Optional($0.id)) }
        }
        .labelsHidden().frame(width: 96)
        .accessibilityLabel("按项目筛选运行配置")
    }

    var runSelectionToggleButton: some View {
        Button(isSelectingRunConfigurations ? "取消多选" : "多选") {
            selectedRunConfigurationIDs.removeAll()
            isSelectingRunConfigurations.toggle()
        }
        .fixedSize()
        .disabled(visibleRunConfigurations.isEmpty && !isSelectingRunConfigurations)
    }

    func runBatchActionNoticeBanner(_ message: String) -> some View {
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

    var runSelectionActionBar: some View {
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

    var runBatchActions: some View {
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
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
    }

    func runTableHeader(detailColumnCount: Int) -> some View {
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

    func runConfigurationRow(_ configuration: ProjectRunConfiguration, detailColumnCount: Int) -> some View {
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
        .overlay(alignment: .leading) {
            if isSelected { Rectangle().fill(AppTheme.accent).frame(width: 2.5) }
        }
        .overlay(alignment: .bottom) { Divider().opacity(0.45) }
        .contextMenu { runConfigurationMenu(configuration) }
    }

    func runConfigurationIcon(size: CGFloat) -> some View {
        Image(systemName: "terminal.fill")
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(AppTheme.accent.gradient, in: RoundedRectangle(cornerRadius: size * 0.22))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    func runConfigurationLogo(_ configuration: ProjectRunConfiguration, size: CGFloat) -> some View {
        if let brand = runConfigurationBrand(configuration) {
            runtimeLogo(brand, size: size, padding: size * 7 / 40, cornerRadius: size * 9 / 40)
        } else {
            runConfigurationIcon(size: size)
        }
    }

    func runListeningPorts(_ configuration: ProjectRunConfiguration) -> [Int] {
        runCoordinator.listeningPorts(for: configuration.id)
    }

    func runPortsText(_ configuration: ProjectRunConfiguration) -> String {
        guard let session = runCoordinator.session(for: configuration.id),
              session.state == .running || session.state == .ready else { return "—" }
        guard let bindings = runCoordinator.listenerBindings(for: configuration.id) else { return "未知" }
        let ports = Set(bindings.map(\.port)).sorted()
        return ports.isEmpty ? "无监听" : formattedPortList(ports)
    }

    @ViewBuilder
    var runConfigurationDetail: some View {
        if let configuration = selectedRunConfiguration {
            runConfigurationDetailCard(configuration)
        } else {
            ContentUnavailableView("选择一个运行配置", systemImage: "play.rectangle", description: Text("在左侧查看配置，选择后显示详情。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.cardSurface)
        }
    }

    func runConfigurationDetailCard(_ configuration: ProjectRunConfiguration) -> some View {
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
        .background(AppTheme.cardSurface)
        .sheet(item: $expandedTerminalConfiguration) { expandedTerminalView($0) }
    }

    func runInspectorHeader(_ configuration: ProjectRunConfiguration) -> some View {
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
            .buttonStyle(.bordered).controlSize(.regular)
        }
        .padding(16)
    }

    @ViewBuilder
    func runSessionSummary(_ configuration: ProjectRunConfiguration) -> some View {
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        if state.isLive {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                runSessionSummaryBody(configuration: configuration, session: session, state: state)
            }
        } else {
            runSessionSummaryBody(configuration: configuration, session: session, state: state)
        }
    }

    private func runSessionSummaryBody(
        configuration: ProjectRunConfiguration,
        session: ProjectRunSession?,
        state: ProjectRunSessionState
    ) -> some View {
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
        .padding(.top, 12)
        .overlay(alignment: .top) { Divider().opacity(0.45) }
    }

    @ViewBuilder
    func runConfigurationMenu(_ configuration: ProjectRunConfiguration) -> some View {
        let state = runCoordinator.session(for: configuration.id)?.state ?? .inactive
        Button("打开终端") {
            sidebarSearchIsFocused = false
            runSearchIsFocused = false
            runCoordinator.openTerminal(configuration)
            focusTerminal(configuration: configuration, exitGridIfNeeded: true)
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

    func beginDuplicatingRunConfiguration(_ configuration: ProjectRunConfiguration) {
        beginEditingRunConfiguration(configuration)
        editingRunConfiguration = nil
        runConfigurationCommandNeedsInitialValue = false
        if runConfigurationProjectID == nil { runConfigurationProjectID = "" }
        runConfigurationName = "\(configuration.name) 副本"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            runConfigurationEditorPresentation = RunConfigurationEditorPresentation(configuration: nil)
        }
    }

    func terminalToolbarIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
    }

    func runTerminalPanel(_ configuration: ProjectRunConfiguration) -> some View {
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
            .foregroundStyle(.primary.opacity(0.75))
            .padding(.horizontal, 14).frame(height: 38)
            .background(AppTheme.terminalHeader)
            if let session, hasOutput, expandedTerminalConfiguration?.id != configuration.id {
                ProjectTerminalView(terminalView: session.terminalView, autoFocus: !runSearchIsFocused && !sidebarSearchIsFocused)
                    .id(configuration.id)
                    .frame(minHeight: 180, maxHeight: .infinity)
                    .accessibilityLabel("运行配置 \(configuration.name) 的终端")
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "terminal").font(.system(size: 30, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(hasOutput ? "终端已在独立窗口打开" : "终端会话尚未启动")
                        .font(.headline).foregroundStyle(.primary.opacity(0.9))
                    Text(hasOutput ? "关闭放大窗口后，终端会回到这里" : "打开终端后可直接输入命令，或点击启动执行配置命令")
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if !hasOutput {
                        Button("打开终端") {
                            runSearchIsFocused = false
                            sidebarSearchIsFocused = false
                            runCoordinator.openTerminal(configuration)
                        }
                            .disabled(!configuration.isEnabled || (configuration.projectID != nil && configuration.associatedProject(in: projectsModel.records) == nil))
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
                .background(AppTheme.terminalCanvas)
            }
        }
        .background(AppTheme.terminalCanvas)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.terminalBorder))
        .environment(\.colorScheme, resolvedTerminalColorScheme)
    }

    func expandedTerminalView(_ configuration: ProjectRunConfiguration) -> some View {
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
                    .background(AppTheme.terminalCanvas)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.terminalBorder))
                    .environment(\.colorScheme, resolvedTerminalColorScheme)
            } else {
                ContentUnavailableView("终端会话不可用", systemImage: "terminal")
                    .frame(minWidth: 780, minHeight: 480)
            }
        }
        .padding(20)
        .frame(minWidth: 820, minHeight: 560)
    }

    func runDetailRow<Content: View>(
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

    func runDetailField(_ value: String) -> some View {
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

    func projectRunStatusBadge(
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
    func projectRunState(_ state: ProjectRunSessionState) -> some View {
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

    func run(_ configuration: ProjectRunConfiguration, project: ProjectRecord?) {
        switch runCoordinator.run(configuration, project: project) {
        case .started:
            selectedRunConfigurationID = configuration.id
            isRunDetailVisible = true
        case .rejected:
            break
        }
    }

    func runConfigurationEditor(presentation: RunConfigurationEditorPresentation) -> some View {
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

    func runConfigurationEditorField<Content: View>(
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

    func beginCreatingRunConfiguration() {
        let validProjectID: String
        if let filterID = runProjectFilterID,
           projectsModel.workspaceRecords.contains(where: { $0.id == filterID }) {
            validProjectID = filterID
        } else {
            validProjectID = ""
        }
        editingRunConfiguration = nil
        runConfigurationProjectID = validProjectID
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

    func beginEditingRunConfiguration(_ configuration: ProjectRunConfiguration) {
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

    func saveRunConfiguration() {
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


    var runConfigurationWebAddressWarning: String? {
        let address = runConfigurationWebURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        guard let url = projectRunBrowserURL(address), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            return "地址格式可能无法打开，仍可保存并尝试使用默认浏览器打开。"
        }
        return nil
    }

}
