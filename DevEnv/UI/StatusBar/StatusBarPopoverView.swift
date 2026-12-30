import AppKit
import SwiftUI

/// 顶部菜单栏一键操作 Popover（DEC-002 ~ DEC-007）：
/// 聚焦高频一键操作：单服务启/停/重启、直开网页、点击聚焦主窗终端、监听端口快捷复制/打开、
/// 所属/筛选工作区关联账号速查（默认掩码、收起清零）以及范围化批量启停（>5 内联确认不强弹主窗）。
struct StatusBarPopoverView: View {
    static let panelWidth: CGFloat = 396
    static let listMaxHeight: CGFloat = 340

    @AppStorage(AppThemePreset.storageKey) private var appThemePreset = AppThemePreset.load()
    @ObservedObject var panelModel: StatusBarPanelModel
    @ObservedObject var projectsModel: ProjectsViewModel
    @ObservedObject var runCoordinator: ProjectRunCoordinator

    @State private var hoveredEntryID: String?
    @State private var scopeScrollMetrics = StatusBarScopeScrollMetrics()

    var body: some View {
        let _ = AppThemePreset.setCurrent(appThemePreset)
        let snapshot = panelModel.snapshot()

        VStack(spacing: 0) {
            headerBar(snapshot: snapshot)
            Divider().opacity(0.55)

            scopeStrip(snapshot: snapshot)
            Divider().opacity(0.45)

            if panelModel.isShowingAccounts {
                accountsPanel(snapshot: snapshot)
            } else {
                servicesPanel(snapshot: snapshot)
            }

            if let feedback = panelModel.transientFeedbackMessage {
                feedbackBanner(feedback)
            }

            if let pendingSummary = panelModel.pendingInlineBatchStartSummary {
                Divider().opacity(0.55)
                inlineBatchStartConfirmationCard(
                    summary: pendingSummary,
                    scopeTitle: panelModel.pendingInlineBatchStartScopeTitle ?? snapshot.batchSummary.scopeTitle
                )
            }

            Divider().opacity(0.55)
            footerBar(snapshot: snapshot)
        }
        .frame(width: Self.panelWidth)
        .background(AppTheme.canvas)
        .onChange(of: runCoordinator.activeDeletion != nil) { _, isDeleting in
            if isDeleting {
                panelModel.cancelInlineBatchStart()
            }
        }
        .onDisappear {
            panelModel.clearSensitiveStateForClosing()
        }
    }

    // MARK: - 顶栏与状态汇总

    private func headerBar(snapshot: StatusBarSnapshot) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text("DevEnv")
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                summaryStrip(summary: snapshot.summary)
            }

            Spacer(minLength: 4)

            Button {
                panelModel.toggleAccountsView()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("账号")
                        .font(.system(size: 11.5, weight: .semibold))
                    if snapshot.totalAccountCountInScope > 0 {
                        Text("\(snapshot.totalAccountCountInScope)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 0.5)
                            .background(
                                (panelModel.isShowingAccounts ? Color.white : AppTheme.accent).opacity(0.18),
                                in: Capsule()
                            )
                    }
                }
                .foregroundStyle(panelModel.isShowingAccounts ? Color.white : AppTheme.accent)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    panelModel.isShowingAccounts ? AppTheme.accent : AppTheme.innerCard,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(panelModel.isShowingAccounts ? Color.clear : AppTheme.border)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(panelModel.isShowingAccounts ? "返回服务列表" : "速查当前范围关联账号")
            .accessibilityLabel("工作区关联账号速查")

            Button {
                panelModel.openMainWindow()
            } label: {
                Image(systemName: "macwindow")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(AppTheme.border)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开 DevEnv 主窗口")
            .accessibilityLabel("打开 DevEnv 主窗口")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(AppTheme.toolbar.opacity(0.85))
    }

    private func summaryStrip(summary: ProjectRunSessionSummary) -> some View {
        HStack(spacing: 7) {
            HStack(spacing: 4) {
                Circle()
                    .fill(summary.running > 0 ? AppTheme.statusRunning : Color.secondary.opacity(0.45))
                    .frame(width: 6, height: 6)
                Text("\(summary.running) 运行中")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(summary.running > 0 ? .primary : .secondary)
            }

            if summary.ready > 0 {
                HStack(spacing: 3.5) {
                    Circle()
                        .fill(AppTheme.statusReady)
                        .frame(width: 6, height: 6)
                    Text("\(summary.ready) 就绪")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(AppTheme.statusReady)
                }
            }

            if summary.exceptional > 0 {
                HStack(spacing: 3.5) {
                    Circle()
                        .fill(AppTheme.statusError)
                        .frame(width: 6, height: 6)
                    Text("\(summary.exceptional) 异常")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(AppTheme.statusError)
                }
            }
        }
        .lineLimit(1)
    }

    // MARK: - 跨工作区 / 单工作区筛选胶囊

    private func scopeStrip(snapshot: StatusBarSnapshot) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    scopeCapsuleButton(
                        title: "全部活跃",
                        count: snapshot.totalActiveOrFailedCount > 0 ? snapshot.totalActiveOrFailedCount : nil,
                        hasFailure: snapshot.summary.exceptional > 0,
                        hasRunning: snapshot.summary.running > 0,
                        isSelected: snapshot.effectiveScope == .allActive
                    ) {
                        panelModel.selectScope(.allActive)
                    }
                    .id(StatusBarScopeFilter.allActive)

                    ForEach(snapshot.workspaces) { workspace in
                        scopeCapsuleButton(
                            title: workspace.name,
                            count: workspace.runningCount > 0 ? workspace.runningCount : nil,
                            hasFailure: workspace.failedCount > 0,
                            hasRunning: workspace.runningCount > 0,
                            isSelected: snapshot.effectiveScope == .workspace(workspace.id)
                        ) {
                            panelModel.selectScope(.workspace(workspace.id))
                        }
                        .id(StatusBarScopeFilter.workspace(workspace.id))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    StatusBarHorizontalScrollBridge()
                        .allowsHitTesting(false)
                )
            }
            .onScrollGeometryChange(for: StatusBarScopeScrollMetrics.self) { geometry in
                StatusBarScopeScrollMetrics(
                    offsetX: geometry.contentOffset.x + geometry.contentInsets.leading,
                    contentWidth: geometry.contentSize.width,
                    containerWidth: geometry.containerSize.width
                )
            } action: { _, newMetrics in
                scopeScrollMetrics = newMetrics
            }
            .mask {
                scopeStripEdgeFadeMask
            }
            .onAppear {
                let initialScope = snapshot.effectiveScope
                guard initialScope != .allActive else { return }
                // 重开 Popover 时可能尚未完成首次内容宽度测量，补一次主队列异步定位确保右侧已选胶囊滚入视野。
                proxy.scrollTo(initialScope, anchor: .center)
                DispatchQueue.main.async {
                    proxy.scrollTo(initialScope, anchor: .center)
                }
            }
            .onChange(of: snapshot.effectiveScope) { _, newScope in
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(newScope, anchor: .center)
                }
            }
        }
        .background(AppTheme.sidebar.opacity(0.55))
    }

    private var scopeStripEdgeFadeMask: some View {
        HStack(spacing: 0) {
            if scopeScrollMetrics.canScrollLeading {
                LinearGradient(
                    colors: [.clear, .black],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 24)
            }
            Rectangle().fill(.black)
            if scopeScrollMetrics.canScrollTrailing {
                LinearGradient(
                    colors: [.black, .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 24)
            }
        }
    }

    private func scopeCapsuleButton(
        title: String,
        count: Int?,
        hasFailure: Bool,
        hasRunning: Bool,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if hasFailure {
                    Circle()
                        .fill(isSelected ? Color.white : AppTheme.statusError)
                        .frame(width: 5.5, height: 5.5)
                } else if hasRunning {
                    Circle()
                        .fill(isSelected ? Color.white : AppTheme.statusRunning)
                        .frame(width: 5.5, height: 5.5)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                if let count {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.white.opacity(0.9) : .secondary)
                }
            }
            .foregroundStyle(isSelected ? Color.white : .primary)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                isSelected ? AppTheme.accent : AppTheme.innerCard,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .stroke(isSelected ? Color.clear : AppTheme.border)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 服务列表主区域

    private func servicesPanel(snapshot: StatusBarSnapshot) -> some View {
        VStack(spacing: 0) {
            if snapshot.totalConfigurationCount > 0 {
                searchBar
            }

            if snapshot.entries.isEmpty {
                emptyServicesState(snapshot: snapshot)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if snapshot.isShowingIdleFallbackInAllActive {
                            HStack(spacing: 6) {
                                Text("当前无活跃服务 · 可直接一键启动")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 6)
                            .padding(.bottom, 2)
                        }

                        ForEach(snapshot.entries) { entry in
                            serviceRow(
                                entry,
                                showsWorkspaceBadge: snapshot.effectiveScope == .allActive && snapshot.workspaces.count > 1
                            )
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: Self.listMaxHeight)
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("搜索服务、命令或端口…", text: $panelModel.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .accessibilityLabel("搜索运行配置")
            if !panelModel.searchText.isEmpty {
                Button {
                    panelModel.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(AppTheme.border)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func serviceRow(_ entry: StatusBarServiceEntry, showsWorkspaceBadge: Bool) -> some View {
        let isHovered = hoveredEntryID == entry.id
        let config = entry.configuration

        return HStack(spacing: 8) {
            // 左侧 + 中间区域：点击聚焦主窗口对应终端并收起 Popover（DEC-001 / DEC-004）
            Button {
                panelModel.focusTerminal(config.id)
            } label: {
                HStack(spacing: 9) {
                    serviceLogoWithBadge(entry)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(config.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(
                                    entry.hasFailure
                                        ? AppTheme.statusError
                                        : (config.isEnabled ? .primary : .secondary)
                                )
                                .lineLimit(1)

                            if !config.isEnabled {
                                Text("已禁用")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 3.5))
                            }

                            if showsWorkspaceBadge {
                                Text(entry.workspaceName)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 3.5))
                            }
                        }

                        serviceSubtitle(entry)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(rowTooltip(entry))
            .accessibilityLabel("\(config.name)，\(config.isEnabled ? stateLabel(entry) : "已禁用")，点击查看终端")

            // 确证监听端口胶囊（DEC-007：一键复制 / 打开，独立于整行点击避免嵌套按钮）
            if !entry.ports.isEmpty {
                portCapsules(entry.ports)
            }

            // 右侧高频一键操作按钮（DEC-004）
            HStack(spacing: 3) {
                if entry.hasWebURL {
                    rowIconButton(
                        symbol: "globe",
                        tint: entry.canOpenWebPage ? AppTheme.accent : .secondary,
                        isEnabled: entry.canOpenWebPage,
                        help: entry.canOpenWebPage
                            ? "打开网页：\(config.webURL ?? "")"
                            : "服务运行中时可打开网页"
                    ) {
                        panelModel.openWebPage(config.id)
                    }
                }

                if entry.canRestart {
                    rowIconButton(
                        symbol: "arrow.clockwise",
                        tint: .primary,
                        isEnabled: true,
                        help: "重启 \(config.name)"
                    ) {
                        panelModel.restartConfiguration(config.id)
                    }
                }

                primaryActionButton(entry)

                moreMenuButton(entry)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            rowBackground(entry: entry, isHovered: isHovered),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(rowBorder(entry: entry, isHovered: isHovered))
        }
        .opacity(config.isEnabled || entry.state.isLive ? 1 : 0.62)
        .onHover { hovering in
            hoveredEntryID = hovering ? entry.id : (hoveredEntryID == entry.id ? nil : hoveredEntryID)
        }
    }

    private func serviceLogoWithBadge(_ entry: StatusBarServiceEntry) -> some View {
        let associatedProject = entry.configuration.associatedProject(in: projectsModel.records)
        let brand = devEnvRunConfigurationBrand(
            entry.configuration,
            projectRoot: associatedProject?.path,
            projectProfile: associatedProject.map { projectsModel.profile(for: $0) }
        )
        return ZStack(alignment: .bottomTrailing) {
            if let brand {
                devEnvRuntimeLogo(brand, size: 26, padding: 26 * 7 / 40, cornerRadius: 26 * 9 / 40)
            } else {
                Image(systemName: "terminal")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 26 * 9 / 40, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 26 * 9 / 40, style: .continuous)
                            .stroke(AppTheme.border)
                    }
            }

            if let dotColor = statusDotColor(entry) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .overlay {
                        Circle().stroke(AppTheme.canvas, lineWidth: 1.5)
                    }
                    .offset(x: 2, y: 2)
            }
        }
    }

    @ViewBuilder
    private func serviceSubtitle(_ entry: StatusBarServiceEntry) -> some View {
        if entry.hasFailure, let failure = entry.failureMessage, !failure.isEmpty {
            Text(failure)
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.statusError)
                .lineLimit(1)
        } else if entry.state == .starting || entry.state == .restarting || entry.state == .stopping {
            Text(stateLabel(entry))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(entry.state == .stopping ? AppTheme.statusWarning : AppTheme.statusReady)
                .lineLimit(1)
        } else if entry.state == .ready {
            Text("终端就绪 · \(entry.commandSummary)")
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.statusReady)
                .lineLimit(1)
        } else if !entry.commandSummary.isEmpty {
            Text(entry.commandSummary)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if let projectTitle = entry.projectTitle, !projectTitle.isEmpty {
            Text(projectTitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func portCapsules(_ ports: [Int]) -> some View {
        let visiblePorts = Array(ports.prefix(1))
        let extraCount = max(ports.count - visiblePorts.count, 0)

        return HStack(spacing: 3) {
            ForEach(visiblePorts, id: \.self) { port in
                Menu {
                    Button("打开 http://localhost:\(formattedPort(port))") {
                        panelModel.openLocalPort(port)
                    }
                    Button("复制 http://localhost:\(formattedPort(port))") {
                        panelModel.copyLocalURL(forPort: port)
                    }
                    Button("复制端口 \(formattedPort(port))") {
                        panelModel.copyPort(port)
                    }
                    if extraCount > 0 {
                        Divider()
                        ForEach(ports.dropFirst(), id: \.self) { extraPort in
                            Button("复制端口 \(formattedPort(extraPort))") {
                                panelModel.copyPort(extraPort)
                            }
                        }
                    }
                    Divider()
                    Button("查看端口占用…") {
                        panelModel.openMainRoute(.portOccupancy)
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(":\(formattedPort(port))")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        if extraCount > 0 {
                            Text("+\(extraCount)")
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .background(AppTheme.accent.opacity(0.11), in: Capsule())
                    .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("端口 :\(formattedPort(port)) · 点击打开或复制")
                .accessibilityLabel("监听端口 \(formattedPort(port))")
            }
        }
    }

    @ViewBuilder
    private func primaryActionButton(_ entry: StatusBarServiceEntry) -> some View {
        switch entry.primaryAction {
        case .stop:
            rowIconButton(
                symbol: "stop.fill",
                tint: AppTheme.statusError,
                isEnabled: entry.canStop,
                help: "停止 \(entry.configuration.name)"
            ) {
                panelModel.stopConfiguration(entry.configuration.id)
            }
        case .start:
            rowIconButton(
                symbol: "play.fill",
                tint: AppTheme.statusRunning,
                isEnabled: entry.canStart,
                help: entry.state == .ready ? "重新运行 \(entry.configuration.name)" : "启动 \(entry.configuration.name)"
            ) {
                panelModel.startConfiguration(entry.configuration.id)
            }
        case .disabled:
            rowIconButton(
                symbol: "play.fill",
                tint: .secondary,
                isEnabled: false,
                help: entry.configuration.isEnabled ? "当前不可启动" : "已禁用配置不可启动"
            ) {}
        }
    }

    private func moreMenuButton(_ entry: StatusBarServiceEntry) -> some View {
        let config = entry.configuration
        return Menu {
            Button {
                panelModel.focusTerminal(config.id, openInspector: false)
            } label: {
                Label("聚焦终端", systemImage: "terminal")
            }

            Button {
                panelModel.focusTerminal(config.id, openInspector: true)
            } label: {
                Label("聚焦终端并展开配置抽屉", systemImage: "sidebar.right")
            }

            if entry.canCloseTerminal {
                Divider()
                Button {
                    panelModel.closeReadyTerminal(config.id)
                } label: {
                    Label("关闭终端", systemImage: "xmark.circle")
                }
            }

            if entry.hasWebURL || !entry.ports.isEmpty {
                Divider()
                if entry.hasWebURL {
                    Button {
                        panelModel.copyWebURL(config.id)
                    } label: {
                        Label("复制网页地址", systemImage: "doc.on.doc")
                    }
                }
                if let firstPort = entry.ports.first {
                    Button {
                        panelModel.copyLocalURL(forPort: firstPort)
                    } label: {
                        Label("复制本地地址 :\(formattedPort(firstPort))", systemImage: "link")
                    }
                }
            }

            Divider()
            Button {
                panelModel.showConfigurationDetail(config.id)
            } label: {
                Label("查看配置详情", systemImage: "doc.text")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多操作")
        .accessibilityLabel("更多操作：\(config.name)")
    }

    private func rowIconButton(
        symbol: String,
        tint: Color,
        isEnabled: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isEnabled ? tint : Color.secondary.opacity(0.4))
                .frame(width: 24, height: 24)
                .background(
                    (isEnabled ? tint : Color.secondary).opacity(isEnabled ? 0.12 : 0.05),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private func emptyServicesState(snapshot: StatusBarSnapshot) -> some View {
        VStack(spacing: 8) {
            Image(systemName: panelModel.searchText.isEmpty ? "terminal" : "magnifyingglass")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)

            if !panelModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("未找到匹配的运行配置")
                    .font(.system(size: 12.5, weight: .semibold))
                Button("清空搜索") {
                    panelModel.searchText = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Text("暂无运行配置")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("打开主窗口或通过 CLI 添加常驻开发服务后，可在此一键启停。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("打开 DevEnv") {
                    panelModel.openMainWindow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 工作区关联账号速查（DEC-007：默认掩码，收起清零）

    private func accountsPanel(snapshot: StatusBarSnapshot) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Label(
                    snapshot.effectiveScope == .allActive
                        ? "全部工作区 · 关联账号"
                        : "\(snapshot.batchSummary.scopeTitle) · 关联账号",
                    systemImage: "key.fill"
                )
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

                Spacer(minLength: 4)

                Button("管理全部 →") {
                    panelModel.openMainRoute(.accounts, workspaceID: snapshot.effectiveScope.workspaceID)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(AppTheme.innerCard.opacity(0.45))

            if snapshot.accountGroups.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "person.2")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                    Text("当前范围暂无关联账号")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("维护工作区关联账号后，可直接在状态栏一键复制账号/密码或打开登录页。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("前往添加账号") {
                        panelModel.openMainRoute(.accounts, workspaceID: snapshot.effectiveScope.workspaceID)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 26)
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(snapshot.accountGroups) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                if snapshot.accountGroups.count > 1 || snapshot.effectiveScope == .allActive {
                                    Text(group.workspace.name)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 4)
                                }
                                ForEach(group.accounts) { account in
                                    accountCard(account)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(maxHeight: Self.listMaxHeight)
            }
        }
    }

    private func accountCard(_ account: WorkspaceAccount) -> some View {
        let isRevealed = panelModel.revealedAccountIDs.contains(account.id)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(account.displayTitle)
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                if account.isDefault {
                    Text("默认")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(AppTheme.accent.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 4)
                if let loginURL = account.loginURL, !loginURL.isEmpty,
                   projectRunBrowserURL(loginURL) != nil {
                    Button {
                        panelModel.openAccountLoginURL(loginURL)
                    } label: {
                        Label("登录页", systemImage: "globe")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("在默认浏览器打开：\(loginURL)")
                }
            }

            HStack(spacing: 6) {
                Text(account.username)
                    .font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                compactCopyPill("复制账号") {
                    panelModel.copySecret(account.username, feedback: "已复制账号 \(account.username)")
                }
            }

            if let password = account.password, !password.isEmpty {
                HStack(spacing: 5) {
                    if isRevealed {
                        Text(password)
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .textSelection(.enabled)
                    } else {
                        Text("••••••••")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        panelModel.toggleRevealAccountPassword(account.id)
                    } label: {
                        Text(isRevealed ? "隐藏" : "显示")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 4.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isRevealed ? "隐藏 \(account.displayTitle) 密码" : "显示 \(account.displayTitle) 密码")

                    compactCopyPill("复制密码") {
                        panelModel.copySecret(password, feedback: "已复制 \(account.displayTitle) 密码")
                    }
                }
            }

            if let note = account.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(AppTheme.border)
        }
    }

    private func compactCopyPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(AppTheme.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 内联 >5 批量启动确认卡片（DEC-005）

    private func inlineBatchStartConfirmationCard(
        summary: ProjectRunBatchStartSummary,
        scopeTitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.statusWarning)
                Text("确认在「\(scopeTitle)」启动 \(summary.totalCount) 个配置？")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }

            let previewText = summary.previewNames.joined(separator: "、")
                + (summary.remainingCount > 0 ? " 等其余 \(summary.remainingCount) 个" : "")
            Text(previewText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(3)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("取消") {
                    panelModel.cancelInlineBatchStart()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("全部启动") {
                    panelModel.confirmInlineBatchStart()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(AppTheme.statusWarning.opacity(0.10))
    }

    private func feedbackBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.statusRunning)
            Text(message)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(AppTheme.statusRunning.opacity(0.10))
    }

    // MARK: - 底部批量操作与快捷入口栏

    private func footerBar(snapshot: StatusBarSnapshot) -> some View {
        let batch = snapshot.batchSummary
        let canStartBatch = batch.startCandidateCount > 0 && runCoordinator.activeDeletion == nil

        return HStack(spacing: 6) {
            Button {
                panelModel.requestBatchStart(workspaceID: batch.scopeWorkspaceID)
            } label: {
                Label(batch.startTitle, systemImage: "play.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        (canStartBatch ? AppTheme.statusRunning : Color.secondary).opacity(canStartBatch ? 0.13 : 0.06),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .foregroundStyle(canStartBatch ? AppTheme.statusRunning : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain)
            .disabled(!canStartBatch)
            .help("在「\(batch.scopeTitle)」一键启动未运行配置")

            Button {
                panelModel.requestBatchStop(workspaceID: batch.scopeWorkspaceID)
            } label: {
                Label(batch.stopTitle, systemImage: batch.canCloseAllReady ? "xmark" : "stop.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        (batch.canStop ? AppTheme.statusError : Color.secondary).opacity(batch.canStop ? 0.12 : 0.06),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .foregroundStyle(batch.canStop ? AppTheme.statusError : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain)
            .disabled(!batch.canStop)
            .help("在「\(batch.scopeTitle)」停止活动运行或关闭就绪终端")

            Spacer(minLength: 4)

            Button {
                panelModel.openMainRoute(.portOccupancy)
            } label: {
                Image(systemName: "network")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(AppTheme.border)
                    }
            }
            .buttonStyle(.plain)
            .help("查看端口占用")
            .accessibilityLabel("查看端口占用")

            Menu {
                Button("打开 DevEnv") {
                    panelModel.openMainWindow()
                }
                Button("全部运行中…") {
                    panelModel.openMainRoute(.activeRuns)
                }
                Button("端口占用…") {
                    panelModel.openMainRoute(.portOccupancy)
                }
                Divider()
                Button("检查更新…") {
                    panelModel.checkForUpdates()
                }
                Divider()
                Button("退出 DevEnv…") {
                    panelModel.quitApp()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(AppTheme.border)
                    }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多应用操作")
            .accessibilityLabel("更多应用操作")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(AppTheme.toolbar.opacity(0.85))
    }

    // MARK: - 视觉辅助

    private func statusDotColor(_ entry: StatusBarServiceEntry) -> Color? {
        if entry.hasFailure { return AppTheme.statusError }
        switch entry.state {
        case .running: return AppTheme.statusRunning
        case .starting, .restarting, .ready: return AppTheme.statusReady
        case .stopping: return AppTheme.statusWarning
        case .stopFailed, .restartFailed, .launchFailed: return AppTheme.statusError
        case .exited(let code): return code == 0 ? nil : AppTheme.statusError
        case .inactive, .stopped: return nil
        }
    }

    private func rowBackground(entry: StatusBarServiceEntry, isHovered: Bool) -> Color {
        if entry.hasFailure {
            return AppTheme.statusError.opacity(isHovered ? 0.14 : 0.08)
        }
        if isHovered {
            return AppTheme.innerCard
        }
        return .clear
    }

    private func rowBorder(entry: StatusBarServiceEntry, isHovered: Bool) -> Color {
        if entry.hasFailure {
            return AppTheme.statusError.opacity(isHovered ? 0.38 : 0.22)
        }
        if isHovered {
            return AppTheme.border
        }
        return .clear
    }

    private func stateLabel(_ entry: StatusBarServiceEntry) -> String {
        if entry.hasFailure {
            return entry.state.summaryCategory == .exceptional ? entry.state.statusTitle : "运行异常"
        }
        return entry.state.statusTitle
    }

    private func rowTooltip(_ entry: StatusBarServiceEntry) -> String {
        var parts = [entry.configuration.name, entry.configuration.isEnabled ? stateLabel(entry) : "已禁用"]
        if let failure = entry.failureMessage, !failure.isEmpty {
            parts.append(failure)
        }
        return parts.joined(separator: " · ") + "（点击聚焦终端）"
    }
}

// MARK: - 顶部筛选胶囊栏横向拖拽平移与滚轮桥接

/// 严格绑定到顶部筛选胶囊栏 `NSScrollView` 生命周期的局部事件控制器：
/// - 在胶囊栏区域内按住左键左右拖动可流畅平移，超出 4pt 阈值后松手安全取消按钮点击防误触；
/// - 胶囊栏内纯垂直鼠标滚轮自动映射为横向滚动，触控板原生双指横滑（`deltaX != 0`）直通放行；
/// - 随 Popover 关闭态卸载（`viewWillMove(toWindow: nil)` / `dismantleNSView`）成对移除监听，零残留。
@MainActor
final class StatusBarScopeScrollInteractionController {
    enum EventOutcome: Equatable, Sendable {
        case passThrough
        case consume
        case cancelLeftMouseUp(windowNumber: Int)
    }

    @MainActor
    struct MonitorFactory {
        var addLocalMonitor: (NSEvent.EventTypeMask, @escaping @MainActor (NSEvent) -> EventOutcome) -> Any?
        var removeMonitor: (Any) -> Void

        static let live = MonitorFactory(
            addLocalMonitor: { mask, handler in
                NSEvent.addLocalMonitorForEvents(matching: mask) { event in
                    nonisolated(unsafe) let unsafeEvent = event
                    let outcome = MainActor.assumeIsolated {
                        handler(unsafeEvent)
                    }
                    switch outcome {
                    case .passThrough:
                        return event
                    case .consume:
                        return nil
                    case let .cancelLeftMouseUp(windowNumber):
                        return NSEvent.mouseEvent(
                            with: .leftMouseUp,
                            location: NSPoint(x: -10_000, y: -10_000),
                            modifierFlags: event.modifierFlags,
                            timestamp: event.timestamp,
                            windowNumber: windowNumber,
                            context: nil,
                            eventNumber: StatusBarClickActionPolicy.mouseEventNumber(from: event) ?? 0,
                            clickCount: 1,
                            pressure: 0
                        )
                    }
                }
            },
            removeMonitor: { monitor in
                NSEvent.removeMonitor(monitor)
            }
        )
    }

    static let monitoredEvents: NSEvent.EventTypeMask = [
        .leftMouseDown,
        .leftMouseDragged,
        .leftMouseUp,
        .scrollWheel,
    ]

    private let monitorFactory: MonitorFactory
    private let setDraggingCursor: (Bool) -> Void
    private var eventMonitor: Any?
    private var dragState = StatusBarScopeDragPanState()
    private weak var hostView: NSView?
    private weak var explicitScrollView: NSScrollView?

    var hasActiveMonitor: Bool {
        eventMonitor != nil
    }

    init(
        monitorFactory: MonitorFactory = .live,
        setDraggingCursor: @escaping (Bool) -> Void = { isDragging in
            if isDragging {
                NSCursor.closedHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    ) {
        self.monitorFactory = monitorFactory
        self.setDraggingCursor = setDraggingCursor
    }

    func attach(to view: NSView, scrollView: NSScrollView? = nil) {
        detach()
        hostView = view
        explicitScrollView = scrollView
        eventMonitor = monitorFactory.addLocalMonitor(Self.monitoredEvents) { [weak self] event in
            self?.handleEvent(event) ?? .passThrough
        }
    }

    func detach() {
        let wasDragging = dragState.isDragging
        dragState.reset()
        if wasDragging {
            setDraggingCursor(false)
        }
        if let monitor = eventMonitor {
            monitorFactory.removeMonitor(monitor)
            eventMonitor = nil
        }
        hostView = nil
        explicitScrollView = nil
    }

    func handleEvent(_ event: NSEvent) -> EventOutcome {
        guard let scrollView = resolvedScrollView(),
              let targetWindow = scrollView.window,
              event.window === targetWindow else {
            if event.type == .leftMouseUp, dragState.isTracking {
                let wasDragging = dragState.isDragging
                dragState.reset()
                if wasDragging { setDraggingCursor(false) }
            }
            return .passThrough
        }

        let maxOffsetX = max(
            (scrollView.documentView?.frame.width ?? 0) - scrollView.contentView.bounds.width,
            0
        )

        switch event.type {
        case .leftMouseDown:
            let point = scrollView.convert(event.locationInWindow, from: nil)
            if scrollView.bounds.contains(point) {
                dragState.beginTracking(
                    pointerX: event.locationInWindow.x,
                    currentOriginX: scrollView.contentView.bounds.origin.x,
                    maxOffsetX: maxOffsetX
                )
            } else {
                dragState.reset()
            }
            return .passThrough

        case .leftMouseDragged:
            let wasDragging = dragState.isDragging
            switch dragState.handleDrag(pointerX: event.locationInWindow.x, maxOffsetX: maxOffsetX) {
            case .passThrough:
                return .passThrough
            case let .pan(targetOriginX):
                if !wasDragging {
                    setDraggingCursor(true)
                }
                scrollHorizontally(scrollView, to: targetOriginX)
                return .consume
            case .cancelButtonClick:
                return .passThrough
            }

        case .leftMouseUp:
            let wasDragging = dragState.isDragging
            switch dragState.endTracking() {
            case .passThrough:
                return .passThrough
            case .pan:
                return .passThrough
            case .cancelButtonClick:
                if wasDragging {
                    setDraggingCursor(false)
                }
                return .cancelLeftMouseUp(windowNumber: targetWindow.windowNumber)
            }

        case .scrollWheel:
            return handleScrollWheel(
                at: event.locationInWindow,
                scrollingDeltaX: event.scrollingDeltaX,
                scrollingDeltaY: event.scrollingDeltaY,
                hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas
            ) ? .consume : .passThrough

        default:
            return .passThrough
        }
    }

    @discardableResult
    func handleScrollWheel(
        at locationInWindow: NSPoint,
        scrollingDeltaX: CGFloat,
        scrollingDeltaY: CGFloat,
        hasPreciseScrollingDeltas: Bool
    ) -> Bool {
        guard let scrollView = resolvedScrollView() else { return false }
        let point = scrollView.convert(locationInWindow, from: nil)
        guard scrollView.bounds.contains(point) else { return false }
        let maxOffsetX = max(
            (scrollView.documentView?.frame.width ?? 0) - scrollView.contentView.bounds.width,
            0
        )
        guard let deltaOriginX = StatusBarScopeWheelScrollPolicy.horizontalOriginDelta(
            scrollingDeltaX: scrollingDeltaX,
            scrollingDeltaY: scrollingDeltaY,
            hasPreciseScrollingDeltas: hasPreciseScrollingDeltas,
            maxOffsetX: maxOffsetX
        ) else {
            return false
        }
        let currentOriginX = scrollView.contentView.bounds.origin.x
        let targetOriginX = min(max(currentOriginX + deltaOriginX, 0), maxOffsetX)
        scrollHorizontally(scrollView, to: targetOriginX)
        return true
    }

    private func resolvedScrollView() -> NSScrollView? {
        if let explicitScrollView {
            return explicitScrollView
        }
        return hostView?.enclosingScrollView
    }

    private func scrollHorizontally(_ scrollView: NSScrollView, to originX: CGFloat) {
        let currentOrigin = scrollView.contentView.bounds.origin
        scrollView.contentView.scroll(to: NSPoint(x: originX, y: currentOrigin.y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

struct StatusBarHorizontalScrollBridge: NSViewRepresentable {
    final class BridgeNSView: NSView {
        var onAttach: ((NSView) -> Void)?
        var onDetach: (() -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                onDetach?()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                onAttach?(self)
            } else {
                onDetach?()
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    func makeCoordinator() -> StatusBarScopeScrollInteractionController {
        StatusBarScopeScrollInteractionController()
    }

    func makeNSView(context: Context) -> BridgeNSView {
        let view = BridgeNSView(frame: .zero)
        let coordinator = context.coordinator
        view.onAttach = { hostView in
            coordinator.attach(to: hostView)
        }
        view.onDetach = {
            coordinator.detach()
        }
        return view
    }

    func updateNSView(_ nsView: BridgeNSView, context: Context) {
        let coordinator = context.coordinator
        nsView.onAttach = { hostView in
            coordinator.attach(to: hostView)
        }
        nsView.onDetach = {
            coordinator.detach()
        }
        if nsView.window != nil && !coordinator.hasActiveMonitor {
            coordinator.attach(to: nsView)
        }
    }

    static func dismantleNSView(_ nsView: BridgeNSView, coordinator: StatusBarScopeScrollInteractionController) {
        nsView.onAttach = nil
        nsView.onDetach = nil
        coordinator.detach()
    }
}
