import AppKit
import SwiftUI

extension ContentView {
    var projectsPage: some View {
        VStack(spacing: 0) {
            if let storageError = projectsModel.storageError {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(AppTheme.statusWarning)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("项目记录存储已暂停")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(storageError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重新创建存储…") { isConfirmingProjectStoreReset = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppTheme.statusWarning.opacity(0.08))
                .overlay(alignment: .bottom) { Divider().opacity(0.45) }
            }

            if let error = projectsModel.operationError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AppTheme.statusWarning)
                    .accessibilityLabel("项目操作失败，\(error)")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(AppTheme.statusWarning.opacity(0.08))
                    .overlay(alignment: .bottom) { Divider().opacity(0.45) }
            } else if let message = projectsModel.resultMessage {
                Label(message, systemImage: "checkmark.circle")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(message)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(AppTheme.accent.opacity(0.06))
                    .overlay(alignment: .bottom) { Divider().opacity(0.45) }
            }

            GeometryReader { geometry in
                let layout = ManagementSplitPaneLayout.projects
                let totalWidth = geometry.size.width
                let detailWidth = layout.resolvedDetailWidth(storedWidth: projectDetailWidth, totalWidth: totalWidth)
                let listWidth = max(0, totalWidth - detailWidth - layout.handleWidth)
                HStack(alignment: .top, spacing: 0) {
                    projectList
                        .frame(width: listWidth)
                        .frame(maxHeight: .infinity)
                    ManagementSplitHandle(
                        layout: layout,
                        totalWidth: totalWidth,
                        storedDetailWidth: $projectDetailWidth,
                        accessibilityLabelText: "调整项目列表与详情的宽度",
                        helpText: "左右拖动调整项目列表与详情宽度，双击还原默认比例"
                    ) { committedWidth in
                        layout.saveDetailWidth(committedWidth)
                    }
                    .frame(width: layout.handleWidth)
                    .frame(maxHeight: .infinity)
                    projectDetail
                        .frame(width: detailWidth)
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .background(AppTheme.canvas)
        .onAppear(perform: selectFirstProjectIfNeeded)
        .onChange(of: visibleProjectRecordIDs) { _, ids in
            selectedProjectIDs.formIntersection(ids)
            selectFirstProjectIfNeeded()
        }
    }


    var visibleProjects: [ProjectRecord] {
        projectsModel.records(matching: projectSearchText)
    }

    var projectList: some View {
        VStack(spacing: 0) {
            projectListFilters
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            Divider().opacity(0.45)
            if isSelectingProjects {
                HStack {
                    Button("全选") { selectedProjectIDs = visibleProjectRecordIDs }
                        .disabled(selectedProjectIDs == visibleProjectRecordIDs)
                    Text("已选择 \(selectedProjectIDs.count) 项").foregroundStyle(.secondary)
                    Spacer()
                    Button("删除记录…", role: .destructive) {
                        pendingProjectRemovalIDs = selectedProjectIDs
                    }
                    .disabled(selectedProjectIDs.isEmpty || projectsModel.mutationsArePaused)
                }
                .font(.caption)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(AppTheme.innerCard.opacity(0.6))
                .overlay(alignment: .bottom) { Divider().opacity(0.45) }
            }
            if visibleProjects.isEmpty {
                ContentUnavailableView {
                    Label(projectsModel.workspaceRecords.isEmpty ? "尚未添加项目" : "没有匹配的项目", systemImage: "folder")
                } description: {
                    Text(projectsModel.workspaceRecords.isEmpty ? "添加项目目录，作为运行配置与环境变量注入的目录锚点。" : "试试其他关键词。")
                } actions: {
                    if !projectSearchText.isEmpty {
                        Button("清除筛选") { clearProjectFilters() }
                    } else {
                        Button("添加项目…") { chooseProjectDirectories() }
                            .disabled(projectsModel.mutationsArePaused)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    // Reserve the selection checkbox before adding run configuration count and Git branch.
                    let availableWidth = geometry.size.width - (isSelectingProjects ? 28 : 0)
                    let detailColumnCount = [320.0, 440.0].filter { availableWidth >= $0 }.count
                    VStack(spacing: 0) {
                        projectTableHeader(detailColumnCount: detailColumnCount)
                        Divider().opacity(0.45)
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                ForEach(visibleProjects) { project in
                                    projectListRow(project, detailColumnCount: detailColumnCount)
                                }
                            }
                        }
                    }
                }
            }
            Divider().opacity(0.45)
            HStack {
                Text("共 \(visibleProjects.count) 个项目")
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(AppTheme.toolbar.opacity(0.65))
        }
        .background(AppTheme.cardSurface)
    }

    var projectListFilters: some View {
        HStack(spacing: 8) {
            projectSearchField
            Button(isSelectingProjects ? "取消多选" : "多选") {
                selectedProjectIDs.removeAll()
                isSelectingProjects.toggle()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(projectsModel.mutationsArePaused)
        }
    }

    var projectSearchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            TextField("搜索项目名称、路径、技术栈…", text: $projectSearchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($projectSearchIsFocused)
                .accessibilityLabel("搜索项目标题、路径或技术栈")
            if !projectSearchText.isEmpty {
                Button { projectSearchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("清除项目搜索")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.border))
    }

    func projectTableHeader(detailColumnCount: Int) -> some View {
        HStack(spacing: 10) {
            if isSelectingProjects { Color.clear.frame(width: 18) }
            Text("名称").frame(minWidth: detailColumnCount > 0 ? 148 : 0, maxWidth: .infinity, alignment: .leading)
            if detailColumnCount >= 1 {
                Text("运行配置数").frame(width: 72)
            }
            if detailColumnCount >= 2 {
                Text("Git").frame(width: 112, alignment: .leading)
            }
            Text("操作").frame(width: 32)
        }
        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).frame(height: 36)
        .background(AppTheme.innerCard.opacity(0.45))
        .accessibilityHidden(true)
    }

    func projectListRow(_ project: ProjectRecord, detailColumnCount: Int) -> some View {
        let isSelected = selectedProjectID == project.id
        let configurations = runCoordinator.runConfigurations(projectID: project.id)
        let hasActiveSession = configurations.contains { runCoordinator.session(for: $0.id)?.state.isLive == true }
        let repository = projectsModel.repositoryState(for: project)
        let profile = projectsModel.profile(for: project)
        return HStack(spacing: 10) {
            if isSelectingProjects {
                Toggle("", isOn: projectSelectionBinding(project.id))
                    .labelsHidden().toggleStyle(.checkbox).frame(width: 18)
                    .accessibilityLabel("选择 \(project.title)")
            }
            Button { selectedProjectID = project.id } label: {
                HStack(spacing: 10) {
                    HStack(spacing: 10) {
                        projectBrandIcon(project, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(project.title).fontWeight(.medium).lineLimit(1)
                                if case let .unavailable(reason) = project.availability {
                                    projectUnavailableBadge(reason: reason)
                                }
                            }
                            if !profile.compactTags.isEmpty {
                                HStack(spacing: 4) {
                                    ForEach(profile.compactTags, id: \.self) { tag in
                                        Text(tag)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 1)
                                            .background(AppTheme.innerCard, in: Capsule())
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                    .frame(minWidth: detailColumnCount > 0 ? 148 : 0, maxWidth: .infinity, alignment: .leading)
                    if detailColumnCount >= 1 {
                        HStack(spacing: 5) {
                            Text("\(configurations.count)")
                            if hasActiveSession { Circle().fill(.green).frame(width: 5, height: 5) }
                        }
                        .frame(width: 72)
                        .accessibilityLabel("\(configurations.count) 个运行配置\(hasActiveSession ? "，含活动运行" : "")")
                    }
                    if detailColumnCount >= 2 {
                        let showsGitLogo = if case .branch = repository { true } else if case .detached = repository { true } else { false }
                        let branchText: String = switch repository {
                        case let .branch(branch): branch
                        case let .detached(commit): "detached \(commit)"
                        case .nonGit, .unknown: "—"
                        }
                        HStack(spacing: 6) {
                            if showsGitLogo { gitLogo(size: 20) }
                            Text(branchText).lineLimit(1)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(width: 112, alignment: .leading)
                        .help(repositoryStateText(repository))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(project.path)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            projectActionsMenu(project).frame(width: 32)
        }
        .padding(.horizontal, 12)
        .background(isSelected ? AppTheme.accent.opacity(0.10) : Color.clear)
        .overlay(alignment: .leading) {
            if isSelected { Rectangle().fill(AppTheme.accent).frame(width: 2.5) }
        }
        .overlay(alignment: .bottom) { Divider().opacity(0.45) }
    }

    func projectUnavailableBadge(reason: String) -> some View {
        Text("不可用")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.14), in: Capsule())
            .fixedSize()
            .help(reason)
            .accessibilityLabel("项目不可用：\(reason)")
    }

    var workspaceMoveUnavailable: Bool {
        projectsModel.document.workspaces.count < 2 || projectsModel.mutationsArePaused
            || runCoordinator.activeDeletion != nil
    }

    func workspaceMoveButton(_ target: WorkspaceMoveTarget) -> some View {
        Button("移动到工作区…") {
            moveDestinationID = projectsModel.document.workspaces.first { $0.id != projectsModel.currentWorkspace.id }?.id ?? ""
            moveIncludingRelated = true
            moveError = nil
            movingTarget = target
        }
        .disabled(workspaceMoveUnavailable)
        .help(projectsModel.document.workspaces.count < 2 ? "请先创建其他工作区" : "移动到另一个工作区，保持当前运行")
    }

    func workspaceMoveSheet(_ target: WorkspaceMoveTarget) -> some View {
        let single = projectsModel.document.moveContents(for: target, includingRelated: false)
        let related = projectsModel.document.moveContents(for: target, includingRelated: true)
        let contents = moveIncludingRelated ? related : single
        let movesProject: Bool = if case .project = target { true } else { false }
        let hasRelated = movesProject ? related?.configurations.isEmpty == false : related?.project != nil
        let name = single?.project?.title ?? single?.configurations.first?.name ?? ""
        let sourceID = single?.project?.workspaceID ?? single?.configurations.first?.workspaceID
        let destinations = projectsModel.document.workspaces.filter { $0.id != sourceID }
        return VStack(alignment: .leading, spacing: 16) {
            Text("移动到工作区").font(.headline)
            Text(name).font(.subheadline).lineLimit(2)
            Picker("目标工作区", selection: $moveDestinationID) {
                ForEach(destinations) { Text($0.name).tag($0.id) }
            }
            if hasRelated {
                Toggle(movesProject ? "同时移动项目相关的配置" : "同时移动关联项目及项目相关的其他配置", isOn: $moveIncludingRelated)
            }
            Text("将移动 \(contents?.project == nil ? 0 : 1) 个项目、\(contents?.configurations.count ?? 0) 个运行配置。")
            if hasRelated && !moveIncludingRelated {
                Label(movesProject
                    ? "留在原工作区的 \(related?.configurations.count ?? 0) 个配置将失去项目关联。"
                    : "移动的配置将失去项目关联。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text("当前运行继续；后续启动或重启前，需显式解除或重新关联项目。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("不会修改磁盘目录或中断运行。完成后留在当前工作区。")
                .font(.caption).foregroundStyle(.secondary)
            if let moveError { Text(moveError).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { movingTarget = nil }
                    .keyboardShortcut(.cancelAction)
                Button("移动") {
                    if runCoordinator.move(target, to: moveDestinationID, includingRelated: moveIncludingRelated) {
                        movingTarget = nil
                    } else {
                        moveError = projectsModel.operationError ?? "内容或工作区已变化，请重新选择后重试。"
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(workspaceMoveUnavailable || contents == nil || !destinations.contains { $0.id == moveDestinationID })
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    func moreActionsMenuLabel() -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(AppTheme.accent.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppTheme.accent.opacity(0.18))
                )
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
        }
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }

    func projectActionsMenu(_ project: ProjectRecord) -> some View {
        Menu {
            Button("查看运行配置") { openRuns(for: project) }
            Button("重命名项目") {
                projectNameDraft = project.title
                renamingProject = project
            }
            .disabled(projectsModel.mutationsArePaused)
            Button("环境变量注入…") {
                environmentInjectionDraft = project.normalizedEnvironmentInjectionCommand ?? ""
                environmentInjectionProject = project
            }
            .disabled(projectsModel.mutationsArePaused)
            workspaceMoveButton(.project(project.id))
            Divider()
            Button("移除项目记录", role: .destructive) { pendingProjectRemovalIDs = [project.id] }
                .disabled(projectsModel.mutationsArePaused)
        } label: {
            moreActionsMenuLabel()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
        .help("项目操作")
        .accessibilityLabel("项目操作：\(project.title)")
    }

    func environmentInjectionEditor(project: ProjectRecord) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "terminal")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(AppTheme.accent.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("环境变量注入").font(.headline.weight(.semibold))
                    Text(project.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            Text("为该项目下的所有运行配置设置一段前置命令。每次启动配置命令前，会先在对应工作目录执行它。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $environmentInjectionDraft)
                .font(.body.monospaced())
                .scrollContentBackground(.hidden)
                .frame(height: 120)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.11))
                }
                .accessibilityLabel("环境变量注入命令")
            Text("例如：source .env，或 export API_BASE=http://localhost:3000。相对路径基于运行配置的工作目录；留空表示不注入。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = projectsModel.operationError {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { environmentInjectionProject = nil }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    if projectsModel.updateProjectEnvironmentInjection(project.id, command: environmentInjectionDraft) {
                        environmentInjectionProject = nil
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(projectsModel.mutationsArePaused)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    @ViewBuilder
    func projectEnvironmentInjectionRow(_ project: ProjectRecord) -> some View {
        let command = project.normalizedEnvironmentInjectionCommand
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text("环境变量注入").font(.subheadline.weight(.semibold))
                if let command {
                    Text(command)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Text("每次启动此项目的运行配置前先执行")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("未设置。可为该项目下所有运行配置统一注入环境变量。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(command == nil ? "设置…" : "编辑…") {
                environmentInjectionDraft = command ?? ""
                environmentInjectionProject = project
            }
            .buttonStyle(.bordered)
            .fixedSize()
            .disabled(projectsModel.mutationsArePaused)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    var projectDetail: some View {
        if let project = selectedProject {
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    projectDetailHeader(project)
                    projectProfileCard(project)
                    projectGitCard(project)
                    if case let .unavailable(reason) = project.availability {
                        Label("项目目录不可用：\(reason)", systemImage: "folder.badge.questionmark")
                            .font(.callout)
                            .foregroundStyle(AppTheme.statusWarning)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.statusWarning.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.statusWarning.opacity(0.22)))
                    }
                    projectEnvironmentInjectionRow(project)
                }
                .padding(16)
                Divider().opacity(0.45)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        projectRunConfigurations(project)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
                Divider().opacity(0.45)
                projectStatusBar
            }
            .background(AppTheme.cardSurface)
            .id(project.id)
        } else {
            ContentUnavailableView {
                Label("选择一个项目", systemImage: "sidebar.left")
            } description: {
                Text("从列表中选择项目以查看目录路径、Git 分支、环境变量注入与关联运行配置。")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.cardSurface)
        }
    }

    @ViewBuilder
    func projectProfileCard(_ project: ProjectRecord) -> some View {
        let profile = projectsModel.profile(for: project)
        if !profile.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    projectBrandIcon(project, size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("项目识别")
                                .font(.subheadline.weight(.semibold))
                            if let topologyBadge = profile.topology.badgeTitle {
                                Text(topologyBadge)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(AppTheme.accent.opacity(0.12), in: Capsule())
                            }
                        }
                        let summaryParts: [String] = {
                            var parts: [String] = []
                            if let runtime = profile.runtimeDisplayName { parts.append(runtime) }
                            parts.append(contentsOf: profile.frameworks)
                            if let pm = profile.packageManager { parts.append(pm) }
                            return parts
                        }()
                        Text(summaryParts.isEmpty ? "已识别子目录技术栈" : summaryParts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }

                if !profile.subprojects.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(profile.subprojects.prefix(4)) { sub in
                            HStack(spacing: 4) {
                                Text(sub.relativePath)
                                    .font(.caption2.monospaced().weight(.medium))
                                Text(sub.displayLabel)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(AppTheme.border)
                            )
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    func projectGitCard(_ project: ProjectRecord) -> some View {
        let repository = projectsModel.repositoryState(for: project)
        let isRefreshing = projectsModel.refreshingProjectIDs.contains(project.id)
        let value: String
        let detail: String
        let tint: Color
        switch repository {
        case let .branch(branch):
            value = branch
            detail = "当前 Git 分支"
            tint = .primary
        case let .detached(commit):
            value = "游离 HEAD (\(commit))"
            detail = "当前处于游离提交状态"
            tint = .orange
        case .nonGit:
            value = "非 Git 仓库"
            detail = "未检测到 .git 目录"
            tint = .secondary
        case .unknown:
            value = isRefreshing ? "正在检查…" : "状态未知"
            detail = project.availability.isUnavailable ? "目录不可访问，无法读取 Git 信息" : "点击刷新获取当前 Git 分支"
            tint = .secondary
        }
        return HStack(spacing: 10) {
            gitLogo(size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Git 仓库")
                    .font(.subheadline.weight(.semibold))
                Text(value)
                    .font(.caption.monospaced())
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    var projectStatusBar: some View {
        if let project = selectedProject {
            HStack(spacing: 8) {
                switch project.availability {
                case .available:
                    Label("项目目录可访问", systemImage: "checkmark.shield")
                        .foregroundStyle(Color.green)
                case .unavailable:
                    Label("目录状态异常，可点击顶栏刷新重试", systemImage: "exclamationmark.shield")
                        .foregroundStyle(Color.orange)
                case .unknown:
                    Label(
                        projectsModel.refreshingProjectIDs.contains(project.id) ? "正在检查项目目录…" : "目录状态待刷新",
                        systemImage: "shield"
                    )
                    .foregroundStyle(Color.secondary)
                }
                Spacer(minLength: 0)
                if projectsModel.refreshingProjectIDs.contains(project.id) {
                    ProgressView().controlSize(.mini)
                }
            }
            .font(.caption)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .background(AppTheme.toolbar.opacity(0.65))
        }
    }

    var selectedProject: ProjectRecord? {
        guard let selectedProjectID else { return nil }
        return visibleProjects.first { $0.id == selectedProjectID }
    }

    var visibleProjectRecordIDs: Set<String> {
        Set(visibleProjects.map(\.id))
    }

    func projectSelectionBinding(_ projectID: String) -> Binding<Bool> {
        Binding(
            get: { selectedProjectIDs.contains(projectID) },
            set: { isSelected in
                if isSelected {
                    selectedProjectIDs.insert(projectID)
                } else {
                    selectedProjectIDs.remove(projectID)
                }
            }
        )
    }

    func projectDetailHeader(_ project: ProjectRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.system(size: 28, weight: .medium)).foregroundStyle(AppTheme.accent)
                .frame(width: 50, height: 50)
                .background(AppTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(project.title).font(.title3.bold())
                    if case let .unavailable(reason) = project.availability {
                        projectUnavailableBadge(reason: reason)
                    }
                }
                Text(project.path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(project.path)
                    .accessibilityLabel("项目路径 \(project.path)")
            }
            Spacer(minLength: 0)
            Button { openRuns(for: project) } label: { Label("查看配置", systemImage: "play.rectangle") }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("管理 \(project.title) 的运行配置")
                .help("在运行配置页面筛选并管理此项目的运行配置")
            projectActionsMenu(project)
        }
        .accessibilityElement(children: .contain)
    }

    func clearProjectFilters() {
        projectSearchText = ""
    }

    func openProject(_ project: ProjectRecord) {
        clearProjectFilters()
        selectedProjectID = project.id
        requestRoute(.projects)
    }

    func openRuns(for project: ProjectRecord) {
        runSearchText = ""
        runStatusFilter = .all
        runProjectFilterID = project.id
        selectRoute(.configurations)
    }

    func projectRunConfigurations(_ project: ProjectRecord) -> some View {
        let configurations = runCoordinator.runConfigurations(projectID: project.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("运行配置 (\(configurations.count))").font(.headline)
                Spacer()
                Button("新建配置") {
                    beginCreatingRunConfiguration()
                    runConfigurationProjectID = project.id
                }
                .disabled(projectsModel.mutationsArePaused)
            }
            if configurations.isEmpty {
                ContentUnavailableView("尚无运行配置", systemImage: "play.rectangle", description: Text("为此项目保存启动命令与工作目录。"))
            }
            ForEach(configurations) { configuration in
                Button {
                    selectedRunConfigurationID = configuration.id
                    isRunDetailVisible = true
                    openRuns(for: project)
                } label: {
                    HStack(spacing: 12) {
                        runConfigurationLogo(configuration, size: 32)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(configuration.name).fontWeight(.medium)
                            Text(configuration.command).font(.caption.monospaced())
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        projectRunStatusBadge(runCoordinator.session(for: configuration.id)?.state ?? .inactive, isEnabled: configuration.isEnabled)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(14).contentShape(Rectangle())
                    .background(AppTheme.innerCard.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看运行配置 \(configuration.name)")
            }
        }
    }

    func selectFirstProjectIfNeeded() {
        if let selectedProjectID, visibleProjects.contains(where: { $0.id == selectedProjectID }) {
            return
        }
        selectedProjectID = visibleProjects.first?.id
    }

    func chooseProjectDirectories() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = "添加"
        panel.message = "选择一个或多个项目目录作为工作区目录锚点。"
        panel.begin { response in
            guard response == .OK else { return }
            projectsModel.addDirect(panel.urls)
        }
    }

}
