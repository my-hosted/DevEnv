import AppKit
import SwiftUI

extension ContentView {
    func resetWorkspaceAccountDraft() {
        isEditingWorkspaceAccountForm = false
        editingWorkspaceAccountID = nil
        workspaceAccountDraftLabel = ""
        workspaceAccountDraftUsername = ""
        workspaceAccountDraftPassword = ""
        workspaceAccountDraftPasswordVisible = false
        workspaceAccountDraftLoginURL = ""
        workspaceAccountDraftNote = ""
        workspaceAccountDraftIsDefault = false
        workspaceAccountDraftError = nil
    }

    func beginAddingWorkspaceAccount() {
        editingWorkspaceAccountID = nil
        workspaceAccountDraftLabel = ""
        workspaceAccountDraftUsername = ""
        workspaceAccountDraftPassword = ""
        workspaceAccountDraftPasswordVisible = false
        workspaceAccountDraftLoginURL = ""
        workspaceAccountDraftNote = ""
        workspaceAccountDraftIsDefault = projectsModel.currentWorkspaceAccounts.isEmpty
        workspaceAccountDraftError = nil
        isEditingWorkspaceAccountForm = true
    }

    func beginEditingWorkspaceAccount(_ account: WorkspaceAccount) {
        editingWorkspaceAccountID = account.id
        workspaceAccountDraftLabel = account.label ?? ""
        workspaceAccountDraftUsername = account.username
        workspaceAccountDraftPassword = account.password ?? ""
        workspaceAccountDraftPasswordVisible = false
        workspaceAccountDraftLoginURL = account.loginURL ?? ""
        workspaceAccountDraftNote = account.note ?? ""
        workspaceAccountDraftIsDefault = account.isDefault
        workspaceAccountDraftError = nil
        isEditingWorkspaceAccountForm = true
    }

    @discardableResult
    func commitWorkspaceAccountDraft() -> Bool {
        let trimmedUsername = workspaceAccountDraftUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUsername.isEmpty else {
            workspaceAccountDraftError = "账号不能为空"
            return false
        }
        guard !trimmedUsername.contains("\0"),
              !workspaceAccountDraftLabel.contains("\0"),
              !workspaceAccountDraftPassword.contains("\0"),
              !workspaceAccountDraftLoginURL.contains("\0"),
              !workspaceAccountDraftNote.contains("\0") else {
            workspaceAccountDraftError = "账号信息包含无效字符"
            return false
        }

        let targetID = editingWorkspaceAccountID ?? UUID().uuidString
        let account = WorkspaceAccount(
            id: targetID,
            label: workspaceAccountDraftLabel,
            username: trimmedUsername,
            password: workspaceAccountDraftPassword,
            loginURL: workspaceAccountDraftLoginURL,
            note: workspaceAccountDraftNote,
            isDefault: workspaceAccountDraftIsDefault
        )
        guard projectsModel.upsertWorkspaceAccount(account, in: projectsModel.currentWorkspace.id) != nil else {
            workspaceAccountDraftError = projectsModel.operationError ?? "保存关联账号失败"
            return false
        }
        resetWorkspaceAccountDraft()
        return true
    }

    func setDefaultWorkspaceAccount(id: String) {
        _ = projectsModel.setDefaultWorkspaceAccount(id: id, in: projectsModel.currentWorkspace.id)
    }

    func deleteWorkspaceAccount(id: String) {
        guard projectsModel.deleteWorkspaceAccount(id: id, in: projectsModel.currentWorkspace.id) else { return }
        revealedWorkspaceAccountIDs.remove(id)
        if editingWorkspaceAccountID == id {
            resetWorkspaceAccountDraft()
        }
    }

    func copyAccountSecret(_ value: String, feedbackKey: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedAccountFeedbackKey = feedbackKey
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedAccountFeedbackKey == feedbackKey {
                copiedAccountFeedbackKey = nil
            }
        }
    }

    var workspaceAccountsPage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                workspaceTabs
                Spacer(minLength: 0)
                Button {
                    beginAddingWorkspaceAccount()
                } label: {
                    Label("添加账号", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(projectsModel.document.workspaces.isEmpty || projectsModel.mutationsArePaused)
                .padding(.trailing, 4)
            }
            .padding(.horizontal, 14).padding(.top, 10)
            Divider().opacity(0.6)

            if let storageError = projectsModel.storageError {
                runStorageErrorView(storageError)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(AppTheme.accent)
                            Text("工作区「\(projectsModel.currentWorkspace.name)」的关联账号可供本工作区所有服务共用，用于日常复制与 AI 在未登录时按需查询。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(AppTheme.accent.opacity(0.14))
                        }

                        if let error = projectsModel.operationError, !isEditingWorkspaceAccountForm {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.orange)
                        }

                        if isEditingWorkspaceAccountForm {
                            workspaceAccountEditorForm
                        }

                        let accounts = projectsModel.currentWorkspaceAccounts
                        if accounts.isEmpty && !isEditingWorkspaceAccountForm {
                            ContentUnavailableView {
                                Label("暂无关联账号", systemImage: "person.2")
                            } description: {
                                Text("为工作区添加开发/测试登录账号，支持多角色标签、默认账号、密码掩码与一键复制。")
                            } actions: {
                                Button("添加账号", action: beginAddingWorkspaceAccount)
                                    .buttonStyle(.borderedProminent)
                                    .disabled(projectsModel.mutationsArePaused)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(accounts) { account in
                                    workspaceAccountCard(account)
                                }
                            }
                        }
                    }
                    .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider().opacity(0.6)
            HStack {
                Text("共 \(projectsModel.currentWorkspaceAccounts.count) 个关联账号")
                Spacer()
                if let preferred = projectsModel.currentWorkspace.preferredAccount {
                    Text("默认优先：\(preferred.displayTitle)")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(18)
        }
        .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.accent.opacity(0.10)))
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .background(AppTheme.canvas)
        .onDisappear {
            revealedWorkspaceAccountIDs.removeAll()
        }
    }

    func workspaceAccountCard(_ account: WorkspaceAccount) -> some View {
        let isRevealed = revealedWorkspaceAccountIDs.contains(account.id)
        let usernameCopyKey = "username:\(account.id)"
        let passwordCopyKey = "password:\(account.id)"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(account.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                if account.isDefault {
                    Text("默认")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(AppTheme.accent.opacity(0.14), in: Capsule())
                        .foregroundStyle(AppTheme.accent)
                }
                Spacer(minLength: 4)
                if !account.isDefault {
                    Button {
                        setDefaultWorkspaceAccount(id: account.id)
                    } label: {
                        Label("设为默认", systemImage: "star")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(projectsModel.mutationsArePaused)
                    .help("设为默认账号")
                    .accessibilityLabel("将 \(account.displayTitle) 设为默认账号")
                }
                Button {
                    beginEditingWorkspaceAccount(account)
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(projectsModel.mutationsArePaused)
                .help("编辑账号")
                .accessibilityLabel("编辑账号 \(account.displayTitle)")
                Button {
                    deleteWorkspaceAccount(id: account.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.red)
                .disabled(projectsModel.mutationsArePaused)
                .help("删除账号")
                .accessibilityLabel("删除账号 \(account.displayTitle)")
            }

            HStack(spacing: 8) {
                Text("账号")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)
                Text(account.username)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    copyAccountSecret(account.username, feedbackKey: usernameCopyKey)
                } label: {
                    Label(copiedAccountFeedbackKey == usernameCopyKey ? "已复制" : "复制账号", systemImage: copiedAccountFeedbackKey == usernameCopyKey ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(copiedAccountFeedbackKey == usernameCopyKey ? .green : .secondary)
                .help("复制账号")
                .accessibilityLabel("复制账号 \(account.displayTitle)")
            }

            HStack(spacing: 8) {
                Text("密码")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)
                if let password = account.password, !password.isEmpty {
                    if isRevealed {
                        Text(password)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(1)
                    } else {
                        Text("••••••••")
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        if isRevealed {
                            revealedWorkspaceAccountIDs.remove(account.id)
                        } else {
                            revealedWorkspaceAccountIDs.insert(account.id)
                        }
                    } label: {
                        Label(isRevealed ? "隐藏" : "显示", systemImage: isRevealed ? "eye.slash" : "eye")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(isRevealed ? "隐藏密码" : "显示密码")
                    .accessibilityLabel(isRevealed ? "隐藏 \(account.displayTitle) 密码" : "显示 \(account.displayTitle) 密码")
                    Button {
                        copyAccountSecret(password, feedbackKey: passwordCopyKey)
                    } label: {
                        Label(copiedAccountFeedbackKey == passwordCopyKey ? "已复制" : "复制密码", systemImage: copiedAccountFeedbackKey == passwordCopyKey ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(copiedAccountFeedbackKey == passwordCopyKey ? .green : .secondary)
                    .help("复制密码")
                    .accessibilityLabel("复制 \(account.displayTitle) 密码")
                } else {
                    Text("未设置")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }

            if let loginURL = account.loginURL, !loginURL.isEmpty {
                HStack(spacing: 8) {
                    Text("入口")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    if let parsedURL = projectRunBrowserURL(loginURL) {
                        Button {
                            NSWorkspace.shared.open(parsedURL)
                        } label: {
                            Label(loginURL, systemImage: "safari")
                                .font(.callout)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppTheme.accent)
                        .help("在默认浏览器打开登录页")
                    } else {
                        Text(loginURL)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }

            if let note = account.note, !note.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text("备注")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08))
        }
    }

    var workspaceAccountEditorForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editingWorkspaceAccountID == nil ? "新增关联账号" : "编辑关联账号")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.accent)

            TextField("角色/标签（可选，例如：管理员 / 商家端 / 普通用户）", text: $workspaceAccountDraftLabel)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            TextField("账号（必填：用户名 / 邮箱 / 手机号）", text: $workspaceAccountDraftUsername)
                .textFieldStyle(.plain)
                .font(.body.monospaced())
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            HStack(spacing: 6) {
                Group {
                    if workspaceAccountDraftPasswordVisible {
                        TextField("密码（可选，免密或固定验证码可留空）", text: $workspaceAccountDraftPassword)
                    } else {
                        SecureField("密码（可选，免密或固定验证码可留空）", text: $workspaceAccountDraftPassword)
                    }
                }
                .textFieldStyle(.plain)
                .font(.body.monospaced())
                Button {
                    workspaceAccountDraftPasswordVisible.toggle()
                } label: {
                    Image(systemName: workspaceAccountDraftPasswordVisible ? "eye.slash" : "eye")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(workspaceAccountDraftPasswordVisible ? "隐藏密码" : "显示密码")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            TextField("专属登录页（可选，例如：http://localhost:3000/login）", text: $workspaceAccountDraftLoginURL)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            TextField("备注（可选，如：验证码固定 123456、租户码 demo）", text: $workspaceAccountDraftNote)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11)) }

            Toggle("设为工作区默认账号", isOn: $workspaceAccountDraftIsDefault)
                .toggleStyle(.checkbox)
                .font(.callout)

            if let error = workspaceAccountDraftError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Button("取消") { resetWorkspaceAccountDraft() }
                    .buttonStyle(.bordered)
                Spacer()
                Button(editingWorkspaceAccountID == nil ? "添加此账号" : "保存修改") {
                    _ = commitWorkspaceAccountDraft()
                }
                .buttonStyle(.borderedProminent)
                .disabled(projectsModel.mutationsArePaused)
            }
        }
        .padding(14)
        .background(AppTheme.accent.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.accent.opacity(0.18))
        }
    }

}
