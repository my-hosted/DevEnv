import AppKit
import SwiftUI

struct ContentView: View {
    struct RunConfigurationEditorPresentation: Identifiable {
        let id = UUID()
        let configuration: ProjectRunConfiguration?
    }

    struct ActiveRunTableColumns {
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

    struct AutoRefreshSchedule: Hashable {
        let isEnabled: Bool
        let seconds: Int
        let shouldPoll: Bool
    }

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorScheme) var appColorScheme
    @Environment(\.scenePhase) var scenePhase
    @AppStorage(AppAppearance.storageKey) var appAppearance = AppAppearance.load()
    @AppStorage(AppThemePreset.storageKey) var appThemePreset = AppThemePreset.load()
    @AppStorage(TerminalColorSchemePreference.storageKey) var terminalColorSchemePreference = TerminalColorSchemePreference.load()
    @AppStorage(TerminalFontSettings.storageKey) var terminalFontSize = TerminalFontSettings.load()
    @ObservedObject var projectsModel: ProjectsViewModel
    @ObservedObject var runCoordinator: ProjectRunCoordinator
    @ObservedObject var localControlController: LocalControlController
    @ObservedObject var skillController: DevEnvSkillController

    // T1 导航与终端舞台状态
    @State var selectedRoute: MainRoute = .terminalStage
    @State var terminalStageLayout: TerminalStageLayout = TerminalStageLayout.load()
    @State var terminalGridScope: TerminalGridScope = TerminalGridScope.load()
    @State var sidebarTreeFilter: SidebarTreeFilter = SidebarTreeFilter.load()
    @State var sidebarTreeSearchText = ""
    @State var sidebarHighlightedConfigurationID: String?
    @State var collapsedWorkspaceIDs: Set<String> = []
    @State var columnVisibility: NavigationSplitViewVisibility = .all
    @State var isMainWindowFullScreen = false

    // 阶段 2 / DEC-012：四态槽位、双屏拖拽比例、Inspector 抽屉、账号速查与终端内日志搜索状态
    @State var secondarySplitConfigurationID: String?
    @State var activeSplitSlot: TerminalSplitSlot = .primary
    @State var terminalSplitPrimaryRatio: CGFloat = TerminalSplitRatio.defaultRatio
    @State var terminalSplitResizeStartRatio: CGFloat?
    @State var isTerminalSplitDividerHovering = false
    @State var directorStackOrder: [String] = []
    @State var isTerminalInspectorVisible = false
    @State var isShowingAccountQuickPopover = false
    @State var isTerminalSearchVisible = false
    @State var terminalSearchOwnerConfigurationID: String?
    @State var terminalSearchQuery = ""
    @State var terminalSearchCaseSensitive = false
    @State var terminalSearchRegex = false
    @State var terminalSearchWholeWord = false
    @State var terminalSearchHasInvalidRegex = false
    @State var terminalSearchCurrentIndex = 0
    @State var terminalSearchTotalMatches = 0

    // 通用与设置状态
    @State var copiedPath: String?
    @State var hoveredPath: String?
    @State var autoRefreshSettings = AutoRefreshSettings.load()
    @State var settingsDraft = AutoRefreshSettings.load()
    @AppStorage(UpdateConfiguration.automaticCheckDefaultsKey) var autoCheckForUpdates = true
    @State var pendingRoute: MainRoute?
    @State var pendingRouteWorkspaceID: String?
    @State var pendingTerminalFocus: (configuration: ProjectRunConfiguration, exitGridIfNeeded: Bool)?
    @State var isShowingSettingsExitConfirmation = false
    @State var usesForegroundRefreshInterval = NSApplication.shared.isActive

    // 多选、项目与监控筛选状态
    @State var isSelectingProjects = false
    @State var selectedProjectIDs: Set<String> = []
    @State var isSelectingRunConfigurations = false
    @State var selectedRunConfigurationIDs: Set<String> = []
    @State var pendingProjectRemovalIDs: Set<String> = []
    @State var isConfirmingProjectStoreReset = false
    @State var selectedProjectID: String?
    @State var projectDetailWidth: CGFloat? = ManagementSplitPaneLayout.projects.loadStoredDetailWidth()
    @State var projectSearchText = ""
    @State var activeRunsWorkspaceFilterID: String?
    @State var portOccupancyFilter: PortOccupancyFilter = .all
    @State var portSearchText = ""
    @State var runProjectFilterID: String?

    // 弹窗与草稿编辑状态
    @State var runConfigurationEditorPresentation: RunConfigurationEditorPresentation?
    @State var editingRunConfiguration: ProjectRunConfiguration?
    @State var renamingProject: ProjectRecord?
    @State var projectNameDraft = ""
    @State var environmentInjectionProject: ProjectRecord?
    @State var environmentInjectionDraft = ""
    @State var isShowingWorkspaceEditor = false
    @State var renamingWorkspaceID: String?
    @State var workspaceNameDraft = ""
    @State var movingTarget: WorkspaceMoveTarget?
    @State var moveDestinationID = ""
    @State var moveIncludingRelated = true
    @State var moveError: String?
    @State var runConfigurationProjectID: String? = ""
    @State var runConfigurationName = ""
    @State var runConfigurationCommand = ""
    @State var runConfigurationCommandNeedsInitialValue = false
    @State var runConfigurationWorkingDirectory = "."
    @State var runConfigurationWebURL = ""
    @State var runConfigurationAutoOpenWeb = false
    @State var runConfigurationAutoOpenWebDelaySeconds = 2

    // 关联账号状态
    @State var isEditingWorkspaceAccountForm = false
    @State var editingWorkspaceAccountID: String?
    @State var workspaceAccountDraftLabel = ""
    @State var workspaceAccountDraftUsername = ""
    @State var workspaceAccountDraftPassword = ""
    @State var workspaceAccountDraftPasswordVisible = false
    @State var workspaceAccountDraftLoginURL = ""
    @State var workspaceAccountDraftNote = ""
    @State var workspaceAccountDraftIsDefault = false
    @State var workspaceAccountDraftError: String?
    @State var revealedWorkspaceAccountIDs: Set<String> = []
    @State var copiedAccountFeedbackKey: String?
    @State var runConfigurationSaveAttempted = false

    // 运行配置与终端视图状态
    @State var selectedRunConfigurationID: String?
    @State var isRunDetailVisible = true
    @State var runDetailWidth: CGFloat? = ManagementSplitPaneLayout.runConfigurations.loadStoredDetailWidth()
    @AppStorage("runTiledCardsPerRow") var runTiledCardsPerRow = 2
    @State var runTileOrder: [String] = []
    @State var draggingRunConfigurationID: String?
    @State var runTileDropTargetID: String?
    @State var runTileDropAfter = false
    @State var fullscreenRunConfigurationID: String?
    @State var runSearchText = ""
    @State var runStatusFilter = RunListStatusFilter.all

    // 聚焦保护状态（禁止终端抢走输入框与中文 IME 焦点）
    @FocusState var sidebarSearchIsFocused: Bool
    @FocusState var terminalSearchIsFocused: Bool
    @FocusState var runSearchIsFocused: Bool
    @FocusState var focusedCopyPath: String?
    @FocusState var projectSearchIsFocused: Bool
    @FocusState var projectAddIsFocused: Bool
    @FocusState var runConfigurationNameIsFocused: Bool
    @FocusState var portSearchIsFocused: Bool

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

    var body: some View {
        let _ = AppThemePreset.setCurrent(appThemePreset)
        return mainContent
            .onChange(of: projectsModel.document.runConfigurations.map(\.id)) { _, ids in
                let idSet = Set(ids)
                if let ownerID = terminalSearchOwnerConfigurationID, !idSet.contains(ownerID) {
                    closeTerminalLogSearch()
                }
                if let id = selectedRunConfigurationID, !idSet.contains(id) {
                    selectedRunConfigurationID = focusedTerminalConfiguration?.id
                }
                if let secID = secondarySplitConfigurationID, !idSet.contains(secID) {
                    secondarySplitConfigurationID = nil
                }
                if let fsID = fullscreenRunConfigurationID, !idSet.contains(fsID) {
                    fullscreenRunConfigurationID = nil
                    if terminalStageLayout == .grid {
                        closeTerminalLogSearch()
                    }
                }
                directorStackOrder.removeAll { !idSet.contains($0) }
                if let configuration = editingRunConfiguration, !idSet.contains(configuration.id) {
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

    private var mainContentWithLifecycle: some View {
        navigation
            .frame(minWidth: 1020, minHeight: 680)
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
                if selectedRoute == .configurations,
                   !workspaceRunConfigurations.contains(where: { $0.id == selectedRunConfigurationID }) {
                    selectedRunConfigurationID = workspaceRunConfigurations.first?.id
                }
                selectFirstProjectIfNeeded()
                selectFirstRunConfigurationIfNeeded()
            }
            .onChange(of: appAppearance, initial: true) { _, appearance in
                appearance.apply()
                runCoordinator.applyTerminalColorSchemePreference(
                    terminalColorSchemePreference,
                    appAppearance: appearance
                )
            }
            .onChange(of: appThemePreset, initial: true) { _, preset in
                AppThemePreset.setCurrent(preset)
                runCoordinator.applyTerminalColorSchemePreference(
                    terminalColorSchemePreference,
                    appAppearance: appAppearance
                )
            }
            .onChange(of: terminalColorSchemePreference, initial: true) { _, preference in
                runCoordinator.applyTerminalColorSchemePreference(
                    preference,
                    appAppearance: appAppearance
                )
            }
            .onChange(of: terminalFontSize, initial: true) { _, size in
                runCoordinator.applyTerminalFontSize(size)
            }
            .onChange(of: runCoordinator.lastLaunchedEvent) { _, event in
                guard let event else { return }
                handleSilentAutoFocusForLaunchedConfiguration(event.configurationID)
            }
            .onChange(of: appColorScheme) { _, _ in
                runCoordinator.applyTerminalColorSchemePreference(
                    terminalColorSchemePreference,
                    appAppearance: appAppearance
                )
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
                NSApplication.shared.windows
                    .filter { $0.styleMask.contains(.titled) && !($0 is NSPanel) }
                    .forEach { DevEnvAppDelegate.configureMainWindow($0) }
                updateFullScreenState()
                updateRefreshActivity()
                if selectedRunConfigurationID == nil {
                    selectedRunConfigurationID = focusedTerminalConfiguration?.id
                }
                if selectedRoute == .terminalStage || selectedRoute == .activeRuns
                    || selectedRoute == .configurations || selectedRoute == .projects {
                    runCoordinator.refreshProjects()
                }
                if shouldAutoRefreshPorts {
                    runCoordinator.refreshListeningPorts()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in
                isMainWindowFullScreen = true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
                updateFullScreenState()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
                isMainWindowFullScreen = false
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
                updateFullScreenState()
                if let window = notification.object as? NSWindow,
                   window.styleMask.contains(.titled),
                   !(window is NSPanel) {
                    DevEnvAppDelegate.alignTrafficLights(in: window)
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
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in
                updateRefreshActivity()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { _ in
                updateRefreshActivity()
            }
    }

    private var mainContentWithShortcuts: some View {
        mainContentWithLifecycle
            .onReceive(NotificationCenter.default.publisher(for: .devEnvToggleSidebar)) { _ in
                toggleSidebar()
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvToggleInspector)) { _ in
                handleToggleInspectorCommand()
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvFocusSidebarSearch)) { _ in
                handleFocusSidebarSearchCommand()
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvSwitchActiveSession)) { notification in
                handleSwitchActiveSessionCommand(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvStatusBarAction)) { notification in
                handleStatusBarActionCommand(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvFocusSearch)) { _ in
                handleFocusSearchCommand()
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvSearchNext)) { _ in
                handleTerminalSearchStepCommand(forward: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvSearchPrevious)) { _ in
                handleTerminalSearchStepCommand(forward: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvTerminalFontZoomIn)) { _ in
                handleTerminalFontZoomCommand(delta: TerminalFontSettings.step)
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvTerminalFontZoomOut)) { _ in
                handleTerminalFontZoomCommand(delta: -TerminalFontSettings.step)
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvTerminalFontZoomReset)) { _ in
                handleTerminalFontResetCommand()
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvClearTerminal)) { _ in
                handleClearTerminalCommand()
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvScrollTerminalToBottom)) { _ in
                handleScrollTerminalToBottomCommand()
            }
            .onReceive(NotificationCenter.default.publisher(for: .devEnvRefresh)) { _ in
                handleRefreshCommand()
            }
    }

    private var hasBlockingModalSheet: Bool {
        runConfigurationEditorPresentation != nil
            || renamingProject != nil
            || environmentInjectionProject != nil
            || isShowingWorkspaceEditor
            || movingTarget != nil
    }

    private func handleToggleInspectorCommand() {
        guard selectedRoute == .terminalStage,
              terminalStageLayout != .grid,
              !hasBlockingModalSheet else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            isTerminalInspectorVisible.toggle()
        }
    }

    private func handleFocusSidebarSearchCommand() {
        guard !hasBlockingModalSheet else { return }
        if columnVisibility == .detailOnly {
            columnVisibility = .all
        }
        DispatchQueue.main.async { sidebarSearchIsFocused = true }
    }

    private func handleSwitchActiveSessionCommand(_ notification: Notification) {
        guard selectedRoute == .terminalStage,
              !hasBlockingModalSheet,
              !isAnyTextInputFocused,
              ProjectTerminalContainerView.shouldStealFocus(from: NSApp.keyWindow?.firstResponder),
              let index = notification.userInfo?["index"] as? Int else { return }
        let activeItems = crossWorkspaceActiveSessionItems
        guard activeItems.indices.contains(index) else { return }
        focusTerminal(configuration: activeItems[index].configuration, exitGridIfNeeded: true)
    }

    private func handleStatusBarActionCommand(_ notification: Notification) {
        guard let rawAction = notification.userInfo?["action"] as? String,
              let action = DevEnvStatusBarAction(rawValue: rawAction) else { return }
        switch action {
        case .focusTerminal:
            handleDirectFocusTerminalNotification(notification)
        case .open:
            if let configurationID = notification.userInfo?["configurationID"] as? String,
               let configuration = runCoordinator.runConfigurations().first(where: { $0.id == configurationID }) {
                let detailTab = notification.userInfo?["detailTab"] as? String ?? "终端"
                if detailTab == "详情" {
                    if selectWorkspaceForRun(configurationID) {
                        clearTerminalLogSearchState()
                        selectedRunConfigurationID = configurationID
                        isRunDetailVisible = true
                        selectRoute(.configurations)
                    }
                } else {
                    focusTerminal(configuration: configuration, exitGridIfNeeded: true)
                    if notification.userInfo?["openInspector"] as? Bool == true {
                        isTerminalInspectorVisible = true
                    }
                }
            }
        case .showRuns:
            selectRoute(.terminalStage)
        case .openRoute:
            if let rawRoute = notification.userInfo?["route"] as? String,
               let route = MainRoute(rawValue: rawRoute) {
                let workspaceID = notification.userInfo?["workspaceID"] as? String
                requestRoute(route, workspaceID: workspaceID)
            }
        }
    }

    private func handleDirectFocusTerminalNotification(_ notification: Notification) {
        guard let configurationID = notification.userInfo?["configurationID"] as? String,
              let configuration = runCoordinator.runConfigurations().first(where: { $0.id == configurationID }) else {
            return
        }
        focusTerminal(configuration: configuration, exitGridIfNeeded: true)
        if notification.userInfo?["openInspector"] as? Bool == true {
            isTerminalInspectorVisible = true
        }
    }

    /// DEC-001: A / REV-001：当 CLI/外部启动新服务且主窗口当前全部可见舞台槽位均处于空/未启动非异常态时，静默切入该终端（不抢占系统焦点）。
    private func handleSilentAutoFocusForLaunchedConfiguration(_ configurationID: String) {
        guard !hasBlockingModalSheet,
              let launched = runCoordinator.runConfigurations().first(where: { $0.id == configurationID }) else {
            return
        }
        let visibleIDs = visibleStageConfigurationIDs
        let isLiveOrFailed: (String) -> Bool = { id in
            guard let session = runCoordinator.session(for: id) else { return false }
            return session.state.isLive || session.failureMessage != nil
        }
        let hasAnyLiveOrFailedVisible = visibleIDs.contains(where: isLiveOrFailed)
        let fullscreenIsLiveOrFailed = fullscreenRunConfigurationID.map(isLiveOrFailed) ?? false

        guard TerminalAutoFocusOnLaunchPolicy.shouldSilentlyFocusLaunchedTerminal(
            selectedRoute: selectedRoute,
            terminalStageLayout: terminalStageLayout,
            visibleStageConfigurationIDs: visibleIDs,
            hasAnyLiveOrFailedVisibleTerminal: hasAnyLiveOrFailedVisible,
            fullscreenConfigurationID: fullscreenRunConfigurationID,
            fullscreenIsLiveOrFailed: fullscreenIsLiveOrFailed,
            launchedConfigurationID: configurationID
        ) else {
            return
        }
        applyTerminalFocus(configuration: launched, exitGridIfNeeded: false)
    }

    private var visibleStageConfigurationIDs: [String] {
        switch terminalStageLayout {
        case .single:
            return [focusedTerminalConfiguration?.id].compactMap { $0 }
        case .split:
            let assignment = currentSplitAssignment
            return [assignment.primaryID, assignment.secondaryID].compactMap { $0 }
        case .director:
            let assignment = currentDirectorAssignment
            return [assignment.masterID].compactMap { $0 } + assignment.stackIDs
        case .grid:
            return stageGridConfigurations.map(\.id)
        }
    }

    private var liveTerminalViewsByConfigurationID: [String: NSView] {
        var views: [String: NSView] = [:]
        for (configID, session) in runCoordinator.sessions where session.hasTerminal {
            views[configID] = session.terminalView
        }
        return views
    }

    private func handleFocusSearchCommand() {
        guard !hasBlockingModalSheet else { return }
        switch selectedRoute {
        case .terminalStage:
            if terminalStageLayout == .grid, fullscreenRunConfigurationID == nil {
                if columnVisibility == .detailOnly {
                    columnVisibility = .all
                }
                DispatchQueue.main.async { sidebarSearchIsFocused = true }
            } else {
                openTerminalLogSearch()
            }
        case .configurations:
            runSearchIsFocused = true
        case .projects:
            projectSearchIsFocused = true
        case .portOccupancy:
            portSearchIsFocused = true
        default:
            break
        }
    }

    private func handleTerminalSearchStepCommand(forward: Bool) {
        let hasTerminal = activeStageConfiguration
            .flatMap { runCoordinator.session(for: $0.id)?.hasTerminal } ?? false
        guard selectedRoute == .terminalStage,
              !hasBlockingModalSheet,
              TerminalStageSearchPolicy.canSearchTerminalLogs(
                  layout: terminalStageLayout,
                  fullscreenConfigurationID: fullscreenRunConfigurationID,
                  hasTerminal: hasTerminal
              ) else { return }
        if !isTerminalSearchVisible {
            openTerminalLogSearch()
            return
        }
        performTerminalLogSearch(forward: forward)
    }

    private func handleTerminalFontZoomCommand(delta: Double) {
        guard selectedRoute == .terminalStage, !hasBlockingModalSheet else { return }
        let updated = delta > 0
            ? TerminalFontSettings.zoomedIn(from: terminalFontSize)
            : TerminalFontSettings.zoomedOut(from: terminalFontSize)
        terminalFontSize = updated
    }

    private func handleTerminalFontResetCommand() {
        guard selectedRoute == .terminalStage, !hasBlockingModalSheet else { return }
        terminalFontSize = TerminalFontSettings.defaultSize
    }

    private func handleClearTerminalCommand() {
        let firstResponder = NSApp.keyWindow?.firstResponder
        guard selectedRoute == .terminalStage,
              !hasBlockingModalSheet,
              !isAnyTextInputFocused,
              ProjectTerminalContainerView.shouldStealFocus(from: firstResponder),
              let targetID = TerminalFocusedCommandTarget.resolveConfigurationID(
                  firstResponder: firstResponder,
                  terminalViewsByConfigurationID: liveTerminalViewsByConfigurationID,
                  layout: terminalStageLayout,
                  fullscreenConfigurationID: fullscreenRunConfigurationID,
                  activeStageConfigurationID: activeStageConfiguration?.id
              ),
              runCoordinator.session(for: targetID)?.hasTerminal == true else { return }
        if terminalSearchOwnerConfigurationID == targetID {
            clearTerminalLogSearchState()
        }
        runCoordinator.clearTerminal(configurationID: targetID)
    }

    private func handleScrollTerminalToBottomCommand() {
        let firstResponder = NSApp.keyWindow?.firstResponder
        guard selectedRoute == .terminalStage,
              !hasBlockingModalSheet,
              !isAnyTextInputFocused,
              ProjectTerminalContainerView.shouldStealFocus(from: firstResponder),
              let targetID = TerminalFocusedCommandTarget.resolveConfigurationID(
                  firstResponder: firstResponder,
                  terminalViewsByConfigurationID: liveTerminalViewsByConfigurationID,
                  layout: terminalStageLayout,
                  fullscreenConfigurationID: fullscreenRunConfigurationID,
                  activeStageConfigurationID: activeStageConfiguration?.id
              ),
              let session = runCoordinator.session(for: targetID),
              session.hasTerminal else { return }
        session.scrollToBottomAndUnlock()
    }

    private func handleRefreshCommand() {
        guard !hasBlockingModalSheet else { return }
        refreshCurrentRoute()
    }

    private var mainContent: some View {
        mainContentWithShortcuts
            .sheet(isPresented: $isShowingSettingsExitConfirmation, onDismiss: {
                pendingRoute = nil
                pendingRouteWorkspaceID = nil
                pendingTerminalFocus = nil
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

    private var navigation: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            workspaceTreeSidebar
                .ignoresSafeArea(.container, edges: .top)
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 224, ideal: 244, max: 280)
        } detail: {
            populatedRoute(selectedRoute)
                .ignoresSafeArea(.container, edges: .top)
        }
        .navigationTitle("")
        .background(AppTheme.canvas)
    }

    @ViewBuilder
    private func populatedRoute(_ route: MainRoute) -> some View {
        switch route {
        case .terminalStage:
            terminalStageView
        case .configurations:
            VStack(spacing: 0) {
                workspaceNavigation
                if runCoordinator.activeDeletion != nil {
                    activeDeletionBanner
                }
                if projectsModel.document.workspaces.isEmpty {
                    ContentUnavailableView("暂无工作区", systemImage: "folder", description: Text("点击“新建工作区”开始添加项目或运行配置。"))
                } else {
                    runsPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .projects:
            VStack(spacing: 0) {
                workspaceNavigation
                if runCoordinator.activeDeletion != nil {
                    activeDeletionBanner
                }
                if projectsModel.document.workspaces.isEmpty {
                    ContentUnavailableView("暂无工作区", systemImage: "folder", description: Text("点击“新建工作区”开始添加项目或运行配置。"))
                } else {
                    projectsPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .accounts:
            VStack(spacing: 0) {
                workspaceNavigation
                if runCoordinator.activeDeletion != nil {
                    activeDeletionBanner
                }
                if projectsModel.document.workspaces.isEmpty {
                    ContentUnavailableView("暂无工作区", systemImage: "folder", description: Text("点击“新建工作区”开始添加项目或运行配置。"))
                } else {
                    workspaceAccountsPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .activeRuns:
            activeRunsPage
        case .portOccupancy:
            portOccupancyPage
        case .settings:
            settingsPageView
        }
    }

    func topBarLeadingPadding(base: CGFloat = 14) -> CGFloat {
        WindowChromeLayout.topBarLeadingPadding(
            isDetailOnly: columnVisibility == .detailOnly,
            isFullScreen: isMainWindowFullScreen,
            baseLeading: base
        )
    }

    func updateFullScreenState() {
        isMainWindowFullScreen = NSApplication.shared.windows.contains { window in
            window.styleMask.contains(.titled)
                && !(window is NSPanel)
                && window.styleMask.contains(.fullScreen)
        }
    }

    var sidebarExpandTopBarButton: some View {
        Button {
            toggleSidebar()
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .blocksWindowFillDoubleClick()
        .help("展开侧边栏 (⌘\\)")
        .accessibilityLabel("展开侧边栏")
    }

    var returnToTerminalTopBarButton: some View {
        Button {
            requestRoute(.terminalStage)
        } label: {
            Label("返回终端", systemImage: "terminal")
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 9)
                .frame(height: 27)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .blocksWindowFillDoubleClick()
        .help("返回终端舞台查看活跃会话")
    }

    /// 管理页顶栏页面标题（DEC-003 / DEC-004）：
    /// 侧栏展开态展示纯静态标题（与侧栏单一真源路由零重复）；侧栏折叠态升级为分组下拉切换器，一步直达全部 6 个管理页。
    @ViewBuilder
    func managementPageTitle(_ route: MainRoute) -> some View {
        if ManagementTopBarNavigation.showsCollapsedRouteSwitcher(
            for: route,
            isSidebarCollapsed: columnVisibility == .detailOnly
        ) {
            Menu {
                ForEach(ManagementTopBarNavigation.routeGroups) { group in
                    Section(group.title) {
                        ForEach(group.routes, id: \.self) { targetRoute in
                            Button {
                                requestRoute(targetRoute)
                            } label: {
                                Label(
                                    targetRoute.title,
                                    systemImage: targetRoute == selectedRoute ? "checkmark" : targetRoute.systemImage
                                )
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(route.title)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 27)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .blocksWindowFillDoubleClick()
            .help("切换管理视图")
            .accessibilityLabel("切换管理视图，当前：\(route.title)")
        } else {
            Text(route.title)
                .font(.system(size: 13.5, weight: .bold))
                .lineLimit(1)
                .fixedSize()
        }
    }

    /// 统一 46pt 管理页顶栏骨架（对齐方案 T1 终端舞台顶栏高度、发丝分隔线与折叠交通灯安全边距）。
    func managementTopBar<Leading: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 10) {
            if columnVisibility == .detailOnly {
                sidebarExpandTopBarButton
            }
            HStack(spacing: 8) {
                leading()
            }
            .blocksWindowFillDoubleClick()
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                trailing()
            }
            .blocksWindowFillDoubleClick()
        }
        .padding(.leading, topBarLeadingPadding(base: 14))
        .padding(.trailing, 14)
        .frame(height: 46)
        .background(AppTheme.toolbar)
        .overlay(alignment: .bottom) { Divider().opacity(0.45) }
    }

    var shouldAutoRefreshPorts: Bool {
        PortAutoRefreshPolicy.shouldPoll(
            hasActivePortTrackingSessions: runCoordinator.hasActivePortTrackingSessions,
            isPortOccupancyPageVisible: selectedRoute == .portOccupancy
        )
    }

    var autoRefreshSchedule: AutoRefreshSchedule {
        AutoRefreshSchedule(
            isEnabled: autoRefreshSettings.isEnabled,
            seconds: Int(autoRefreshSettings.interval(isActive: usesForegroundRefreshInterval)),
            shouldPoll: shouldAutoRefreshPorts
        )
    }

    func refreshDynamicPortsIfNeeded() {
        guard shouldAutoRefreshPorts else { return }
        runCoordinator.refreshListeningPorts()
    }

    func refreshCurrentRoute() {
        switch selectedRoute {
        case .terminalStage, .configurations, .projects, .accounts, .activeRuns:
            runCoordinator.refreshProjects()
            if runCoordinator.hasActivePortTrackingSessions {
                runCoordinator.refreshListeningPorts(force: true)
            }
        case .portOccupancy:
            runCoordinator.refreshListeningPorts(force: true)
        case .settings:
            skillController.refresh()
        }
    }

    func requestRoute(_ route: MainRoute, workspaceID: String? = nil) {
        let decision = RouteWorkspaceTransition.resolve(
            currentRoute: selectedRoute,
            hasUnsavedSettings: settingsDraft != autoRefreshSettings,
            targetRoute: route,
            targetWorkspaceID: workspaceID
        )
        switch decision {
        case let .promptUnsavedSettings(pendingRoute, pendingWorkspaceID):
            self.pendingRoute = pendingRoute
            self.pendingRouteWorkspaceID = pendingWorkspaceID
            isShowingSettingsExitConfirmation = true
        case let .applyImmediately(targetRoute, targetWorkspaceID, routeChanged):
            if let targetWorkspaceID {
                _ = projectsModel.selectWorkspace(targetWorkspaceID)
            }
            if routeChanged {
                selectRoute(targetRoute)
            }
        }
    }

    func selectRoute(_ route: MainRoute) {
        let previousRoute = selectedRoute
        if previousRoute == .accounts, route != .accounts {
            revealedWorkspaceAccountIDs.removeAll()
            resetWorkspaceAccountDraft()
        }
        if route != .terminalStage {
            isShowingAccountQuickPopover = false
            clearTerminalLogSearchState()
            fullscreenRunConfigurationID = nil
        }
        selectedRoute = route
        if route == .projects, previousRoute != .projects {
            projectsModel.refreshProjects()
            DispatchQueue.main.async { projectSearchIsFocused = true }
        }
        if route == .configurations, previousRoute != .configurations {
            runCoordinator.refreshProjects()
        }
        if route == .activeRuns, previousRoute != .activeRuns {
            runCoordinator.refreshProjects()
            if runCoordinator.hasActivePortTrackingSessions {
                runCoordinator.refreshListeningPorts()
            }
        }
        if route == .portOccupancy, previousRoute != .portOccupancy {
            runCoordinator.refreshListeningPorts()
        }
        if route == .settings {
            settingsDraft = autoRefreshSettings
            skillController.refresh()
        }
    }

    var resolvedTerminalColorScheme: ColorScheme {
        terminalColorSchemePreference.resolvedColorScheme(appColorScheme: appColorScheme)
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
}
