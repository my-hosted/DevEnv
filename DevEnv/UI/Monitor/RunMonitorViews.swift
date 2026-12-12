import AppKit
import SwiftUI

extension ContentView {
    var activeRunsPage: some View {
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
        let hasRunningSessions = items.contains { $0.session.state == .running }

        return VStack(spacing: 0) {
            activeRunsTopBar(liveCount: liveCount, failedCount: failedItems.count)

            if !failedItems.isEmpty {
                activeRunsFailureBanner(failedItems)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }

            if hasRunningSessions {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    activeRunsTableContainer(items, now: context.date)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                activeRunsTableContainer(items, now: .now)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .background(AppTheme.canvas)
    }

    func activeRunsTopBar(liveCount: Int, failedCount: Int) -> some View {
        let isRefreshing = projectsModel.isRefreshingProjects || runCoordinator.isRefreshingListeningPorts
        return managementTopBar {
            Text("全部运行中")
                .font(.system(size: 13.5, weight: .bold))
            if liveCount > 0 {
                Text("\(liveCount) 运行中")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.statusRunning)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(AppTheme.statusRunning.opacity(0.14), in: Capsule())
            }
            if failedCount > 0 {
                Text("\(failedCount) 异常")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.statusError)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(AppTheme.statusError.opacity(0.14), in: Capsule())
            }
            if let lastPortScanAt = runCoordinator.lastPortScanAt {
                Text("端口刷新于 \(formatted(lastPortScanAt))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } trailing: {
            Picker("所属工作区", selection: $activeRunsWorkspaceFilterID) {
                Text("全部工作区").tag(nil as String?)
                ForEach(projectsModel.document.workspaces) { workspace in
                    Text(workspace.name).tag(Optional(workspace.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 136)
            .controlSize(.small)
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
                Group {
                    if isRefreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 27, height: 27)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
            }
            .buttonStyle(.plain)
            .disabled(isRefreshing)
            .help("刷新运行会话与端口状态")
            .accessibilityLabel("刷新运行会话")

            returnToTerminalTopBarButton
        }
    }

    func activeRunsFailureBanner(_ failedItems: [ActiveRunMonitorItem]) -> some View {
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

    func activeRunsFailureBannerRow(_ item: ActiveRunMonitorItem) -> some View {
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

    func activeRunsTableContainer(_ runs: [ActiveRunMonitorItem], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if runs.isEmpty {
                ContentUnavailableView {
                    Label(
                        activeRunsWorkspaceFilterID == nil ? "当前没有运行会话" : "此工作区没有运行会话",
                        systemImage: "waveform.path.ecg"
                    )
                } description: {
                    Text("在工作区启动运行配置后，会在这里统一监控状态、端口与内存占用。")
                } actions: {
                    Button("前往终端舞台") {
                        if let workspaceID = activeRunsWorkspaceFilterID {
                            _ = projectsModel.selectWorkspace(workspaceID)
                        }
                        selectRoute(.terminalStage)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                GeometryReader { geometry in
                    let columns = ActiveRunTableColumns(availableWidth: geometry.size.width)
                    VStack(spacing: 0) {
                        activeRunTableHeader(columns)
                        Divider().opacity(0.45)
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
        .background(AppTheme.cardSurface)
    }

    func activeRunTableHeader(_ columns: ActiveRunTableColumns) -> some View {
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

    func activeRunRow(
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
                    if run.session.state.isLive {
                        TimelineView(.periodic(from: .now, by: 2)) { _ in
                            Text(activeRunMemoryText(run))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(width: columns.memory)
                        }
                    } else {
                        Text("—")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: columns.memory)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 58)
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
        .padding(.vertical, run.hasFailure ? 5 : 0)
        .frame(maxWidth: .infinity, minHeight: 58)
        .background(run.hasFailure ? AppTheme.statusError.opacity(0.05) : Color.clear)
        .overlay(alignment: .bottom) { Divider().opacity(0.45) }
    }

    func activeRunProjectCell(_ run: ActiveRunMonitorItem) -> some View {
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

    func activeRunConfigurationCell(_ run: ActiveRunMonitorItem) -> some View {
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

    func activeRunStatusBadge(_ state: ProjectRunSessionState, tint: Color) -> some View {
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

    func openActiveRun(_ run: ActiveRunMonitorItem) {
        openManagedRun(run.configuration)
    }

    func openManagedRun(_ configuration: ProjectRunConfiguration) {
        guard selectWorkspaceForRun(configuration.id) else { return }
        focusTerminal(configuration: configuration, exitGridIfNeeded: true)
    }

    // MARK: - 端口占用

    var portOccupancyPage: some View {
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

        return VStack(spacing: 0) {
            portOccupancyTopBar(
                totalCount: allRows.count,
                managedCount: managedCount,
                externalCount: externalCount
            )

            portOccupancyToolbar(
                totalCount: allRows.count,
                managedCount: managedCount,
                externalCount: externalCount
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(AppTheme.cardSurface)
            .overlay(alignment: .bottom) { Divider().opacity(0.45) }

            if let error = runCoordinator.portScanError {
                portScanErrorBanner(error)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            }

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
                        LazyVStack(spacing: 0) {
                            ForEach(visibleRows) { row in
                                portOccupancyRow(row)
                            }
                        }
                    }
                    .background(AppTheme.cardSurface)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(AppTheme.canvas)
    }

    func portOccupancyTopBar(totalCount: Int, managedCount: Int, externalCount: Int) -> some View {
        managementTopBar {
            Text("端口占用")
                .font(.system(size: 13.5, weight: .bold))
            if runCoordinator.liveListeners != nil {
                Text("\(managedCount) 托管 · \(externalCount) 外部")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(AppTheme.innerCard, in: Capsule())
            }
            Text(runCoordinator.lastPortScanAt.map { "刷新于 \(formatted($0))" } ?? "尚未刷新")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } trailing: {
            Button {
                runCoordinator.refreshListeningPorts(force: true)
            } label: {
                Group {
                    if runCoordinator.isRefreshingListeningPorts {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 27, height: 27)
                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.border))
            }
            .buttonStyle(.plain)
            .disabled(runCoordinator.isRefreshingListeningPorts)
            .help("刷新 TCP 监听端口")
            .accessibilityLabel("刷新端口占用")

            returnToTerminalTopBarButton
        }
    }

    func portScanErrorBanner(_ error: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(AppTheme.statusWarning)
            VStack(alignment: .leading, spacing: 2) {
                Text(runCoordinator.liveListeners != nil ? "端口扫描失败，继续显示上次结果" : "端口扫描失败")
                    .font(.system(size: 12.5, weight: .semibold))
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("重试") {
                runCoordinator.refreshListeningPorts(force: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(runCoordinator.isRefreshingListeningPorts)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(AppTheme.statusWarning.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.statusWarning.opacity(0.24)))
    }

    func portOccupancyToolbar(totalCount: Int, managedCount: Int, externalCount: Int) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 3) {
                portFilterButton(.all, count: totalCount)
                portFilterButton(.managed, count: managedCount)
                portFilterButton(.external, count: externalCount)
            }
            .padding(3)
            .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(AppTheme.border)
            }

            Spacer(minLength: 8)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("搜索端口、进程名、PID 或运行配置…", text: $portSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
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
            .frame(width: 280, height: 30)
            .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(AppTheme.border)
            }
        }
    }

    func portFilterButton(_ filter: PortOccupancyFilter, count: Int) -> some View {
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

    func portOccupancyRow(_ row: PortOccupancyRow) -> some View {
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
        .padding(.vertical, 10)
        .background(row.isManaged ? AppTheme.accent.opacity(0.03) : Color.clear)
        .overlay(alignment: .leading) {
            if row.isManaged {
                Rectangle().fill(AppTheme.accent).frame(width: 2.5)
            }
        }
        .overlay(alignment: .bottom) { Divider().opacity(0.45) }
    }

    @ViewBuilder
    func externalProcessIcon(_ row: PortOccupancyRow, size: CGFloat) -> some View {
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

}
