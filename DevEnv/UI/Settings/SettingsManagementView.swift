import AppKit
import SwiftUI

extension ContentView {
    var settingsPageView: some View {
        let hasUnsavedDraft = settingsDraft != autoRefreshSettings
        return VStack(spacing: 0) {
            managementTopBar {
                managementPageTitle(.settings)
                if hasUnsavedDraft {
                    Text("端口刷新设置未保存")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.statusWarning)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(AppTheme.statusWarning.opacity(0.14), in: Capsule())
                }
            } trailing: {
                if hasUnsavedDraft {
                    Button("放弃修改") {
                        settingsDraft = autoRefreshSettings
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()

                    Button("保存设置") {
                        saveSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                }
                returnToTerminalTopBarButton
            }

            ScrollView {
                settingsPage
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
            }
            .id(MainRoute.settings)
            .background(AppTheme.canvas)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    var settingsPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            settingsFormSection(title: "外观", subtitle: "选择应用界面与终端画布的显示模式，切换后对所有运行中终端即时生效") {
                VStack(spacing: 0) {
                    settingsFormRow(
                        title: "主题模式",
                        subtitle: "选择后立即生效"
                    ) {
                        Picker("主题模式", selection: $appAppearance) {
                            ForEach(AppAppearance.allCases, id: \.self) { appearance in
                                Text(appearance.title).tag(appearance)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 248)
                    }

                    Divider().opacity(0.45).padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("配色预设")
                                .font(.system(size: 13, weight: .medium))
                            Text("5 套浅色与深色配套主题，切换后即时同步应用界面与全部运行中终端")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 124), spacing: 8)],
                            spacing: 8
                        ) {
                            ForEach(AppThemePreset.allCases) { preset in
                                let isSelected = appThemePreset == preset
                                let swatches = preset.previewSwatches(for: appColorScheme)
                                Button {
                                    AppThemePreset.setCurrent(preset)
                                    appThemePreset = preset
                                } label: {
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack(spacing: 4) {
                                            Text(preset.title)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Spacer(minLength: 2)
                                            if isSelected {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(AppTheme.accent)
                                            }
                                        }

                                        Text(preset.subtitle)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)

                                        HStack(spacing: 5) {
                                            ForEach(Array(swatches.enumerated()), id: \.offset) { _, color in
                                                Circle()
                                                    .fill(color)
                                                    .frame(width: 12, height: 12)
                                                    .overlay(
                                                        Circle()
                                                            .stroke(Color.primary.opacity(0.16), lineWidth: 0.75)
                                                    )
                                            }
                                            Spacer(minLength: 0)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        isSelected ? AppTheme.accent.opacity(0.10) : AppTheme.innerCard,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(
                                                isSelected ? AppTheme.accent : AppTheme.border,
                                                lineWidth: isSelected ? 1.5 : 1
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(preset.title)（\(preset.subtitle)）")
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    Divider().opacity(0.45).padding(.leading, 14)

                    settingsFormRow(
                        title: "终端外观",
                        subtitle: "默认跟随应用浅/深色；开启「始终深色」可在浅色界面中保留深炭终端"
                    ) {
                        Picker("终端外观", selection: $terminalColorSchemePreference) {
                            ForEach(TerminalColorSchemePreference.allCases, id: \.self) { preference in
                                Text(preference.title).tag(preference)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 196)
                    }

                    Divider().opacity(0.45).padding(.leading, 14)

                    settingsFormRow(
                        title: "终端字号",
                        subtitle: "支持在终端界面按 ⌘+ / ⌘- / ⌘0 即时热缩放，对全部运行中终端立即生效"
                    ) {
                        HStack(spacing: 8) {
                            if abs(terminalFontSize - TerminalFontSettings.defaultSize) > 0.01 {
                                Button("重置") {
                                    terminalFontSize = TerminalFontSettings.defaultSize
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Stepper(
                                value: Binding(
                                    get: { Int(TerminalFontSettings.clamped(terminalFontSize)) },
                                    set: { terminalFontSize = TerminalFontSettings.clamped(Double($0)) }
                                ),
                                in: Int(TerminalFontSettings.minSize) ... Int(TerminalFontSettings.maxSize)
                            ) {
                                Text("\(Int(TerminalFontSettings.clamped(terminalFontSize))) pt")
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .frame(width: 44, alignment: .trailing)
                            }
                            .fixedSize()
                            .accessibilityLabel("终端字号")
                            .accessibilityValue("\(Int(TerminalFontSettings.clamped(terminalFontSize))) pt")
                        }
                    }
                }
            }

            settingsFormSection(
                title: "AI 技能与本地控制",
                subtitle: "向本机 AI 工具暴露受限控制接口并自动同步 devenv SKILL"
            ) {
                VStack(spacing: 0) {
                    settingsFormRow(
                        title: "启用本地控制服务",
                        subtitle: localControlStatusSubtitle,
                        subtitleColor: localControlController.lastError != nil ? AppTheme.statusError : .secondary,
                        selectableSubtitle: true
                    ) {
                        Toggle("启用本地控制服务", isOn: localControlEnabledBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    Divider().opacity(0.45).padding(.leading, 14)

                    settingsFormRow(
                        title: "允许 AI 读取工作区账号凭证",
                        subtitle: "允许本地控制接口在显式传参（--reveal）时返回工作区关联账号密码；关闭后仍可查询脱敏账号摘要"
                    ) {
                        Toggle("允许 AI 读取工作区账号凭证", isOn: localControlAllowAccountCredentialsBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!localControlController.isEnabled)
                    }

                    Divider().opacity(0.45).padding(.leading, 14)

                    settingsFormRow(
                        title: "启动时自动同步 AI SKILL",
                        subtitle: "将 devenv SKILL 同步到 ~/.agents/skills/devenv 并为已检测到的 Agent 工具建立软链"
                    ) {
                        Toggle("启动时自动同步 AI SKILL", isOn: autoSyncSkillBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    Divider().opacity(0.45).padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text("devenv SKILL")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(skillController.report.primaryState.displayTitle)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(skillStatusColor.opacity(0.14), in: Capsule())
                                        .foregroundStyle(skillStatusColor)
                                }
                                Text(skillVersionSummary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Text(skillController.report.primaryPath)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 8)
                            HStack(spacing: 6) {
                                if skillController.report.hasAnyConflict {
                                    Button("覆盖更新") {
                                        skillController.sync(force: true)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                } else if skillController.report.primaryState == .notInstalled
                                    || skillController.report.primaryState == .updateAvailable {
                                    Button(skillController.report.primaryState == .notInstalled ? "安装" : "更新") {
                                        skillController.sync(force: false)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                } else {
                                    Button("重新安装") {
                                        skillController.sync(force: true)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                if skillController.report.primaryState != .notInstalled {
                                    Button("卸载", role: .destructive) {
                                        skillController.uninstall(force: false)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(skillController.report.primaryState.isConflict || skillController.isBusy)
                                }
                            }
                            .disabled(skillController.isBusy)
                        }

                        if let message = skillController.lastError ?? skillController.report.actionMessage,
                           !message.isEmpty {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(skillController.lastError != nil ? AppTheme.statusError : .secondary)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            settingsLinkStatusRow(
                                label: "CLI 软链",
                                path: skillController.report.cliLink.linkPath,
                                statusTitle: skillController.report.cliLink.state.displayTitle,
                                statusColor: linkStatusColor(skillController.report.cliLink.state)
                            )
                            let detectedAgents = skillController.report.agentLinks.filter { $0.state != .notDetected }
                            ForEach(detectedAgents) { agent in
                                settingsLinkStatusRow(
                                    label: agent.displayName,
                                    path: agent.linkPath,
                                    statusTitle: agent.state.displayTitle,
                                    statusColor: linkStatusColor(agent.state)
                                )
                            }
                        }
                        .padding(10)
                        .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }

            settingsFormSection(
                title: "端口刷新设置",
                subtitle: "仅在存在运行中服务或查看端口占用页时定时更新 TCP 监听端口，空闲时零轮询"
            ) {
                VStack(spacing: 0) {
                    settingsFormRow(
                        title: "定时刷新",
                        subtitle: "关闭后保留当前的刷新间隔；空闲时不会轮询端口"
                    ) {
                        Toggle("定时刷新", isOn: $settingsDraft.isEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    Divider().opacity(0.45).padding(.leading, 14)

                    settingsFormRow(
                        title: "前台刷新间隔",
                        subtitle: "应用处于活动状态时"
                    ) {
                        Stepper(value: foregroundSeconds, in: AutoRefreshSettings.foregroundRange) {
                            Text("\(settingsDraft.foregroundSeconds) 秒")
                                .font(.system(size: 12.5, design: .monospaced))
                                .frame(width: 58, alignment: .trailing)
                        }
                        .fixedSize()
                        .accessibilityLabel("前台刷新间隔")
                        .accessibilityValue("\(settingsDraft.foregroundSeconds) 秒")
                    }
                    .disabled(!settingsDraft.isEnabled)
                    .opacity(settingsDraft.isEnabled ? 1 : 0.5)

                    Divider().opacity(0.45).padding(.leading, 14)

                    settingsFormRow(
                        title: "后台刷新间隔",
                        subtitle: "应用非活动、隐藏或最小化时"
                    ) {
                        Stepper(value: backgroundSeconds, in: AutoRefreshSettings.backgroundRange) {
                            Text("\(settingsDraft.backgroundSeconds) 秒")
                                .font(.system(size: 12.5, design: .monospaced))
                                .frame(width: 58, alignment: .trailing)
                        }
                        .fixedSize()
                        .accessibilityLabel("后台刷新间隔")
                        .accessibilityValue("\(settingsDraft.backgroundSeconds) 秒")
                    }
                    .disabled(!settingsDraft.isEnabled)
                    .opacity(settingsDraft.isEnabled ? 1 : 0.5)
                }
            }

            settingsFormSection(title: "软件更新", subtitle: "从 GitHub Releases 检查并下载新版本") {
                VStack(spacing: 0) {
                    settingsFormRow(
                        title: "自动检查更新",
                        subtitle: "启动时检查一次，发现新版本时提示"
                    ) {
                        Toggle("自动检查更新", isOn: $autoCheckForUpdates)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    Divider().opacity(0.45).padding(.leading, 14)

                    settingsFormRow(
                        title: "当前版本",
                        subtitle: appVersionDisplay
                    ) {
                        Button("立即检查更新…") {
                            NotificationCenter.default.post(name: .devEnvCheckForUpdates, object: nil)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func settingsFormSection<Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.border))
        }
    }

    private func settingsFormRow<Trailing: View>(
        title: String,
        subtitle: String,
        subtitleColor: Color = .secondary,
        selectableSubtitle: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if selectableSubtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(subtitleColor)
                        .textSelection(.enabled)
                } else {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(subtitleColor)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func settingsLinkStatusRow(
        label: String,
        path: String,
        statusTitle: String,
        statusColor: Color
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(statusTitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(statusColor)
        }
    }

    var localControlEnabledBinding: Binding<Bool> {
        Binding(
            get: { localControlController.isEnabled },
            set: { localControlController.setEnabled($0) }
        )
    }

    var localControlAllowAccountCredentialsBinding: Binding<Bool> {
        Binding(
            get: { localControlController.allowAccountCredentials },
            set: { localControlController.setAllowAccountCredentials($0) }
        )
    }

    var autoSyncSkillBinding: Binding<Bool> {
        Binding(
            get: { skillController.autoSyncOnLaunch },
            set: { skillController.setAutoSyncOnLaunch($0) }
        )
    }

    var localControlStatusSubtitle: String {
        if let error = localControlController.lastError {
            return "启动失败：\(error)"
        }
        if !localControlController.isEnabled {
            return "已停用（仅允许当前用户通过私有 Socket 0600 访问，不含删除操作）"
        }
        let state = localControlController.isListening ? "监听中" : "未监听"
        return "\(state) · \(localControlController.socketURL.path)"
    }

    var skillVersionSummary: String {
        let bundled = "内置 v\(skillController.report.bundledVersion)（Build \(skillController.report.bundledBuild)）"
        if let installed = skillController.report.installedVersion {
            return "已安装 v\(installed)（Build \(skillController.report.installedBuild ?? "?")） · \(bundled)"
        }
        return bundled
    }

    var skillStatusColor: Color {
        switch skillController.report.primaryState {
        case .upToDate: .green
        case .updateAvailable: .blue
        case .locallyModified, .unmanagedConflict: .orange
        case .notInstalled: .secondary
        case .bundleSourceMissing: .red
        }
    }

    func linkStatusColor(_ state: SkillLinkState) -> Color {
        switch state {
        case .linked: .green
        case .conflict: .orange
        case .missing, .skippedMountedVolume, .unavailable, .notDetected: .secondary
        }
    }

    var appVersionDisplay: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, !build.isEmpty {
            return "\(version)（Build \(build)）"
        }
        return version
    }

    var foregroundSeconds: Binding<Int> {
        Binding(
            get: { settingsDraft.foregroundSeconds },
            set: { value in
                settingsDraft.foregroundSeconds = value
                settingsDraft.backgroundSeconds = max(settingsDraft.backgroundSeconds, value)
            }
        )
    }

    var backgroundSeconds: Binding<Int> {
        Binding(
            get: { settingsDraft.backgroundSeconds },
            set: { settingsDraft.backgroundSeconds = max($0, settingsDraft.foregroundSeconds) }
        )
    }

    func saveSettings() {
        let normalized = AutoRefreshSettings(
            isEnabled: settingsDraft.isEnabled,
            foregroundSeconds: settingsDraft.foregroundSeconds,
            backgroundSeconds: settingsDraft.backgroundSeconds
        )
        normalized.save()
        autoRefreshSettings = normalized
        settingsDraft = normalized
        if autoRefreshSettings.isEnabled {
            refreshDynamicPortsIfNeeded()
        }
    }

    var settingsExitConfirmation: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("设置尚未保存")
                    .font(.title3.bold())
                Spacer()
                Button {
                    isShowingSettingsExitConfirmation = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭并继续编辑")
            }

            Text("修改需要保存后才会生效。直接离开将放弃已修改的内容。")
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("放弃修改", role: .destructive) {
                    leaveSettings(saving: false)
                }
                Button("保存并离开") {
                    leaveSettings(saving: true)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 430)
    }

    func leaveSettings(saving: Bool) {
        guard let pendingRoute else { return }
        let terminalFocus = pendingTerminalFocus
        let targetWorkspaceID = pendingRouteWorkspaceID
        if saving {
            saveSettings()
        } else {
            settingsDraft = autoRefreshSettings
        }
        isShowingSettingsExitConfirmation = false
        self.pendingRoute = nil
        self.pendingRouteWorkspaceID = nil
        self.pendingTerminalFocus = nil
        if let terminalFocus {
            applyTerminalFocus(
                configuration: terminalFocus.configuration,
                exitGridIfNeeded: terminalFocus.exitGridIfNeeded
            )
        } else {
            if let targetWorkspaceID {
                _ = projectsModel.selectWorkspace(targetWorkspaceID)
            }
            selectRoute(pendingRoute)
        }
    }

}
