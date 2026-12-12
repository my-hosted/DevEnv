import AppKit
import SwiftUI

extension ContentView {
    var settingsPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    Text("外观")
                        .font(.headline)
                    Text("选择应用界面的显示模式")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("主题模式")
                            .fontWeight(.medium)
                        Text("选择后立即生效")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("主题模式", selection: $appAppearance) {
                        ForEach(AppAppearance.allCases, id: \.self) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                }
                .padding(10)
            }

            HStack(spacing: 12) {
                Image(systemName: "terminal")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 技能与本地控制")
                        .font(.headline)
                    Text("向本机 AI 工具暴露受限控制接口并自动同步 devenv SKILL")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("启用本地控制服务")
                                .fontWeight(.medium)
                            Text(localControlStatusSubtitle)
                                .font(.callout)
                                .foregroundStyle(localControlController.lastError != nil ? .red : .secondary)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Toggle("启用本地控制服务", isOn: localControlEnabledBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("允许 AI 读取工作区账号凭证")
                                .fontWeight(.medium)
                            Text("允许本地控制接口在显式传参（--reveal）时返回工作区关联账号密码；关闭后仍可查询脱敏账号摘要")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("允许 AI 读取工作区账号凭证", isOn: localControlAllowAccountCredentialsBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!localControlController.isEnabled)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("启动时自动同步 AI SKILL")
                                .fontWeight(.medium)
                            Text("将 devenv SKILL 同步到 ~/.agents/skills/devenv 并为已检测到的 Agent 工具建立软链")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("启动时自动同步 AI SKILL", isOn: autoSyncSkillBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text("devenv SKILL")
                                        .fontWeight(.medium)
                                    Text(skillController.report.primaryState.displayTitle)
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(skillStatusColor.opacity(0.14), in: Capsule())
                                        .foregroundStyle(skillStatusColor)
                                }
                                Text(skillVersionSummary)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Text(skillController.report.primaryPath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Spacer()
                            HStack(spacing: 8) {
                                if skillController.report.hasAnyConflict {
                                    Button("覆盖更新") {
                                        skillController.sync(force: true)
                                    }
                                    .buttonStyle(.borderedProminent)
                                } else if skillController.report.primaryState == .notInstalled
                                    || skillController.report.primaryState == .updateAvailable {
                                    Button(skillController.report.primaryState == .notInstalled ? "安装" : "更新") {
                                        skillController.sync(force: false)
                                    }
                                    .buttonStyle(.borderedProminent)
                                } else {
                                    Button("重新安装") {
                                        skillController.sync(force: true)
                                    }
                                }
                                if skillController.report.primaryState != .notInstalled {
                                    Button("卸载", role: .destructive) {
                                        skillController.uninstall(force: false)
                                    }
                                    .disabled(skillController.report.primaryState.isConflict || skillController.isBusy)
                                }
                            }
                            .disabled(skillController.isBusy)
                        }

                        if let message = skillController.lastError ?? skillController.report.actionMessage,
                           !message.isEmpty {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(skillController.lastError != nil ? .red : .secondary)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("CLI 软链")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Text(skillController.report.cliLink.linkPath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(skillController.report.cliLink.state.displayTitle)
                                    .font(.caption)
                                    .foregroundStyle(linkStatusColor(skillController.report.cliLink.state))
                            }
                            let detectedAgents = skillController.report.agentLinks.filter { $0.state != .notDetected }
                            if !detectedAgents.isEmpty {
                                ForEach(detectedAgents) { agent in
                                    HStack(spacing: 8) {
                                        Text(agent.displayName)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                        Text(agent.linkPath)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(agent.state.displayTitle)
                                            .font(.caption)
                                            .foregroundStyle(linkStatusColor(agent.state))
                                    }
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 6)
                }
                .padding(10)
            }

            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    Text("端口刷新设置")
                        .font(.headline)
                    Text("在存在运行中服务或查看端口占用页时，定时更新 TCP 监听端口状态")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("定时刷新")
                                .fontWeight(.medium)
                            Text("关闭后保留当前的刷新间隔；空闲时不会轮询端口")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("定时刷新", isOn: $settingsDraft.isEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("前台刷新间隔")
                                .fontWeight(.medium)
                            Text("应用处于活动状态时")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Stepper(value: foregroundSeconds, in: AutoRefreshSettings.foregroundRange) {
                            Text("\(settingsDraft.foregroundSeconds) 秒")
                                .monospacedDigit()
                                .frame(width: 64, alignment: .trailing)
                        }
                        .fixedSize()
                        .accessibilityLabel("前台刷新间隔")
                        .accessibilityValue("\(settingsDraft.foregroundSeconds) 秒")
                    }
                    .disabled(!settingsDraft.isEnabled)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("后台刷新间隔")
                                .fontWeight(.medium)
                            Text("应用非活动、隐藏或最小化时")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Stepper(value: backgroundSeconds, in: AutoRefreshSettings.backgroundRange) {
                            Text("\(settingsDraft.backgroundSeconds) 秒")
                                .monospacedDigit()
                                .frame(width: 64, alignment: .trailing)
                        }
                        .fixedSize()
                        .accessibilityLabel("后台刷新间隔")
                        .accessibilityValue("\(settingsDraft.backgroundSeconds) 秒")
                    }
                    .disabled(!settingsDraft.isEnabled)
                }
                .padding(10)
            }

            if settingsDraft != autoRefreshSettings {
                HStack {
                    Text("端口刷新设置尚未保存")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("保存") {
                        saveSettings()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    Text("检查更新")
                        .font(.headline)
                    Text("从 GitHub Releases 检查并下载新版本")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("自动检查更新")
                                .fontWeight(.medium)
                            Text("启动时检查一次，发现新版本时提示")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("自动检查更新", isOn: $autoCheckForUpdates)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.vertical, 6)

                    Divider()
                        .padding(.vertical, 14)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("当前版本")
                                .fontWeight(.medium)
                            Text(appVersionDisplay)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("立即检查更新…") {
                            NotificationCenter.default.post(name: .devEnvCheckForUpdates, object: nil)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .padding(10)
            }
        }
        .frame(maxWidth: 640)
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
        if saving {
            saveSettings()
        } else {
            settingsDraft = autoRefreshSettings
        }
        isShowingSettingsExitConfirmation = false
        self.pendingRoute = nil
        self.pendingTerminalFocus = nil
        if let terminalFocus {
            applyTerminalFocus(
                configuration: terminalFocus.configuration,
                exitGridIfNeeded: terminalFocus.exitGridIfNeeded
            )
        } else {
            selectRoute(pendingRoute)
        }
    }

}
