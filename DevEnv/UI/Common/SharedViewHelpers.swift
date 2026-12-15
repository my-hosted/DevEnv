import AppKit
import SwiftUI

extension ContentView {
    // MARK: - 通用辅助

    @discardableResult
    func selectWorkspaceForRun(_ configurationID: String) -> Bool {
        guard let configuration = runCoordinator.runConfigurations().first(where: { $0.id == configurationID }) else {
            return false
        }
        guard projectsModel.selectWorkspace(configuration.workspaceID) else {
            return false
        }
        runProjectFilterID = nil
        runSearchText = ""
        runStatusFilter = .all
        return true
    }

    func runConfigurationBrand(_ configuration: ProjectRunConfiguration) -> (assetName: String, color: Color)? {
        let project = configuration.associatedProject(in: projectsModel.records)
        return devEnvRunConfigurationBrand(
            configuration,
            projectRoot: project?.path,
            projectProfile: project.map { projectsModel.profile(for: $0) }
        )
    }

    @ViewBuilder
    func projectBrandIcon(_ project: ProjectRecord, size: CGFloat = 28) -> some View {
        let profile = projectsModel.profile(for: project)
        if let runtimeID = profile.primaryRuntimeID,
           let brand = devEnvRuntimeBrand(runtimeID) {
            devEnvRuntimeLogo(
                brand,
                size: size,
                padding: size * 7 / 40,
                cornerRadius: size * 9 / 40
            )
        } else {
            let symbol = profile.topology == .multiDirectory ? "square.stack.3d.up" : "folder.fill"
            Image(systemName: symbol)
                .font(.system(size: size * 0.48, weight: .medium))
                .foregroundStyle(AppTheme.accent)
                .frame(width: size, height: size)
                .background(AppTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: size * 9 / 40, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: size * 9 / 40, style: .continuous)
                        .stroke(AppTheme.accent.opacity(0.14))
                }
                .accessibilityHidden(true)
        }
    }

    func overviewRunColor(_ state: ProjectRunSessionState) -> Color {
        switch state {
        case .starting: .blue
        case .running: .green
        case .ready: .blue
        case .stopping: .orange
        case .stopFailed: .red
        case .restarting: .blue
        case .restartFailed: .red
        case .stopped: .secondary
        case .launchFailed: .red
        case let .exited(code): code == 0 ? .secondary : .red
        case .inactive: .secondary
        }
    }

    func projectRunStateTitle(_ state: ProjectRunSessionState) -> String {
        switch state {
        case .inactive: "未启动"
        case .starting: "启动中"
        case .running: "执行中"
        case .ready: "终端就绪"
        case .stopping: "停止中"
        case .stopFailed: "停止失败"
        case .restarting: "重启中"
        case .restartFailed: "重启失败"
        case .stopped: "已结束"
        case let .exited(code): code == 0 ? "已退出" : "异常退出"
        case .launchFailed: "启动失败"
        }
    }

    func repositoryStateText(_ state: ProjectRepositoryState) -> String {
        switch state {
        case let .branch(branch): branch
        case let .detached(commit): "detached \(commit)"
        case .nonGit: "非 Git 项目"
        case .unknown: "Git 未知"
        }
    }

    func activeRunPortsText(_ run: ActiveRunMonitorItem) -> String {
        guard run.session.state == .running || run.session.state == .ready else { return "—" }
        guard let bindings = run.bindings else { return "未知" }
        let ports = Set(bindings.map(\.port)).sorted()
        return ports.isEmpty ? "无监听端口" : formattedPortList(ports)
    }

    func activeRunMemoryText(_ run: ActiveRunMonitorItem) -> String {
        guard run.session.state == .running || run.session.state == .ready else { return "—" }
        guard let bytes = run.session.physicalMemoryBytes else { return "未知" }
        return byteCount(bytes)
    }

    func activeRunDurationText(_ run: ActiveRunMonitorItem, now: Date) -> String {
        guard run.session.state == .running, let startedAt = run.session.startedAt else { return "—" }
        return runDuration(from: startedAt, now: now)
    }

    func runDuration(from start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds < 60 { return "<1 分钟" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remainder) 分"
    }

    func gitLogo(size: CGFloat) -> some View {
        runtimeLogo((assetName: "GitLogo", color: .orange), size: size, padding: size * 0.2, cornerRadius: size * 0.22)
    }

    func runtimeLogo(
        _ brand: (assetName: String, color: Color), size: CGFloat = 48,
        padding: CGFloat = 8, cornerRadius: CGFloat = 11
    ) -> some View {
        devEnvRuntimeLogo(brand, size: size, padding: padding, cornerRadius: cornerRadius)
    }

    func runningApplicationIcon(for pids: [Int32]) -> NSImage? {
        for pid in pids {
            if let icon = NSRunningApplication(processIdentifier: pid)?.icon { return icon }
        }
        return nil
    }

    func listenerBindingBadge(_ binding: ListenerBinding) -> some View {
        let tint = binding.family == .ipv4 ? Color.blue : Color.purple

        return HStack(spacing: 6) {
            Text(binding.family.rawValue)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .fixedSize(horizontal: true, vertical: false)
            Text(listenerBindingText(binding))
                .font(.caption.monospaced())
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .layoutPriority(1)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            if !binding.isLoopback {
                ListenerExposureIcon()
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.primary.opacity(0.08))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func copyButton(_ value: String, help: String) -> some View {
        Button {
            copy(value)
        } label: {
            Label(copiedPath == value ? "已复制" : "复制", systemImage: copiedPath == value ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .focused($focusedCopyPath, equals: value)
        .help(help)
    }

    func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        copiedPath = path
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedPath == path { copiedPath = nil }
        }
    }

    func formatted(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    func byteCount(_ bytes: UInt64?) -> String {
        guard let bytes else { return "读取失败" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}

/// 管理页左右分栏共用拖拽分隔条（DEC-019）：
/// 6pt 命中热区、1pt→2.5pt 悬停/拖拽高亮、双击还原默认宽度并清除持久化、
/// 挂载 `.blocksWindowFillDoubleClick()` 防误触窗口铺满，并在 `.onDisappear` 成对弹出光标防泄漏。
struct ManagementSplitHandle: View {
    let layout: ManagementSplitPaneLayout
    let totalWidth: CGFloat
    @Binding var storedDetailWidth: CGFloat?
    let accessibilityLabelText: String
    let helpText: String
    let onCommitWidth: (CGFloat?) -> Void

    @State private var isHovering = false
    @State private var dragStartDetailWidth: CGFloat?

    var body: some View {
        let isActive = isHovering || dragStartDetailWidth != nil
        ZStack {
            AppTheme.cardSurface
            Rectangle()
                .fill(isActive ? AppTheme.accent.opacity(0.65) : AppTheme.border)
                .frame(width: isActive ? 2.5 : 1)
                .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .blocksWindowFillDoubleClick()
        .onHover { hovering in
            guard hovering != isHovering else { return }
            isHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .onDisappear {
            if isHovering {
                isHovering = false
                NSCursor.pop()
            }
            dragStartDetailWidth = nil
        }
        .onTapGesture(count: 2) {
            dragStartDetailWidth = nil
            storedDetailWidth = nil
            onCommitWidth(nil)
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartDetailWidth == nil {
                        dragStartDetailWidth = layout.resolvedDetailWidth(
                            storedWidth: storedDetailWidth,
                            totalWidth: totalWidth
                        )
                    }
                    let startWidth = dragStartDetailWidth ?? layout.resolvedDetailWidth(
                        storedWidth: storedDetailWidth,
                        totalWidth: totalWidth
                    )
                    storedDetailWidth = layout.clampedDetailWidth(
                        startWidth - value.translation.width,
                        totalWidth: totalWidth
                    )
                }
                .onEnded { value in
                    defer { dragStartDetailWidth = nil }
                    guard let startWidth = dragStartDetailWidth else { return }
                    let finalWidth = layout.clampedDetailWidth(
                        startWidth - value.translation.width,
                        totalWidth: totalWidth
                    )
                    storedDetailWidth = finalWidth
                    onCommitWidth(finalWidth)
                }
        )
        .help(helpText)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHint("左右拖动以调整两侧宽度，双击还原默认比例")
    }
}
