import AppKit
import SwiftUI

/// 终端顶栏轻量「🔑 账号速查」Popover（DEC-012: A，对齐 plan-a-light.png）：
/// 展示当前服务所属工作区的全部关联账号，密码默认掩码，支持单条显隐、一键复制与直开登录页。
struct TerminalAccountQuickPopover: View {
    let workspaceName: String
    let accounts: [WorkspaceAccount]
    let onManageAll: () -> Void

    @State private var revealedAccountIDs: Set<String> = []
    @State private var copiedKey: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("\(workspaceName) · 关联账号 (\(accounts.count))", systemImage: "key.fill")
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("管理全部 →") {
                    onManageAll()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(AppTheme.innerCard.opacity(0.6))

            Divider().opacity(0.6)

            if accounts.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "person.2")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                    Text("当前工作区暂无关联账号")
                        .font(.callout.weight(.medium))
                    Text("在「关联账号」中维护多角色开发测试账号后，可在此一键复制而不离开终端。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("前往添加账号") {
                        onManageAll()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(20)
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(accounts) { account in
                            accountRow(account)
                            if account.id != accounts.last?.id {
                                Divider().opacity(0.45)
                            }
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
        }
        .frame(width: 344)
        .onDisappear {
            revealedAccountIDs.removeAll()
        }
    }

    private func accountRow(_ account: WorkspaceAccount) -> some View {
        let isRevealed = revealedAccountIDs.contains(account.id)
        let usernameKey = "u:\(account.id)"
        let passwordKey = "p:\(account.id)"

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(account.displayTitle)
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)
                if account.isDefault {
                    Text("默认")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(AppTheme.accent.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 4)
                if let loginURL = account.loginURL, !loginURL.isEmpty,
                   let parsed = projectRunBrowserURL(loginURL) {
                    Button {
                        NSWorkspace.shared.open(parsed)
                    } label: {
                        Label("登录页", systemImage: "globe")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(AppTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("在默认浏览器打开：\(loginURL)")
                }
            }

            HStack(spacing: 8) {
                Text(account.username)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                quickCopyPill(
                    title: copiedKey == usernameKey ? "已复制" : "复制账号",
                    copied: copiedKey == usernameKey
                ) {
                    copySecret(account.username, key: usernameKey)
                }
            }

            if let password = account.password, !password.isEmpty {
                HStack(spacing: 6) {
                    if isRevealed {
                        Text(password)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                    } else {
                        Text("••••••••")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        if isRevealed {
                            revealedAccountIDs.remove(account.id)
                        } else {
                            revealedAccountIDs.insert(account.id)
                        }
                    } label: {
                        Text(isRevealed ? "隐藏" : "显示")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(AppTheme.innerCard, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isRevealed ? "隐藏 \(account.displayTitle) 密码" : "显示 \(account.displayTitle) 密码")

                    quickCopyPill(
                        title: copiedKey == passwordKey ? "已复制" : "复制密码",
                        copied: copiedKey == passwordKey
                    ) {
                        copySecret(password, key: passwordKey)
                    }
                }
            }

            if let note = account.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func quickCopyPill(title: String, copied: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(copied ? AppTheme.statusRunning : AppTheme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    (copied ? AppTheme.statusRunning : AppTheme.accent).opacity(0.11),
                    in: RoundedRectangle(cornerRadius: 5)
                )
        }
        .buttonStyle(.plain)
    }

    private func copySecret(_ value: String, key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedKey = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedKey == key {
                copiedKey = nil
            }
        }
    }
}
