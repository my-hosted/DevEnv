import AppKit
import SwiftUI

extension ContentView {
    /// 右侧按需滑出的 `ⓘ`（`⌘I`）配置详情 Inspector 抽屉（DEC-014: A，对齐 plan-a-dark.png）。
    /// 始终作为终端画布的同级兄弟视图条件挂载，展开/收起绝不卸载重建底层终端。
    func terminalInspectorDrawer(_ configuration: ProjectRunConfiguration) -> some View {
        let project = configuration.associatedProject(in: projectsModel.records)
        let session = runCoordinator.session(for: configuration.id)
        let state = session?.state ?? .inactive
        let projectUnavailable = (configuration.projectID != nil && project == nil) || project?.availability.isUnavailable == true
        let cannotEdit = projectsModel.mutationsArePaused || runCoordinator.activeDeletion?.configurationIDs.contains(configuration.id) == true
        let workspaceName = projectsModel.document.workspaces.first(where: { $0.id == configuration.workspaceID })?.name ?? "工作区"
        let bindings = runCoordinator.listenerBindings(for: configuration.id)
        let repositoryState = project.map { projectsModel.repositoryState(for: $0) }

        return VStack(spacing: 0) {
            // 抽屉头部：Logo + 标题 + 状态 + 3 键快捷控制
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    runConfigurationLogo(configuration, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(configuration.name)
                            .font(.system(size: 14, weight: .bold))
                            .lineLimit(1)
                            .textSelection(.enabled)
                        Text(workspaceName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    projectRunStatusBadge(state, isEnabled: configuration.isEnabled)
                }

                HStack(spacing: 6) {
                    if state.isLive {
                        Button {
                            runCoordinator.stopOrCloseTerminal(configurationID: configuration.id)
                        } label: {
                            Label(state.stopActionTitle, systemImage: state.stopActionSymbol)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(AppTheme.statusError)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(AppTheme.statusError.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.statusError.opacity(0.24)))
                        }
                        .buttonStyle(.plain)
                        .disabled(session?.isClosing == true)
                    } else {
                        Button {
                            run(configuration, project: project)
                        } label: {
                            Label("启动", systemImage: "play.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(AppTheme.accentProminent, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .disabled(!state.canStart || !configuration.isEnabled || projectUnavailable)
                    }

                    Button {
                        runCoordinator.restart(configuration, project: project)
                    } label: {
                        Label("重启", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.border))
                    }
                    .buttonStyle(.plain)
                    .disabled(!configuration.isEnabled || !state.canRestart || session?.isClosing == true || projectUnavailable)

                    if configuration.webURL?.isEmpty == false {
                        Button {
                            _ = runCoordinator.openWebPage(for: configuration)
                        } label: {
                            Label("网页", systemImage: "globe")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(AppTheme.accent)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(AppTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.accent.opacity(0.22)))
                        }
                        .buttonStyle(.plain)
                        .disabled(!runCoordinator.canOpenWebPage(for: configuration))
                    }
                }
            }
            .padding(14)

            Divider().opacity(0.55)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // 关联项目与 Git 分支
                    inspectorSection(title: "关联项目与分支") {
                        if let project {
                            Button {
                                openProject(project)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(AppTheme.accent)
                                    Text(project.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if let repositoryState {
                                        inspectorGitBranchPill(repositoryState)
                                    }
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.border))
                            }
                            .buttonStyle(.plain)
                            .help("前往项目详情：\(project.path)")
                        } else {
                            Text(configuration.projectID == nil ? "独立运行（未关联项目）" : configuration.missingProjectTitle)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }

                    // 项目环境注入
                    if let injection = project?.normalizedEnvironmentInjectionCommand {
                        inspectorSection(title: "项目环境注入（启动前自动执行）") {
                            Text(injection)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(AppTheme.statusRunning)
                                .textSelection(.enabled)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.border))
                        }
                    }

                    // 启动命令
                    inspectorSection(title: "启动命令") {
                        let cmd = state.isLive ? (session?.currentExecution?.command ?? configuration.command) : configuration.command
                        inspectorCopyableMonoBox(cmd)
                    }

                    // 工作目录
                    inspectorSection(title: "工作目录") {
                        let resolvedDir: String = if let activeDir = session?.currentExecution?.workingDirectory {
                            activeDir
                        } else if !configuration.workingDirectory.isEmpty {
                            configuration.workingDirectory
                        } else if let project {
                            project.path
                        } else {
                            configuration.projectID == nil ? "默认：当前用户目录" : "默认：关联项目目录（已失效）"
                        }
                        inspectorCopyableMonoBox(resolvedDir)
                    }

                    // 实时 TCP 监听与 PID
                    inspectorSection(title: "实时 TCP 监听") {
                        VStack(alignment: .leading, spacing: 5) {
                            if let bindings, !bindings.isEmpty {
                                ForEach(bindings, id: \.self) { binding in
                                    listenerBindingBadge(binding)
                                }
                            } else {
                                Text(runPortsText(configuration))
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7))
                            }
                            if let pids = session?.ownedProcessIDs, !pids.isEmpty {
                                let sorted = pids.sorted().prefix(4).map(String.init).joined(separator: ", ")
                                Text("PID \(sorted)\(pids.count > 4 ? " 等 \(pids.count) 个进程" : "")")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    // 运行时长 & 物理内存（仅在活动态开启 2s 周期刷新，遵循 REV-007）
                    inspectorMetricsGrid(session: session, state: state)

                    // 底部编辑与更多操作
                    HStack(spacing: 8) {
                        Button {
                            beginEditingRunConfiguration(configuration)
                        } label: {
                            Label("编辑配置", systemImage: "pencil")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.border))
                        }
                        .buttonStyle(.plain)
                        .disabled(cannotEdit)

                        Menu {
                            runConfigurationMenu(configuration)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: 32, height: 30)
                                .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.border))
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .frame(width: 32, height: 30)
                    }
                    .padding(.top, 2)
                }
                .padding(14)
            }
        }
        .frame(width: 288)
        .background(AppTheme.cardSurface)
        .overlay(alignment: .leading) {
            Rectangle().fill(AppTheme.border).frame(width: 1)
        }
        .blocksWindowFillDoubleClick()
    }

    private func inspectorSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func inspectorCopyableMonoBox(_ value: String) -> some View {
        HStack(spacing: 6) {
            Text(value)
                .font(.system(size: 11.5, design: .monospaced))
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                copy(value)
            } label: {
                Image(systemName: copiedPath == value ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11))
                    .foregroundStyle(copiedPath == value ? AppTheme.statusRunning : .secondary)
            }
            .buttonStyle(.plain)
            .help("复制")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.border))
        .help(value)
    }

    @ViewBuilder
    private func inspectorGitBranchPill(_ state: ProjectRepositoryState) -> some View {
        switch state {
        case let .branch(branch):
            HStack(spacing: 4) {
                gitLogo(size: 15)
                Text(branch)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        case let .detached(commit):
            HStack(spacing: 4) {
                gitLogo(size: 15)
                Text(commit)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        case .nonGit, .unknown:
            EmptyView()
        }
    }

    @ViewBuilder
    private func inspectorMetricsGrid(session: ProjectRunSession?, state: ProjectRunSessionState) -> some View {
        if state.isLive {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                inspectorMetricsBody(session: session, state: state)
            }
        } else {
            inspectorMetricsBody(session: session, state: state)
        }
    }

    private func inspectorMetricsBody(session: ProjectRunSession?, state: ProjectRunSessionState) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("运行时长")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                if state == .running, let startedAt = session?.startedAt {
                    Text(startedAt, style: .timer)
                        .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                } else {
                    Text("—")
                        .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.border))

            VStack(alignment: .leading, spacing: 3) {
                Text("物理内存")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(state.isLive ? (session?.physicalMemoryBytes.map(byteCount) ?? "未知") : "—")
                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(state.isLive ? .primary : .secondary)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.border))
        }
    }
}
