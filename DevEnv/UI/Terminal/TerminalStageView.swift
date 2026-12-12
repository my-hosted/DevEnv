import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension ContentView {
    /// 终端舞台当前展示的目标运行配置（优先使用选中项，否则解析最近活跃会话或首个配置）。
    var focusedTerminalConfiguration: ProjectRunConfiguration? {
        let allConfigs = runCoordinator.runConfigurations()
        guard let targetID = WorkspaceTreeProjection.resolveFocusedConfigurationID(
            currentSelection: selectedRunConfigurationID,
            currentWorkspaceID: projectsModel.currentWorkspace.id,
            allConfigurations: allConfigs,
            isLiveOrFailed: { id in
                guard let session = runCoordinator.session(for: id) else { return false }
                return session.state.isLive || session.failureMessage != nil
            }
        ) else {
            return nil
        }
        return allConfigs.first { $0.id == targetID }
    }

    /// 跨工作区活跃/异常会话（供底部活跃会话秒切条使用）。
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

    /// 网格模式下展示的配置集合（优先展示当前工作区所有配置，按用户拖拽顺序排列）。
    var stageGridConfigurations: [ProjectRunConfiguration] {
        let base = runCoordinator.activeConfigurationsFirst(
            runCoordinator.runConfigurations(workspaceID: projectsModel.currentWorkspace.id)
        )
        return RunTileOrder.arrange(base, storedOrder: runTileOrder)
    }

    var terminalStageView: some View {
        VStack(spacing: 0) {
            if runCoordinator.activeDeletion != nil {
                activeDeletionBanner
            }
            if let storageError = projectsModel.storageError {
                runStorageErrorView(storageError)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if terminalStageLayout == .grid {
                terminalStageGridContent
            } else {
                terminalStageSingleContent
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
            hoveredRunTileConfigurationID = nil
            fullscreenRunConfigurationID = nil
        }
        .onChange(of: workspaceRunConfigurationIDs) { _, ids in
            let existing = Set(ids)
            let pruned = RunTileOrder.pruning(runTileOrder, to: existing)
            if pruned != runTileOrder {
                runTileOrder = pruned
                persistRunTileOrder()
            }
            if let fullscreenRunConfigurationID, !existing.contains(fullscreenRunConfigurationID) {
                self.fullscreenRunConfigurationID = nil
            }
        }
    }

    // MARK: - 单屏专注终端态

    @ViewBuilder
    private var terminalStageSingleContent: some View {
        if let configuration = focusedTerminalConfiguration {
            VStack(spacing: 0) {
                terminalStageSingleHeader(configuration)
                Divider().opacity(0.4)

                // 纯净深炭高对比终端画布（浅/深色外框下均强制暗色配色，确保 Rust Logo 与控件高对比）
                VStack(spacing: 0) {
                    if let failure = runCoordinator.session(for: configuration.id)?.failureMessage {
                        terminalFailureInlineBanner(configuration: configuration, message: failure)
                    }
                    terminalStageCanvas(configuration)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(AppTheme.terminalCanvas)
                .environment(\.colorScheme, .dark)

                Divider().opacity(0.4)
                terminalStageSessionStrip(focusedConfiguration: configuration)
                    .environment(\.colorScheme, .dark)
            }
        } else {
            terminalStageEmptyWorkspaceView(showsHeader: true)
        }
    }

    private func terminalStageSingleHeader(_ configuration: ProjectRunConfiguration) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let terminal = session?.terminalView as? AdaptiveProjectRunTerminalView
        let hasOutput = session?.hasTerminal == true
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let canStart = state.canStart && configuration.isEnabled && !projectUnavailable
        let canStop = state.isLive && session?.isClosing != true
        let canRestart = configuration.isEnabled && state.canRestart && session?.isClosing != true && !projectUnavailable
        let ports = runListeningPorts(configuration)
        let workspaceName = projectsModel.document.workspaces.first(where: { $0.id == configuration.workspaceID })?.name

        return HStack(spacing: 8) {
            if columnVisibility == .detailOnly {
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

            runConfigurationLogo(configuration, size: 24)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 7) {
                    Text(configuration.name)
                        .font(.system(size: 13.5, weight: .bold))
                        .lineLimit(1)
                    projectRunStatusBadge(state, isEnabled: configuration.isEnabled)
                    if let webURL = configuration.webURL, !webURL.isEmpty {
                        Button {
                            _ = runCoordinator.openWebPage(for: configuration)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "globe")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(ports.first.map { ":\($0)" } ?? "打开网页")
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
                        Text(":\(firstPort)")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(AppTheme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(AppTheme.accent.opacity(0.10), in: Capsule())
                    }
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

            // 核心生命周期控制
            HStack(spacing: 8) {
                if state.isLive {
                    Button {
                        runCoordinator.stopOrCloseTerminal(configurationID: configuration.id)
                    } label: {
                        Label(state.stopActionTitle, systemImage: state.stopActionSymbol)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(AppTheme.statusError)
                            .padding(.horizontal, 9)
                            .frame(height: 27)
                            .background(AppTheme.statusError.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.statusError.opacity(0.24)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canStop)
                    .help(state == .ready ? "关闭终端" : "发送 Ctrl+C 停止命令并保留交互终端")
                } else {
                    Button {
                        run(configuration, project: project)
                    } label: {
                        Label("启动", systemImage: "play.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 27)
                            .background(AppTheme.accentProminent, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canStart)
                    .help("启动运行配置")
                }

                stageHeaderIconButton(
                    systemImage: "arrow.clockwise",
                    help: "重启运行配置",
                    accessibilityLabel: "重启 \(configuration.name)",
                    disabled: !canRestart
                ) {
                    runCoordinator.restart(configuration, project: project)
                }

                Divider().frame(height: 16).opacity(0.5)

                stageHeaderIconButton(
                    systemImage: "doc.on.doc",
                    help: "复制全部终端输出（有选中内容时复制选中）",
                    accessibilityLabel: "复制终端输出",
                    disabled: !hasOutput || terminal == nil
                ) {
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

                stageHeaderIconButton(
                    systemImage: "trash",
                    help: "清空终端输出",
                    accessibilityLabel: "清空终端输出",
                    disabled: !hasOutput
                ) {
                    runCoordinator.clearTerminal(configurationID: configuration.id)
                }

                if hasOutput {
                    stageHeaderIconButton(
                        systemImage: "xmark",
                        help: "关闭终端会话",
                        accessibilityLabel: "关闭终端会话",
                        disabled: false
                    ) {
                        runCoordinator.closeTerminal(configurationID: configuration.id)
                    }
                }

                Menu {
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
                .help("更多配置操作")
                .accessibilityLabel("\(configuration.name) 的更多操作")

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

    private func terminalFailureInlineBanner(configuration: ProjectRunConfiguration, message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.statusError)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.92))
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
    private func terminalStageCanvas(_ configuration: ProjectRunConfiguration) -> some View {
        let session = runCoordinator.session(for: configuration.id)
        let hasOutput = session?.hasTerminal == true
        let project = configuration.associatedProject(in: projectsModel.records)
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let isAnySearchFocused = sidebarSearchIsFocused || runSearchIsFocused || projectSearchIsFocused || portSearchIsFocused

        if let session, hasOutput {
            ProjectTerminalView(terminalView: session.terminalView, autoFocus: !isAnySearchFocused)
                .id(configuration.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("运行配置 \(configuration.name) 的终端")
        } else {
            VStack(spacing: 14) {
                runConfigurationLogo(configuration, size: 46)
                Text(configuration.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Text(configuration.command)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text("终端会话尚未启动。点击「启动运行」执行配置命令，或直接打开空闲交互终端。")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.54))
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
                            .foregroundStyle(.white.opacity(0.48))
                    } else {
                        ForEach(activeItems) { item in
                            terminalSessionStripPill(
                                item: item,
                                isSelected: item.configuration.id == focusedConfiguration.id
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().frame(height: 14).overlay(Color.white.opacity(0.16))

            HStack(spacing: 10) {
                if state == .running, let startedAt = session?.startedAt {
                    Text(startedAt, style: .timer)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.75))
                } else {
                    Text(focusedConfiguration.isEnabled ? state.statusTitle : "已禁用")
                        .foregroundStyle(.white.opacity(0.55))
                }
                if state.isLive, let bytes = session?.physicalMemoryBytes {
                    Text(byteCount(bytes))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.65))
                }
                if let exitCode = session?.lastExitCode {
                    Text("exit \(exitCode)")
                        .monospacedDigit()
                        .foregroundStyle(exitCode == 0 ? .white.opacity(0.5) : AppTheme.statusError)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(AppTheme.terminalFooter)
    }

    private func terminalSessionStripPill(item: ActiveRunMonitorItem, isSelected: Bool) -> some View {
        let firstPort = item.bindings?.map(\.port).min()
        let showsWorkspaceTag = item.configuration.workspaceID != projectsModel.currentWorkspace.id
        return Button {
            focusTerminal(configuration: item.configuration, exitGridIfNeeded: true)
        } label: {
            HStack(spacing: 5) {
                runConfigurationLogo(item.configuration, size: 14)
                Text(item.configuration.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(item.hasFailure ? AppTheme.statusError : (isSelected ? .white : .white.opacity(0.78)))
                    .lineLimit(1)
                if showsWorkspaceTag {
                    Text(item.workspaceName)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
                }
                if item.hasFailure {
                    Circle().fill(AppTheme.statusError).frame(width: 5.5, height: 5.5)
                } else if let firstPort {
                    Text(":\(firstPort)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AppTheme.accent)
                } else if item.session.state == .ready {
                    Circle().fill(AppTheme.statusReady).frame(width: 5.5, height: 5.5)
                } else if item.session.state == .running {
                    Circle().fill(AppTheme.statusRunning).frame(width: 5.5, height: 5.5)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                isSelected ? AppTheme.accent.opacity(0.20) : Color.white.opacity(0.05),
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

    // MARK: - 网格巡检终端态（对齐 t1-tree-grid）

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

            if let fullscreenConfig = fullscreenStageGridConfiguration(in: gridConfigs) {
                stageGridFullscreenCard(fullscreenConfig)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.canvas)
            } else if gridConfigs.isEmpty {
                terminalStageEmptyWorkspaceView(showsHeader: false)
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
                    Text("共 \(gridConfigs.count) 个终端卡片")
                        .foregroundStyle(.white.opacity(0.75))
                }
                Text("点击卡片右上放大按钮可原地全屏，拖动卡片头可调整顺序")
                    .foregroundStyle(.white.opacity(0.48))
                Spacer(minLength: 4)
                Text(localControlController.isListening ? "AI Local Control 监听中" : "Local Control 未监听")
                    .foregroundStyle(.white.opacity(0.55))
            }
            .font(.system(size: 11, design: .monospaced))
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(AppTheme.terminalFooter)
            .environment(\.colorScheme, .dark)
        }
    }

    private func terminalStageGridHeader(
        configurations: [ProjectRunConfiguration],
        runningCount: Int,
        readyCount: Int,
        failedCount: Int
    ) -> some View {
        let startCount = runCoordinator.batchStartCandidates(in: configurations).count
        let closesTerminals = runCoordinator.canCloseBatch(in: configurations)

        return HStack(spacing: 8) {
            if columnVisibility == .detailOnly {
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

            Text("\(projectsModel.currentWorkspace.name) · 实时终端巡检")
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
                runTiledColumnStepper

                Button {
                    guard runCoordinator.canStartBatch(in: configurations) else { return }
                    runCoordinator.startBatch(in: configurations)
                } label: {
                    Label(startCount > 1 ? "启动未运行 (\(startCount))" : "启动未运行", systemImage: "play.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
                }
                .buttonStyle(.plain)
                .disabled(startCount == 0)

                Button {
                    runCoordinator.stopBatch(in: configurations, closeReadyTerminals: true)
                } label: {
                    Label(closesTerminals ? "全部关闭" : "全部停止", systemImage: closesTerminals ? "xmark" : "stop.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(AppTheme.statusError)
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                        .background(AppTheme.statusError.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.statusError.opacity(0.24)))
                }
                .buttonStyle(.plain)
                .disabled(!runCoordinator.canStopBatch(in: configurations))

                terminalStageLayoutPicker
            }
            .blocksWindowFillDoubleClick()
        }
        .padding(.leading, topBarLeadingPadding(base: 14))
        .padding(.trailing, 14)
        .frame(height: 46)
        .background(AppTheme.toolbar)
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
                expandedElsewhere: false,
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
        .environment(\.colorScheme, .dark)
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
            runTileCardTerminal(
                configuration,
                session: session,
                hasOutput: hasOutput,
                expandedElsewhere: false,
                autoFocus: !sidebarSearchIsFocused && !runSearchIsFocused
            )
        }
        .background(AppTheme.terminalCardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(hasFailure ? AppTheme.statusError.opacity(0.65) : AppTheme.terminalBorder)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .onExitCommand { fullscreenRunConfigurationID = nil }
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
        let isClosing = session?.isClosing == true
        let canStart = state.canStart && configuration.isEnabled && !projectUnavailable
        let canStop = state.isLive && !isClosing
        let canRestart = state.canRestart && configuration.isEnabled && !projectUnavailable && !isClosing
        let ports = runListeningPorts(configuration)

        return HStack(spacing: 7) {
            if !fullscreen {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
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
                .foregroundStyle(hasFailure ? Color(red: 1, green: 0.88, blue: 0.88) : .white)
                .lineLimit(1)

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
                    Text(":\(firstPort)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AppTheme.accent)
                } else if state == .ready {
                    Text("终端就绪")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(AppTheme.statusReady)
                }
            }

            Spacer(minLength: 4)

            if configuration.webURL?.isEmpty == false {
                stageDarkIconButton("globe", tint: AppTheme.accent, disabled: !runCoordinator.canOpenWebPage(for: configuration), help: "打开网页") {
                    _ = runCoordinator.openWebPage(for: configuration)
                }
            }
            if state.isLive {
                stageDarkIconButton(state.stopActionSymbol, tint: AppTheme.statusError, disabled: !canStop, help: state == .ready ? "关闭终端" : "停止运行") {
                    runCoordinator.stopOrCloseTerminal(configurationID: configuration.id)
                }
            } else {
                stageDarkIconButton("play.fill", tint: AppTheme.statusRunning, disabled: !canStart, help: "启动运行") {
                    run(configuration, project: project)
                }
            }
            if cardWidth >= 320 || fullscreen {
                stageDarkIconButton("arrow.clockwise", tint: .white.opacity(0.78), disabled: !canRestart, help: "重启") {
                    runCoordinator.restart(configuration, project: project)
                }
            }
            stageDarkIconButton(
                fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                tint: .white.opacity(0.78),
                disabled: false,
                help: fullscreen ? "退出全屏" : "放大此终端"
            ) {
                toggleRunTileFullscreen(configuration)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(hasFailure ? Color(red: 0.35, green: 0.11, blue: 0.13) : AppTheme.terminalHeader)
    }

    private func stageDarkIconButton(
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
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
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
                        setTerminalStageLayout(mode)
                    }
                } label: {
                    Label(mode.title, systemImage: mode.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : .secondary)
                        .padding(.horizontal, 8)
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
                    Text("终端舞台")
                        .font(.system(size: 13.5, weight: .bold))
                    Spacer()
                    Button(action: beginCreatingRunConfiguration) {
                        Label("新建运行配置", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .blocksWindowFillDoubleClick()
                    .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
                }
                .padding(.leading, topBarLeadingPadding(base: 14))
                .padding(.trailing, 14)
                .frame(height: 46)
                .background(AppTheme.toolbar)

                Divider().opacity(0.45)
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
