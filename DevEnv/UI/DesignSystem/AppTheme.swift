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

/// 终端外观偏好（DEC-018: C）：默认跟随应用浅/深色，可选「始终深色」即时热切换。
enum TerminalColorSchemePreference: String, CaseIterable {
    case followApp
    case alwaysDark

    static let storageKey = "terminalColorSchemePreference"

    var title: String {
        switch self {
        case .followApp: "跟随应用"
        case .alwaysDark: "始终深色"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .followApp
    }

    func resolvedColorScheme(appColorScheme: ColorScheme) -> ColorScheme {
        switch self {
        case .followApp: appColorScheme
        case .alwaysDark: .dark
        }
    }

    func resolvesToDark(appearance: NSAppearance?) -> Bool {
        switch self {
        case .alwaysDark:
            return true
        case .followApp:
            guard let appearance else { return false }
            return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }
}

/// 终端字号偏好与字体解析（DEC-012: A）：支持 ⌘+ / ⌘- / ⌘0 与设置页即时热缩放，零重启作用于全部终端会话。
enum TerminalFontSettings {
    static let storageKey = "terminalFontSize"
    static let defaultSize: Double = 13
    static let minSize: Double = 10
    static let maxSize: Double = 24
    static let step: Double = 1

    private static let preferredFontFamilyName: String? = {
        let fontFamilies = NSFontManager.shared.availableFontFamilies
            .filter { $0.hasSuffix("Nerd Font Mono") }.sorted() + ["MesloLGS NF"]
        return fontFamilies.first { NSFont(name: $0, size: CGFloat(defaultSize)) != nil }
    }()

    static func clamped(_ size: Double) -> Double {
        guard size.isFinite else { return defaultSize }
        return min(max(size.rounded(), minSize), maxSize)
    }

    static func load(from defaults: UserDefaults = .standard) -> Double {
        guard defaults.object(forKey: storageKey) != nil else { return defaultSize }
        let raw = defaults.double(forKey: storageKey)
        return raw > 0 ? clamped(raw) : defaultSize
    }

    static func save(_ size: Double, to defaults: UserDefaults = .standard) {
        defaults.set(clamped(size), forKey: storageKey)
    }

    static func zoomedIn(from size: Double) -> Double {
        clamped(clamped(size) + step)
    }

    static func zoomedOut(from size: Double) -> Double {
        clamped(clamped(size) - step)
    }

    static func resolvedFont(size: Double) -> NSFont {
        let pointSize = CGFloat(clamped(size))
        if let familyName = preferredFontFamilyName,
           let custom = NSFont(name: familyName, size: pointSize) {
            return custom
        }
        return NSFont.monospacedSystemFont(ofSize: pointSize, weight: .regular)
    }
}

/// 8-bit sRGB 颜色元组（供 SwiftTerm 16-bit ANSI 调色板转换与单元测试复用）。
struct TerminalRGB: Equatable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// SwiftTerm 实体 sRGB 色板（浅色高对比柔和画布 & 深色矿物炭蓝画布）。
struct TerminalPalette: Equatable {
    enum Style: Equatable {
        case light
        case dark
    }

    let style: Style
    let background: NSColor
    let foreground: NSColor
    let caret: NSColor
    let caretText: NSColor
    let selectionBackground: NSColor
    let ansiRGB: [TerminalRGB]

    static func == (lhs: TerminalPalette, rhs: TerminalPalette) -> Bool {
        lhs.style == rhs.style
    }

    /// 浅色模式终端色板：柔和冷白画布 `#FAFBFD` + 深石板墨字 `#1E293B` +
    /// 专为浅底压深调校的 GitHub / Xcode Light 高对比 ANSI 16 色板（WCAG AA+ 可读，绝不发白）。
    static let light = TerminalPalette(
        style: .light,
        background: NSColor(srgbRed: 0.980, green: 0.984, blue: 0.992, alpha: 1),
        foreground: NSColor(srgbRed: 0.118, green: 0.161, blue: 0.231, alpha: 1),
        caret: NSColor(srgbRed: 0.000, green: 0.478, blue: 1.000, alpha: 1),
        caretText: NSColor(srgbRed: 0.980, green: 0.984, blue: 0.992, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.000, green: 0.478, blue: 1.000, alpha: 0.24),
        ansiRGB: [
            // Normal 0...7
            TerminalRGB(0x1E, 0x29, 0x3B), // Black
            TerminalRGB(0xCF, 0x22, 0x2E), // Red
            TerminalRGB(0x11, 0x63, 0x29), // Green
            TerminalRGB(0x9A, 0x67, 0x00), // Yellow / Amber
            TerminalRGB(0x09, 0x69, 0xDA), // Blue
            TerminalRGB(0x82, 0x50, 0xDF), // Magenta
            TerminalRGB(0x1B, 0x7C, 0x83), // Cyan
            TerminalRGB(0x57, 0x60, 0x6A), // White (Muted Slate)
            // Bright 8...15 (SwiftTerm useBrightColors 将粗体映射至此，须保持高对比不发白)
            TerminalRGB(0x64, 0x74, 0x8B), // Bright Black
            TerminalRGB(0xA4, 0x0E, 0x26), // Bright Red
            TerminalRGB(0x1A, 0x7F, 0x37), // Bright Green
            TerminalRGB(0x7D, 0x4E, 0x00), // Bright Yellow
            TerminalRGB(0x05, 0x50, 0xAE), // Bright Blue
            TerminalRGB(0x66, 0x39, 0xBA), // Bright Magenta
            TerminalRGB(0x0D, 0x6E, 0x75), // Bright Cyan
            TerminalRGB(0x33, 0x41, 0x55), // Bright White (Deep Slate)
        ]
    )

    /// 深色模式终端色板：与 `AppTheme.terminalCanvas` 深色 `#0A0F17` 无缝融合，消除 `#000000` 拼缝。
    static let dark = TerminalPalette(
        style: .dark,
        background: NSColor(srgbRed: 0.039, green: 0.059, blue: 0.090, alpha: 1),
        foreground: NSColor(srgbRed: 0.886, green: 0.910, blue: 0.941, alpha: 1),
        caret: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1),
        caretText: NSColor(srgbRed: 0.039, green: 0.059, blue: 0.090, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 0.30),
        ansiRGB: [
            // Normal 0...7
            TerminalRGB(0x33, 0x41, 0x55), // Black
            TerminalRGB(0xF8, 0x71, 0x71), // Red
            TerminalRGB(0x4A, 0xDE, 0x80), // Green
            TerminalRGB(0xFB, 0xBF, 0x24), // Yellow
            TerminalRGB(0x60, 0xA5, 0xFA), // Blue
            TerminalRGB(0xC0, 0x84, 0xFC), // Magenta
            TerminalRGB(0x22, 0xD3, 0xEE), // Cyan
            TerminalRGB(0xCB, 0xD5, 0xE1), // White
            // Bright 8...15
            TerminalRGB(0x64, 0x74, 0x8B), // Bright Black
            TerminalRGB(0xFC, 0xA5, 0xA5), // Bright Red
            TerminalRGB(0x86, 0xEF, 0xAC), // Bright Green
            TerminalRGB(0xFD, 0xE0, 0x47), // Bright Yellow
            TerminalRGB(0x93, 0xC5, 0xFD), // Bright Blue
            TerminalRGB(0xD8, 0xB4, 0xFE), // Bright Magenta
            TerminalRGB(0x67, 0xE8, 0xF9), // Bright Cyan
            TerminalRGB(0xF8, 0xFA, 0xFC), // Bright White
        ]
    )
}

/// DevEnv 视觉设计系统（DEC-013 + DEC-018）：
/// - 深色模式：矿物炭蓝 Sequoia 质感 + `#0A0F17` 协调深色终端
/// - 浅色模式：清透浅色外框 + 默认柔和浅色终端（可选「始终深色」热切换）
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

    // 终端画布与工具条（默认原生自适应浅/深色；选择「始终深色」时由容器环境切换为暗色语义）
    static let terminalCanvas = adaptive(
        light: TerminalPalette.light.background,
        dark: TerminalPalette.dark.background
    )
    static let terminalHeader = adaptive(
        light: NSColor(srgbRed: 0.945, green: 0.961, blue: 0.976, alpha: 1),
        dark: NSColor(srgbRed: 0.071, green: 0.098, blue: 0.145, alpha: 1)
    )
    static let terminalFooter = adaptive(
        light: NSColor(srgbRed: 0.945, green: 0.961, blue: 0.976, alpha: 1),
        dark: NSColor(srgbRed: 0.063, green: 0.090, blue: 0.137, alpha: 1)
    )
    static let terminalCardSurface = adaptive(
        light: TerminalPalette.light.background,
        dark: NSColor(srgbRed: 0.043, green: 0.067, blue: 0.106, alpha: 1)
    )
    static let terminalBorder = adaptive(
        light: NSColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.12),
        dark: NSColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 0.18)
    )
    static let terminalErrorHeader = adaptive(
        light: NSColor(srgbRed: 0.996, green: 0.941, blue: 0.941, alpha: 1),
        dark: NSColor(srgbRed: 0.350, green: 0.110, blue: 0.130, alpha: 1)
    )
    static let terminalErrorText = adaptive(
        light: NSColor(srgbRed: 0.600, green: 0.106, blue: 0.106, alpha: 1),
        dark: NSColor(srgbRed: 1.000, green: 0.880, blue: 0.880, alpha: 1)
    )
    static let terminalControlFill = adaptive(
        light: NSColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.065),
        dark: NSColor(white: 1, alpha: 0.07)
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

/// 端口号统一无千分位纯数字展示（DEC-019: A，如 `3062`，无逗号、无前导 `:`）。
func formattedPort<T: BinaryInteger>(_ port: T) -> String {
    String(port)
}

/// 多端口简写列表（无千分位、无前导 `:`，默认以 ` · ` 分隔，如 `3062 · 5173`）。
func formattedPortList<T: BinaryInteger>(_ ports: [T], separator: String = " · ") -> String {
    ports.map { formattedPort($0) }.joined(separator: separator)
}

/// 进程 PID 统一无千分位纯数字展示（DEC-019: A，如 `29708` 而非 `29,708`）。
func formattedPID<T: BinaryInteger>(_ pid: T) -> String {
    String(pid)
}

/// 端口占用页单/多进程 PID 文案（无千分位逗号）。
func formattedPIDSummary(_ pids: [Int32]) -> String {
    guard !pids.isEmpty else { return "" }
    if pids.count == 1 {
        return "PID \(formattedPID(pids[0]))"
    }
    return "\(pids.count) 个进程 · PID \(pids.map { formattedPID($0) }.joined(separator: "、"))"
}

/// 终端详情抽屉托管进程 PID 摘要（无千分位逗号）。
func formattedOwnedPIDsText<C: Collection>(_ pids: C, limit: Int = 4) -> String where C.Element: BinaryInteger {
    let sorted = pids.sorted()
    guard !sorted.isEmpty else { return "" }
    let preview = sorted.prefix(limit).map { formattedPID($0) }.joined(separator: ", ")
    if sorted.count > limit {
        return "PID \(preview) 等 \(sorted.count) 个进程"
    }
    return "PID \(preview)"
}

func listenerBindingText(_ binding: ListenerBinding) -> String {
    let rawAddress = if binding.address == "*" {
        binding.family == .ipv4 ? "0.0.0.0" : "::"
    } else {
        binding.address
    }
    let address = binding.family == .ipv6 ? "[\(rawAddress)]" : rawAddress
    return "\(address):\(formattedPort(binding.port))"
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
