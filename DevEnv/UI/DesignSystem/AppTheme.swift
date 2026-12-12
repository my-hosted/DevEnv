import AppKit
import SwiftUI

enum AppAppearance: String, CaseIterable {
    case light
    case dark
    case system

    static let storageKey = "appAppearance"

    var title: String {
        switch self {
        case .light: "浅色"
        case .dark: "深色"
        case .system: "跟随系统"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }

    @MainActor
    func apply(to target: any NSAppearanceCustomization = NSApplication.shared) {
        target.appearance = nsAppearance
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .system
    }
}

/// DevEnv 视觉设计系统（DEC-013: A）：
/// - 深色模式：矿物炭蓝 Sequoia 质感（对齐 t1-tree-focus）
/// - 浅色模式：清爽浅色外框 + 深炭高对比终端画布（对齐 t3-master-stack）
enum AppTheme {
    static let accent = adaptive(
        light: NSColor(red: 0.00, green: 0.48, blue: 1.00, alpha: 1),
        dark: NSColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1)
    )
    static let accentProminent = adaptive(
        light: NSColor(red: 0.00, green: 0.48, blue: 1.00, alpha: 1),
        dark: NSColor(red: 0.055, green: 0.647, blue: 0.914, alpha: 1)
    )
    static let canvas = adaptive(
        light: NSColor(red: 0.933, green: 0.949, blue: 0.969, alpha: 1),
        dark: NSColor(red: 0.039, green: 0.059, blue: 0.094, alpha: 1)
    )
    static let sidebar = adaptive(
        light: NSColor(red: 0.910, green: 0.933, blue: 0.961, alpha: 1),
        dark: NSColor(red: 0.067, green: 0.094, blue: 0.141, alpha: 1)
    )
    static let toolbar = adaptive(
        light: NSColor(red: 0.980, green: 0.984, blue: 0.992, alpha: 1),
        dark: NSColor(red: 0.071, green: 0.098, blue: 0.145, alpha: 1)
    )
    static let cardSubtle = adaptive(
        light: NSColor(white: 1, alpha: 0.72),
        dark: NSColor(red: 0.078, green: 0.110, blue: 0.165, alpha: 0.85)
    )
    static let cardSurface = adaptive(
        light: NSColor(white: 1, alpha: 0.94),
        dark: NSColor(red: 0.075, green: 0.106, blue: 0.161, alpha: 0.96)
    )
    static let cardRaised = adaptive(
        light: NSColor(white: 1, alpha: 1),
        dark: NSColor(red: 0.094, green: 0.133, blue: 0.200, alpha: 0.98)
    )
    static let innerCard = adaptive(
        light: NSColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.055),
        dark: NSColor(white: 1, alpha: 0.06)
    )
    static let border = adaptive(
        light: NSColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.10),
        dark: NSColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 0.16)
    )
    static let borderStrong = adaptive(
        light: NSColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.16),
        dark: NSColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 0.26)
    )

    // 深炭高对比终端画布（浅色与深色模式下均保持高可读深炭质感）
    static let terminalCanvas = adaptive(
        light: NSColor(red: 0.067, green: 0.090, blue: 0.133, alpha: 1),
        dark: NSColor(red: 0.039, green: 0.059, blue: 0.090, alpha: 1)
    )
    static let terminalHeader = adaptive(
        light: NSColor(red: 0.102, green: 0.137, blue: 0.196, alpha: 1),
        dark: NSColor(red: 0.071, green: 0.098, blue: 0.145, alpha: 1)
    )
    static let terminalFooter = adaptive(
        light: NSColor(red: 0.086, green: 0.118, blue: 0.173, alpha: 1),
        dark: NSColor(red: 0.063, green: 0.090, blue: 0.137, alpha: 1)
    )
    static let terminalCardSurface = adaptive(
        light: NSColor(red: 0.071, green: 0.094, blue: 0.137, alpha: 1),
        dark: NSColor(red: 0.043, green: 0.067, blue: 0.106, alpha: 1)
    )
    static let terminalBorder = adaptive(
        light: NSColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.18),
        dark: NSColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 0.18)
    )

    static let statusRunning = adaptive(
        light: NSColor(red: 0.082, green: 0.502, blue: 0.239, alpha: 1),
        dark: NSColor(red: 0.290, green: 0.871, blue: 0.502, alpha: 1)
    )
    static let statusReady = adaptive(
        light: NSColor(red: 0.008, green: 0.518, blue: 0.780, alpha: 1),
        dark: NSColor(red: 0.220, green: 0.741, blue: 0.973, alpha: 1)
    )
    static let statusError = adaptive(
        light: NSColor(red: 0.863, green: 0.149, blue: 0.149, alpha: 1),
        dark: NSColor(red: 0.973, green: 0.443, blue: 0.443, alpha: 1)
    )
    static let statusWarning = adaptive(
        light: NSColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1),
        dark: NSColor(red: 0.984, green: 0.749, blue: 0.141, alpha: 1)
    )

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

extension View {
    func overviewCard(cornerRadius: CGFloat = 12) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(AppTheme.cardSurface)
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(AppTheme.border)
                }
        }
    }
}

func listenerBindingText(_ binding: ListenerBinding) -> String {
    let rawAddress = if binding.address == "*" {
        binding.family == .ipv4 ? "0.0.0.0" : "::"
    } else {
        binding.address
    }
    let address = binding.family == .ipv6 ? "[\(rawAddress)]" : rawAddress
    return "\(address):\(binding.port)"
}

struct ListenerExposureIcon: View {
    @State private var isShowingExplanation = false

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.caption.weight(.bold))
            .foregroundStyle(.orange)
            .padding(7)
            .background(Color.orange.opacity(0.17), in: Circle())
            .contentShape(Circle())
            .onHover { isShowingExplanation = $0 }
            .popover(isPresented: $isShowingExplanation, arrowEdge: .bottom) {
                Text("可能可被局域网访问。仅依据监听地址范围判断，未验证防火墙或其他设备的实际可达性。")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(width: 280, alignment: .leading)
            }
            .accessibilityLabel("可能可被局域网访问")
            .accessibilityHint("仅依据监听地址范围判断，未验证实际可达性")
    }
}

// MARK: - 品牌 Logo 推断与统一渲染（AGENTS.md 红线：严格复用 Assets.xcassets 现有资源）

func devEnvRuntimeBrandForProcessName(_ processName: String) -> (assetName: String, color: Color)? {
    let trimmed = processName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let executable = URL(fileURLWithPath: trimmed).lastPathComponent.lowercased()
    guard !executable.isEmpty else { return nil }
    return devEnvRuntimeBrandID(forExecutable: executable).flatMap(devEnvRuntimeBrand)
}

func devEnvRunConfigurationBrand(_ configuration: ProjectRunConfiguration) -> (assetName: String, color: Color)? {
    devEnvRuntimeBrandID(forCommand: configuration.command).flatMap(devEnvRuntimeBrand)
}

func devEnvRuntimeBrandID(forCommand command: String) -> String? {
    let segments = devEnvCommandSegments(command)
    for tokens in segments {
        guard let executable = devEnvSegmentExecutable(tokens) else { continue }
        if let brandID = devEnvRuntimeBrandID(forExecutable: executable) {
            return brandID
        }
    }
    return nil
}

private func devEnvCommandSegments(_ command: String) -> [[String]] {
    var segments: [[String]] = []
    var currentSegment: [String] = []
    var currentToken = ""
    var quote: Character?
    var escaping = false

    func flushToken() {
        guard !currentToken.isEmpty else { return }
        currentSegment.append(currentToken)
        currentToken = ""
    }

    func flushSegment() {
        flushToken()
        guard !currentSegment.isEmpty else { return }
        segments.append(currentSegment)
        currentSegment = []
    }

    let chars = Array(command)
    var index = 0
    while index < chars.count {
        let ch = chars[index]
        if escaping {
            currentToken.append(ch)
            escaping = false
            index += 1
            continue
        }
        if let activeQuote = quote {
            if ch == "\\" && activeQuote == "\"" {
                escaping = true
            } else if ch == activeQuote {
                quote = nil
            } else {
                currentToken.append(ch)
            }
            index += 1
            continue
        }
        if ch == "\\" {
            escaping = true
            index += 1
            continue
        }
        if ch == "\"" || ch == "'" {
            quote = ch
            index += 1
            continue
        }
        if ch == "\n" || ch == "\r" || ch == ";" || ch == "|" {
            flushSegment()
            if ch == "|", index + 1 < chars.count, chars[index + 1] == "|" {
                index += 2
            } else {
                index += 1
            }
            continue
        }
        if ch == "&", index + 1 < chars.count, chars[index + 1] == "&" {
            flushSegment()
            index += 2
            continue
        }
        if ch.isWhitespace {
            flushToken()
            index += 1
            continue
        }
        currentToken.append(ch)
        index += 1
    }
    flushSegment()
    return segments
}

private func devEnvSegmentExecutable(_ tokens: [String]) -> String? {
    let wrappers: Set<String> = [
        "env", "nohup", "exec", "time", "command", "caffeinate", "sudo", "arch",
    ]
    let wrappersWithValueFlag: Set<String> = ["-u", "-C", "-S", "-g", "-p"]
    let setupBuiltins: Set<String> = [
        "source", ".", "export", "unset", "cd", "set", "eval", "alias",
        "ulimit", "umask", "mkdir", "rm", "cp", "mv", "chmod", "true", "false",
        "echo", "printf", "sleep", "nvm", "fnm", "mise", "asdf", "rbenv", "pyenv", "conda",
    ]

    var index = 0
    while index < tokens.count {
        let token = tokens[index]
        if token == "--" {
            index += 1
            continue
        }
        if devEnvIsEnvAssignment(token) {
            index += 1
            continue
        }
        let base = URL(fileURLWithPath: token).lastPathComponent.lowercased()
        if wrappers.contains(base) {
            index += 1
            while index < tokens.count {
                let next = tokens[index]
                if next == "--" {
                    index += 1
                    break
                }
                if devEnvIsEnvAssignment(next) {
                    index += 1
                    continue
                }
                if next.hasPrefix("-") {
                    index += 1
                    if wrappersWithValueFlag.contains(next), index < tokens.count {
                        index += 1
                    }
                    continue
                }
                break
            }
            continue
        }
        if base == "dotenv" || base == "dotenvx" {
            index += 1
            while index < tokens.count {
                let next = tokens[index]
                if next == "--" {
                    index += 1
                    break
                }
                if next == "run" {
                    index += 1
                    continue
                }
                if next.hasPrefix("-") {
                    index += 1
                    if ["-e", "-f", "-p", "--env", "--env-file"].contains(next), index < tokens.count {
                        index += 1
                    }
                    continue
                }
                break
            }
            continue
        }
        if setupBuiltins.contains(base) {
            return nil
        }
        return base
    }
    return nil
}

private func devEnvIsEnvAssignment(_ token: String) -> Bool {
    guard let equalIndex = token.firstIndex(of: "="), equalIndex > token.startIndex else { return false }
    let key = token[..<equalIndex]
    guard let first = key.first, first.isLetter || first == "_" else { return false }
    return key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
}

private func devEnvRuntimeBrandID(forExecutable executable: String) -> String? {
    let nodeExecutables: Set<String> = [
        "node", "nodejs", "npm", "npx", "pnpm", "pnpx", "yarn", "yarnpkg", "bun", "bunx", "deno",
        "vite", "next", "nuxt", "tsx", "ts-node", "nest", "webpack", "turbo", "esbuild", "rollup",
        "parcel", "astro", "svelte-kit", "remix", "react-scripts", "ng", "vue-cli-service",
        "nodemon", "pm2", "umi", "taro", "dumi", "storybook",
    ]
    if nodeExecutables.contains(executable) || devEnvMatchesVersionedBinary(executable, prefix: "node") {
        return "node"
    }

    let pythonExecutables: Set<String> = [
        "python", "python2", "python3", "pypy", "pypy3", "uv", "poetry", "pipenv", "pdm", "hatch",
        "rye", "pip", "pip3", "uvicorn", "gunicorn", "hypercorn", "daphne", "fastapi", "flask",
        "django-admin", "manage.py", "celery", "pytest", "streamlit", "gradio", "jupyter", "mkdocs",
    ]
    if pythonExecutables.contains(executable) || devEnvMatchesVersionedBinary(executable, prefix: "python") {
        return "python"
    }

    let goExecutables: Set<String> = [
        "go", "air", "golangci-lint", "gin", "realize", "templ", "dlv",
    ]
    if goExecutables.contains(executable) {
        return "go"
    }

    let javaExecutables: Set<String> = [
        "java", "javac", "mvn", "mvnw", "gradle", "gradlew", "sbt", "jbang", "spring", "quarkus",
    ]
    if javaExecutables.contains(executable) {
        return "java"
    }

    let rustExecutables: Set<String> = [
        "cargo", "rustc", "trunk", "dx", "bacon",
    ]
    if rustExecutables.contains(executable) {
        return "rust"
    }

    let rubyExecutables: Set<String> = [
        "ruby", "bundle", "bundler", "rails", "rake", "puma", "unicorn", "thin", "sidekiq",
        "foreman", "jekyll", "rspec",
    ]
    if rubyExecutables.contains(executable) || devEnvMatchesVersionedBinary(executable, prefix: "ruby") {
        return "ruby"
    }

    let luaExecutables: Set<String> = [
        "lua", "luajit", "openresty", "resty", "luarocks", "lapis",
    ]
    if luaExecutables.contains(executable) || devEnvMatchesVersionedBinary(executable, prefix: "lua") {
        return "lua"
    }

    return nil
}

private func devEnvMatchesVersionedBinary(_ executable: String, prefix: String) -> Bool {
    guard executable.hasPrefix(prefix), executable.count > prefix.count else { return false }
    let suffix = executable.dropFirst(prefix.count)
    guard let first = suffix.first, first.isNumber else { return false }
    return suffix.allSatisfy { $0.isNumber || $0 == "." }
}

func devEnvRuntimeBrand(_ id: String) -> (assetName: String, color: Color)? {
    switch id {
    case "node": ("RuntimeNodeLogo", Color(red: 0.37, green: 0.63, blue: 0.31))
    case "python": ("RuntimePythonLogo", Color(red: 0.22, green: 0.46, blue: 0.67))
    case "go": ("RuntimeGoLogo", Color(red: 0, green: 0.68, blue: 0.85))
    case "java": ("RuntimeJavaLogo", Color(red: 0.26, green: 0.45, blue: 0.57))
    case "rust": ("RuntimeRustLogo", .primary)
    case "ruby": ("RuntimeRubyLogo", Color(red: 0.80, green: 0.20, blue: 0.18))
    case "lua": ("RuntimeLuaLogo", Color(red: 0.17, green: 0.18, blue: 0.45))
    default: nil
    }
}

func devEnvRuntimeLogo(
    _ brand: (assetName: String, color: Color),
    size: CGFloat = 48,
    padding: CGFloat = 8,
    cornerRadius: CGFloat = 11
) -> some View {
    ZStack {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(brand.color.opacity(0.10))
        Image(brand.assetName)
            .resizable()
            .scaledToFit()
            .foregroundStyle(brand.color)
            .padding(padding)
    }
    .frame(width: size, height: size)
    .overlay {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .stroke(brand.color.opacity(0.12))
    }
    .accessibilityHidden(true)
}
