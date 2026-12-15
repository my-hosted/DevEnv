import AppKit
import os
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

/// DevEnv 主题配色预设：支持 5 套完整浅色/深色界面与终端色板热切换。
enum AppThemePreset: String, CaseIterable, Identifiable, Sendable {
    case graphiteStudio
    case connectedDepth
    case warmPaper
    case emeraldConsole
    case nordicIndigo

    static let storageKey = "appThemePreset"
    static let defaultPreset: Self = .graphiteStudio

    private static let currentLock = OSAllocatedUnfairLock<AppThemePreset>(
        initialState: Self.load(from: .standard)
    )

    var id: String { rawValue }

    var title: String {
        switch self {
        case .graphiteStudio: "Graphite Studio"
        case .connectedDepth: "Connected Depth"
        case .warmPaper: "Warm Paper"
        case .emeraldConsole: "Emerald Console"
        case .nordicIndigo: "Nordic Indigo"
        }
    }

    var subtitle: String {
        switch self {
        case .graphiteStudio: "原生中性灰"
        case .connectedDepth: "矿物炭蓝"
        case .warmPaper: "低蓝光暖调"
        case .emeraldConsole: "翡翠控制台"
        case .nordicIndigo: "午夜靛蓝"
        }
    }

    static var current: Self {
        currentLock.withLock { $0 }
    }

    static func setCurrent(_ preset: Self) {
        currentLock.withLock { $0 = preset }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? defaultPreset
    }

    /// 设置页预设卡片预览色点：[画布, 侧栏, 强调色, 运行态绿]
    func previewSwatches(for colorScheme: ColorScheme) -> [Color] {
        let isDark = colorScheme == .dark
        let p = uiPalette
        return [
            Color(nsColor: isDark ? p.canvasDark : p.canvasLight),
            Color(nsColor: isDark ? p.sidebarDark : p.sidebarLight),
            Color(nsColor: isDark ? p.accentDark : p.accentLight),
            Color(nsColor: isDark ? p.statusRunningDark : p.statusRunningLight),
        ]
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

/// SwiftTerm 实体 sRGB 色板（按 `AppThemePreset` 提供对应浅色/深色终端画布与 ANSI 16 色）。
struct TerminalPalette: Equatable {
    enum Style: Equatable {
        case light
        case dark
    }

    let preset: AppThemePreset
    let style: Style
    let background: NSColor
    let foreground: NSColor
    let caret: NSColor
    let caretText: NSColor
    let selectionBackground: NSColor
    let ansiRGB: [TerminalRGB]

    static func == (lhs: TerminalPalette, rhs: TerminalPalette) -> Bool {
        lhs.preset == rhs.preset && lhs.style == rhs.style
    }

    static var light: TerminalPalette {
        palette(preset: AppThemePreset.current, style: .light)
    }

    static var dark: TerminalPalette {
        palette(preset: AppThemePreset.current, style: .dark)
    }

    static func palette(preset: AppThemePreset, style: Style) -> TerminalPalette {
        switch (preset, style) {
        case (.graphiteStudio, .light): graphiteStudioLight
        case (.graphiteStudio, .dark): graphiteStudioDark
        case (.connectedDepth, .light): connectedDepthLight
        case (.connectedDepth, .dark): connectedDepthDark
        case (.warmPaper, .light): warmPaperLight
        case (.warmPaper, .dark): warmPaperDark
        case (.emeraldConsole, .light): emeraldConsoleLight
        case (.emeraldConsole, .dark): emeraldConsoleDark
        case (.nordicIndigo, .light): nordicIndigoLight
        case (.nordicIndigo, .dark): nordicIndigoDark
        }
    }

    // MARK: - 1. Graphite Studio

    private static let graphiteStudioLight = TerminalPalette(
        preset: .graphiteStudio,
        style: .light,
        background: NSColor(srgbRed: 0.980, green: 0.980, blue: 0.984, alpha: 1), // #FAFAFB
        foreground: NSColor(srgbRed: 0.094, green: 0.094, blue: 0.106, alpha: 1), // #18181B
        caret: NSColor(srgbRed: 0.145, green: 0.388, blue: 0.922, alpha: 1), // #2563EB
        caretText: NSColor(srgbRed: 0.980, green: 0.980, blue: 0.984, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.145, green: 0.388, blue: 0.922, alpha: 0.22),
        ansiRGB: [
            TerminalRGB(0x18, 0x18, 0x1B), TerminalRGB(0xDC, 0x26, 0x26),
            TerminalRGB(0x15, 0x80, 0x3D), TerminalRGB(0xA1, 0x62, 0x07),
            TerminalRGB(0x25, 0x63, 0xEB), TerminalRGB(0x7E, 0x22, 0xCE),
            TerminalRGB(0x0E, 0x74, 0x90), TerminalRGB(0x52, 0x52, 0x5B),
            TerminalRGB(0x63, 0x63, 0x6E), TerminalRGB(0xB9, 0x1C, 0x1C),
            TerminalRGB(0x16, 0x65, 0x34), TerminalRGB(0x85, 0x4D, 0x0E),
            TerminalRGB(0x1D, 0x4E, 0xD8), TerminalRGB(0x6B, 0x21, 0xA8),
            TerminalRGB(0x15, 0x5E, 0x75), TerminalRGB(0x3F, 0x3F, 0x46),
        ]
    )

    private static let graphiteStudioDark = TerminalPalette(
        preset: .graphiteStudio,
        style: .dark,
        background: NSColor(srgbRed: 0.051, green: 0.051, blue: 0.059, alpha: 1), // #0D0D0F
        foreground: NSColor(srgbRed: 0.894, green: 0.894, blue: 0.906, alpha: 1), // #E4E4E7
        caret: NSColor(srgbRed: 0.376, green: 0.647, blue: 0.980, alpha: 1), // #60A5FA
        caretText: NSColor(srgbRed: 0.051, green: 0.051, blue: 0.059, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.376, green: 0.647, blue: 0.980, alpha: 0.30),
        ansiRGB: [
            TerminalRGB(0x3F, 0x3F, 0x46), TerminalRGB(0xF8, 0x71, 0x71),
            TerminalRGB(0x4A, 0xDE, 0x80), TerminalRGB(0xFB, 0xBF, 0x24),
            TerminalRGB(0x60, 0xA5, 0xFA), TerminalRGB(0xC0, 0x84, 0xFC),
            TerminalRGB(0x22, 0xD3, 0xEE), TerminalRGB(0xD4, 0xD4, 0xD8),
            TerminalRGB(0x71, 0x71, 0x7A), TerminalRGB(0xFC, 0xA5, 0xA5),
            TerminalRGB(0x86, 0xEF, 0xAC), TerminalRGB(0xFD, 0xE0, 0x47),
            TerminalRGB(0x93, 0xC5, 0xFD), TerminalRGB(0xD8, 0xB4, 0xFE),
            TerminalRGB(0x67, 0xE8, 0xF9), TerminalRGB(0xFA, 0xFA, 0xFA),
        ]
    )

    // MARK: - 2. Connected Depth

    private static let connectedDepthLight = TerminalPalette(
        preset: .connectedDepth,
        style: .light,
        background: NSColor(srgbRed: 0.980, green: 0.984, blue: 0.992, alpha: 1), // #FAFBFD
        foreground: NSColor(srgbRed: 0.118, green: 0.161, blue: 0.231, alpha: 1), // #1E293B
        caret: NSColor(srgbRed: 0.000, green: 0.478, blue: 1.000, alpha: 1), // #007AFF
        caretText: NSColor(srgbRed: 0.980, green: 0.984, blue: 0.992, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.000, green: 0.478, blue: 1.000, alpha: 0.24),
        ansiRGB: [
            TerminalRGB(0x1E, 0x29, 0x3B), TerminalRGB(0xCF, 0x22, 0x2E),
            TerminalRGB(0x11, 0x63, 0x29), TerminalRGB(0x9A, 0x67, 0x00),
            TerminalRGB(0x09, 0x69, 0xDA), TerminalRGB(0x82, 0x50, 0xDF),
            TerminalRGB(0x1B, 0x7C, 0x83), TerminalRGB(0x57, 0x60, 0x6A),
            TerminalRGB(0x64, 0x74, 0x8B), TerminalRGB(0xA4, 0x0E, 0x26),
            TerminalRGB(0x1A, 0x7F, 0x37), TerminalRGB(0x7D, 0x4E, 0x00),
            TerminalRGB(0x05, 0x50, 0xAE), TerminalRGB(0x66, 0x39, 0xBA),
            TerminalRGB(0x0D, 0x6E, 0x75), TerminalRGB(0x33, 0x41, 0x55),
        ]
    )

    private static let connectedDepthDark = TerminalPalette(
        preset: .connectedDepth,
        style: .dark,
        background: NSColor(srgbRed: 0.039, green: 0.059, blue: 0.090, alpha: 1), // #0A0F17
        foreground: NSColor(srgbRed: 0.886, green: 0.910, blue: 0.941, alpha: 1), // #E2E8F0
        caret: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1), // #38BDF8
        caretText: NSColor(srgbRed: 0.039, green: 0.059, blue: 0.090, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 0.30),
        ansiRGB: [
            TerminalRGB(0x33, 0x41, 0x55), TerminalRGB(0xF8, 0x71, 0x71),
            TerminalRGB(0x4A, 0xDE, 0x80), TerminalRGB(0xFB, 0xBF, 0x24),
            TerminalRGB(0x60, 0xA5, 0xFA), TerminalRGB(0xC0, 0x84, 0xFC),
            TerminalRGB(0x22, 0xD3, 0xEE), TerminalRGB(0xCB, 0xD5, 0xE1),
            TerminalRGB(0x64, 0x74, 0x8B), TerminalRGB(0xFC, 0xA5, 0xA5),
            TerminalRGB(0x86, 0xEF, 0xAC), TerminalRGB(0xFD, 0xE0, 0x47),
            TerminalRGB(0x93, 0xC5, 0xFD), TerminalRGB(0xD8, 0xB4, 0xFE),
            TerminalRGB(0x67, 0xE8, 0xF9), TerminalRGB(0xF8, 0xFA, 0xFC),
        ]
    )

    // MARK: - 3. Warm Paper & Espresso

    private static let warmPaperLight = TerminalPalette(
        preset: .warmPaper,
        style: .light,
        background: NSColor(srgbRed: 0.980, green: 0.973, blue: 0.957, alpha: 1), // #FAF8F4
        foreground: NSColor(srgbRed: 0.161, green: 0.145, blue: 0.141, alpha: 1), // #292524
        caret: NSColor(srgbRed: 0.761, green: 0.349, blue: 0.102, alpha: 1), // #C2591A
        caretText: NSColor(srgbRed: 0.980, green: 0.973, blue: 0.957, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.761, green: 0.349, blue: 0.102, alpha: 0.22),
        ansiRGB: [
            TerminalRGB(0x29, 0x25, 0x24), TerminalRGB(0xB9, 0x1C, 0x1C),
            TerminalRGB(0x15, 0x80, 0x3D), TerminalRGB(0x9A, 0x5B, 0x08),
            TerminalRGB(0x1D, 0x4E, 0xD8), TerminalRGB(0x7E, 0x22, 0xCE),
            TerminalRGB(0x0F, 0x76, 0x6E), TerminalRGB(0x57, 0x53, 0x4E),
            TerminalRGB(0x6B, 0x65, 0x60), TerminalRGB(0x99, 0x1B, 0x1B),
            TerminalRGB(0x16, 0x65, 0x34), TerminalRGB(0x78, 0x35, 0x0F),
            TerminalRGB(0x1E, 0x40, 0xAF), TerminalRGB(0x6B, 0x21, 0xA8),
            TerminalRGB(0x11, 0x5E, 0x59), TerminalRGB(0x44, 0x40, 0x3C),
        ]
    )

    private static let warmPaperDark = TerminalPalette(
        preset: .warmPaper,
        style: .dark,
        background: NSColor(srgbRed: 0.071, green: 0.063, blue: 0.055, alpha: 1), // #12100E
        foreground: NSColor(srgbRed: 0.906, green: 0.898, blue: 0.894, alpha: 1), // #E7E5E4
        caret: NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1), // #F59E0B
        caretText: NSColor(srgbRed: 0.071, green: 0.063, blue: 0.055, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 0.28),
        ansiRGB: [
            TerminalRGB(0x44, 0x40, 0x3C), TerminalRGB(0xF8, 0x71, 0x71),
            TerminalRGB(0x4A, 0xDE, 0x80), TerminalRGB(0xFB, 0xBF, 0x24),
            TerminalRGB(0x60, 0xA5, 0xFA), TerminalRGB(0xD8, 0xB4, 0xFE),
            TerminalRGB(0x2D, 0xD4, 0xBF), TerminalRGB(0xD6, 0xD3, 0xD1),
            TerminalRGB(0x78, 0x71, 0x6C), TerminalRGB(0xFC, 0xA5, 0xA5),
            TerminalRGB(0x86, 0xEF, 0xAC), TerminalRGB(0xFD, 0xE0, 0x47),
            TerminalRGB(0x93, 0xC5, 0xFD), TerminalRGB(0xE9, 0xD5, 0xFF),
            TerminalRGB(0x5E, 0xEA, 0xD4), TerminalRGB(0xFA, 0xFA, 0xF9),
        ]
    )

    // MARK: - 4. Emerald Console

    private static let emeraldConsoleLight = TerminalPalette(
        preset: .emeraldConsole,
        style: .light,
        background: NSColor(srgbRed: 0.973, green: 0.984, blue: 0.980, alpha: 1), // #F8FBFA
        foreground: NSColor(srgbRed: 0.075, green: 0.165, blue: 0.141, alpha: 1), // #132A24
        caret: NSColor(srgbRed: 0.051, green: 0.580, blue: 0.533, alpha: 1), // #0D9488
        caretText: NSColor(srgbRed: 0.973, green: 0.984, blue: 0.980, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.051, green: 0.580, blue: 0.533, alpha: 0.22),
        ansiRGB: [
            TerminalRGB(0x13, 0x2A, 0x24), TerminalRGB(0xBE, 0x12, 0x3C),
            TerminalRGB(0x04, 0x78, 0x57), TerminalRGB(0x9A, 0x5B, 0x08),
            TerminalRGB(0x03, 0x69, 0xA1), TerminalRGB(0x7E, 0x22, 0xCE),
            TerminalRGB(0x0F, 0x76, 0x6E), TerminalRGB(0x43, 0x60, 0x58),
            TerminalRGB(0x52, 0x70, 0x68), TerminalRGB(0x9F, 0x12, 0x39),
            TerminalRGB(0x06, 0x5F, 0x46), TerminalRGB(0x78, 0x35, 0x0F),
            TerminalRGB(0x07, 0x59, 0x85), TerminalRGB(0x6B, 0x21, 0xA8),
            TerminalRGB(0x11, 0x5E, 0x59), TerminalRGB(0x2D, 0x4A, 0x42),
        ]
    )

    private static let emeraldConsoleDark = TerminalPalette(
        preset: .emeraldConsole,
        style: .dark,
        background: NSColor(srgbRed: 0.027, green: 0.055, blue: 0.047, alpha: 1), // #070E0C
        foreground: NSColor(srgbRed: 0.851, green: 0.922, blue: 0.898, alpha: 1), // #D9EBE5
        caret: NSColor(srgbRed: 0.176, green: 0.831, blue: 0.749, alpha: 1), // #2DD4BF
        caretText: NSColor(srgbRed: 0.027, green: 0.055, blue: 0.047, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.176, green: 0.831, blue: 0.749, alpha: 0.28),
        ansiRGB: [
            TerminalRGB(0x2D, 0x4A, 0x42), TerminalRGB(0xFB, 0x71, 0x85),
            TerminalRGB(0x34, 0xD3, 0x99), TerminalRGB(0xFB, 0xBF, 0x24),
            TerminalRGB(0x60, 0xA5, 0xFA), TerminalRGB(0xC0, 0x84, 0xFC),
            TerminalRGB(0x2D, 0xD4, 0xBF), TerminalRGB(0xC7, 0xDF, 0xD7),
            TerminalRGB(0x5C, 0x7C, 0x73), TerminalRGB(0xFD, 0xA4, 0xAF),
            TerminalRGB(0x6E, 0xE7, 0xB7), TerminalRGB(0xFD, 0xE0, 0x47),
            TerminalRGB(0x93, 0xC5, 0xFD), TerminalRGB(0xD8, 0xB4, 0xFE),
            TerminalRGB(0x5E, 0xEA, 0xD4), TerminalRGB(0xEC, 0xFD, 0xF5),
        ]
    )

    // MARK: - 5. Nordic Indigo

    private static let nordicIndigoLight = TerminalPalette(
        preset: .nordicIndigo,
        style: .light,
        background: NSColor(srgbRed: 0.976, green: 0.980, blue: 0.996, alpha: 1), // #F9FAFE
        foreground: NSColor(srgbRed: 0.118, green: 0.106, blue: 0.294, alpha: 1), // #1E1B4B
        caret: NSColor(srgbRed: 0.310, green: 0.275, blue: 0.898, alpha: 1), // #4F46E5
        caretText: NSColor(srgbRed: 0.976, green: 0.980, blue: 0.996, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.310, green: 0.275, blue: 0.898, alpha: 0.22),
        ansiRGB: [
            TerminalRGB(0x1E, 0x1B, 0x4B), TerminalRGB(0xBE, 0x12, 0x3C),
            TerminalRGB(0x15, 0x80, 0x3D), TerminalRGB(0x9A, 0x5B, 0x08),
            TerminalRGB(0x43, 0x38, 0xCA), TerminalRGB(0x7E, 0x22, 0xCE),
            TerminalRGB(0x0E, 0x74, 0x90), TerminalRGB(0x52, 0x52, 0x7A),
            TerminalRGB(0x64, 0x66, 0x8E), TerminalRGB(0x9F, 0x12, 0x39),
            TerminalRGB(0x16, 0x65, 0x34), TerminalRGB(0x78, 0x35, 0x0F),
            TerminalRGB(0x37, 0x30, 0xA3), TerminalRGB(0x6B, 0x21, 0xA8),
            TerminalRGB(0x15, 0x5E, 0x75), TerminalRGB(0x31, 0x2E, 0x81),
        ]
    )

    private static let nordicIndigoDark = TerminalPalette(
        preset: .nordicIndigo,
        style: .dark,
        background: NSColor(srgbRed: 0.043, green: 0.051, blue: 0.090, alpha: 1), // #0B0D17
        foreground: NSColor(srgbRed: 0.886, green: 0.902, blue: 0.953, alpha: 1), // #E2E6F3
        caret: NSColor(srgbRed: 0.506, green: 0.549, blue: 0.973, alpha: 1), // #818CF8
        caretText: NSColor(srgbRed: 0.043, green: 0.051, blue: 0.090, alpha: 1),
        selectionBackground: NSColor(srgbRed: 0.506, green: 0.549, blue: 0.973, alpha: 0.28),
        ansiRGB: [
            TerminalRGB(0x36, 0x3B, 0x61), TerminalRGB(0xFB, 0x71, 0x85),
            TerminalRGB(0x4A, 0xDE, 0x80), TerminalRGB(0xFB, 0xBF, 0x24),
            TerminalRGB(0x81, 0x8C, 0xF8), TerminalRGB(0xD8, 0xB4, 0xFE),
            TerminalRGB(0x38, 0xBD, 0xF8), TerminalRGB(0xC7, 0xCD, 0xE8),
            TerminalRGB(0x6B, 0x73, 0x99), TerminalRGB(0xFD, 0xA4, 0xAF),
            TerminalRGB(0x86, 0xEF, 0xAC), TerminalRGB(0xFD, 0xE0, 0x47),
            TerminalRGB(0xA5, 0xB4, 0xFC), TerminalRGB(0xE9, 0xD5, 0xFF),
            TerminalRGB(0x7D, 0xD3, 0xFC), TerminalRGB(0xEE, 0xF0, 0xFF),
        ]
    )
}

/// 单套主题预设对应的完整浅/深色界面色板。
struct AppThemePalette {
    let accentLight: NSColor
    let accentDark: NSColor
    let canvasLight: NSColor
    let canvasDark: NSColor
    let sidebarLight: NSColor
    let sidebarDark: NSColor
    let statusRunningLight: NSColor
    let statusRunningDark: NSColor

    let accent: Color
    let accentProminent: Color
    let canvas: Color
    let sidebar: Color
    let toolbar: Color
    let cardSurface: Color
    let cardRaised: Color
    let innerCard: Color
    let border: Color
    let terminalCanvas: Color
    let terminalHeader: Color
    let terminalFooter: Color
    let terminalCardSurface: Color
    let terminalBorder: Color
    let terminalErrorHeader: Color
    let terminalErrorText: Color
    let terminalControlFill: Color
    let statusRunning: Color
    let statusReady: Color
    let statusError: Color
    let statusWarning: Color

    init(
        preset: AppThemePreset,
        accentLight: NSColor,
        accentDark: NSColor,
        accentProminentLight: NSColor,
        accentProminentDark: NSColor,
        canvasLight: NSColor,
        canvasDark: NSColor,
        sidebarLight: NSColor,
        sidebarDark: NSColor,
        toolbarLight: NSColor,
        toolbarDark: NSColor,
        cardSurfaceLight: NSColor,
        cardSurfaceDark: NSColor,
        cardRaisedLight: NSColor,
        cardRaisedDark: NSColor,
        innerCardLight: NSColor,
        innerCardDark: NSColor,
        borderLight: NSColor,
        borderDark: NSColor,
        terminalHeaderLight: NSColor,
        terminalHeaderDark: NSColor,
        terminalFooterLight: NSColor,
        terminalFooterDark: NSColor,
        terminalCardSurfaceDark: NSColor,
        terminalBorderLight: NSColor,
        terminalBorderDark: NSColor,
        terminalErrorHeaderLight: NSColor,
        terminalErrorHeaderDark: NSColor,
        terminalErrorTextLight: NSColor,
        terminalErrorTextDark: NSColor,
        terminalControlFillLight: NSColor,
        terminalControlFillDark: NSColor,
        statusRunningLight: NSColor,
        statusRunningDark: NSColor,
        statusReadyLight: NSColor,
        statusReadyDark: NSColor,
        statusErrorLight: NSColor,
        statusErrorDark: NSColor,
        statusWarningLight: NSColor,
        statusWarningDark: NSColor
    ) {
        self.accentLight = accentLight
        self.accentDark = accentDark
        self.canvasLight = canvasLight
        self.canvasDark = canvasDark
        self.sidebarLight = sidebarLight
        self.sidebarDark = sidebarDark
        self.statusRunningLight = statusRunningLight
        self.statusRunningDark = statusRunningDark

        let termLight = TerminalPalette.palette(preset: preset, style: .light)
        let termDark = TerminalPalette.palette(preset: preset, style: .dark)

        self.accent = Self.adaptive(light: accentLight, dark: accentDark)
        self.accentProminent = Self.adaptive(light: accentProminentLight, dark: accentProminentDark)
        self.canvas = Self.adaptive(light: canvasLight, dark: canvasDark)
        self.sidebar = Self.adaptive(light: sidebarLight, dark: sidebarDark)
        self.toolbar = Self.adaptive(light: toolbarLight, dark: toolbarDark)
        self.cardSurface = Self.adaptive(light: cardSurfaceLight, dark: cardSurfaceDark)
        self.cardRaised = Self.adaptive(light: cardRaisedLight, dark: cardRaisedDark)
        self.innerCard = Self.adaptive(light: innerCardLight, dark: innerCardDark)
        self.border = Self.adaptive(light: borderLight, dark: borderDark)
        self.terminalCanvas = Self.adaptive(light: termLight.background, dark: termDark.background)
        self.terminalHeader = Self.adaptive(light: terminalHeaderLight, dark: terminalHeaderDark)
        self.terminalFooter = Self.adaptive(light: terminalFooterLight, dark: terminalFooterDark)
        self.terminalCardSurface = Self.adaptive(light: termLight.background, dark: terminalCardSurfaceDark)
        self.terminalBorder = Self.adaptive(light: terminalBorderLight, dark: terminalBorderDark)
        self.terminalErrorHeader = Self.adaptive(light: terminalErrorHeaderLight, dark: terminalErrorHeaderDark)
        self.terminalErrorText = Self.adaptive(light: terminalErrorTextLight, dark: terminalErrorTextDark)
        self.terminalControlFill = Self.adaptive(light: terminalControlFillLight, dark: terminalControlFillDark)
        self.statusRunning = Self.adaptive(light: statusRunningLight, dark: statusRunningDark)
        self.statusReady = Self.adaptive(light: statusReadyLight, dark: statusReadyDark)
        self.statusError = Self.adaptive(light: statusErrorLight, dark: statusErrorDark)
        self.statusWarning = Self.adaptive(light: statusWarningLight, dark: statusWarningDark)
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

extension AppThemePreset {
    var uiPalette: AppThemePalette {
        switch self {
        case .graphiteStudio: Self.graphiteStudioPalette
        case .connectedDepth: Self.connectedDepthPalette
        case .warmPaper: Self.warmPaperPalette
        case .emeraldConsole: Self.emeraldConsolePalette
        case .nordicIndigo: Self.nordicIndigoPalette
        }
    }

    private static let graphiteStudioPalette = AppThemePalette(
        preset: .graphiteStudio,
        accentLight: NSColor(srgbRed: 0.145, green: 0.388, blue: 0.922, alpha: 1),
        accentDark: NSColor(srgbRed: 0.376, green: 0.647, blue: 0.980, alpha: 1),
        accentProminentLight: NSColor(srgbRed: 0.114, green: 0.306, blue: 0.847, alpha: 1),
        accentProminentDark: NSColor(srgbRed: 0.231, green: 0.510, blue: 0.965, alpha: 1),
        canvasLight: NSColor(srgbRed: 0.961, green: 0.961, blue: 0.969, alpha: 1),
        canvasDark: NSColor(srgbRed: 0.067, green: 0.067, blue: 0.075, alpha: 1),
        sidebarLight: NSColor(srgbRed: 0.925, green: 0.925, blue: 0.937, alpha: 1),
        sidebarDark: NSColor(srgbRed: 0.094, green: 0.094, blue: 0.106, alpha: 1),
        toolbarLight: NSColor(srgbRed: 0.980, green: 0.980, blue: 0.988, alpha: 1),
        toolbarDark: NSColor(srgbRed: 0.102, green: 0.102, blue: 0.118, alpha: 1),
        cardSurfaceLight: NSColor(white: 1, alpha: 0.96),
        cardSurfaceDark: NSColor(srgbRed: 0.118, green: 0.118, blue: 0.133, alpha: 0.96),
        cardRaisedLight: NSColor(white: 1, alpha: 1),
        cardRaisedDark: NSColor(srgbRed: 0.141, green: 0.141, blue: 0.161, alpha: 0.98),
        innerCardLight: NSColor(srgbRed: 0.094, green: 0.094, blue: 0.106, alpha: 0.05),
        innerCardDark: NSColor(white: 1, alpha: 0.06),
        borderLight: NSColor(srgbRed: 0.094, green: 0.094, blue: 0.106, alpha: 0.10),
        borderDark: NSColor(white: 1, alpha: 0.11),
        terminalHeaderLight: NSColor(srgbRed: 0.949, green: 0.949, blue: 0.961, alpha: 1),
        terminalHeaderDark: NSColor(srgbRed: 0.094, green: 0.094, blue: 0.106, alpha: 1),
        terminalFooterLight: NSColor(srgbRed: 0.949, green: 0.949, blue: 0.961, alpha: 1),
        terminalFooterDark: NSColor(srgbRed: 0.082, green: 0.082, blue: 0.094, alpha: 1),
        terminalCardSurfaceDark: NSColor(srgbRed: 0.071, green: 0.071, blue: 0.082, alpha: 1),
        terminalBorderLight: NSColor(srgbRed: 0.094, green: 0.094, blue: 0.106, alpha: 0.11),
        terminalBorderDark: NSColor(white: 1, alpha: 0.12),
        terminalErrorHeaderLight: NSColor(srgbRed: 0.996, green: 0.949, blue: 0.949, alpha: 1),
        terminalErrorHeaderDark: NSColor(srgbRed: 0.247, green: 0.082, blue: 0.094, alpha: 1),
        terminalErrorTextLight: NSColor(srgbRed: 0.600, green: 0.106, blue: 0.106, alpha: 1),
        terminalErrorTextDark: NSColor(srgbRed: 0.996, green: 0.886, blue: 0.886, alpha: 1),
        terminalControlFillLight: NSColor(srgbRed: 0.094, green: 0.094, blue: 0.106, alpha: 0.06),
        terminalControlFillDark: NSColor(white: 1, alpha: 0.07),
        statusRunningLight: NSColor(srgbRed: 0.086, green: 0.639, blue: 0.290, alpha: 1),
        statusRunningDark: NSColor(srgbRed: 0.290, green: 0.871, blue: 0.502, alpha: 1),
        statusReadyLight: NSColor(srgbRed: 0.145, green: 0.388, blue: 0.922, alpha: 1),
        statusReadyDark: NSColor(srgbRed: 0.376, green: 0.647, blue: 0.980, alpha: 1),
        statusErrorLight: NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 1),
        statusErrorDark: NSColor(srgbRed: 0.973, green: 0.443, blue: 0.443, alpha: 1),
        statusWarningLight: NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1),
        statusWarningDark: NSColor(srgbRed: 0.984, green: 0.749, blue: 0.141, alpha: 1)
    )

    private static let connectedDepthPalette = AppThemePalette(
        preset: .connectedDepth,
        accentLight: NSColor(srgbRed: 0.000, green: 0.478, blue: 1.000, alpha: 1),
        accentDark: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.969, alpha: 1),
        accentProminentLight: NSColor(srgbRed: 0.000, green: 0.478, blue: 1.000, alpha: 1),
        accentProminentDark: NSColor(srgbRed: 0.055, green: 0.647, blue: 0.914, alpha: 1),
        canvasLight: NSColor(srgbRed: 0.933, green: 0.949, blue: 0.969, alpha: 1),
        canvasDark: NSColor(srgbRed: 0.039, green: 0.059, blue: 0.094, alpha: 1),
        sidebarLight: NSColor(srgbRed: 0.910, green: 0.933, blue: 0.961, alpha: 1),
        sidebarDark: NSColor(srgbRed: 0.067, green: 0.094, blue: 0.141, alpha: 1),
        toolbarLight: NSColor(srgbRed: 0.980, green: 0.984, blue: 0.992, alpha: 1),
        toolbarDark: NSColor(srgbRed: 0.071, green: 0.098, blue: 0.145, alpha: 1),
        cardSurfaceLight: NSColor(white: 1, alpha: 0.94),
        cardSurfaceDark: NSColor(srgbRed: 0.075, green: 0.106, blue: 0.161, alpha: 0.96),
        cardRaisedLight: NSColor(white: 1, alpha: 1),
        cardRaisedDark: NSColor(srgbRed: 0.094, green: 0.133, blue: 0.200, alpha: 0.98),
        innerCardLight: NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.055),
        innerCardDark: NSColor(white: 1, alpha: 0.06),
        borderLight: NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.10),
        borderDark: NSColor(srgbRed: 0.58, green: 0.64, blue: 0.72, alpha: 0.16),
        terminalHeaderLight: NSColor(srgbRed: 0.945, green: 0.961, blue: 0.976, alpha: 1),
        terminalHeaderDark: NSColor(srgbRed: 0.071, green: 0.098, blue: 0.145, alpha: 1),
        terminalFooterLight: NSColor(srgbRed: 0.945, green: 0.961, blue: 0.976, alpha: 1),
        terminalFooterDark: NSColor(srgbRed: 0.063, green: 0.090, blue: 0.137, alpha: 1),
        terminalCardSurfaceDark: NSColor(srgbRed: 0.043, green: 0.067, blue: 0.106, alpha: 1),
        terminalBorderLight: NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.12),
        terminalBorderDark: NSColor(srgbRed: 0.58, green: 0.64, blue: 0.72, alpha: 0.18),
        terminalErrorHeaderLight: NSColor(srgbRed: 0.996, green: 0.941, blue: 0.941, alpha: 1),
        terminalErrorHeaderDark: NSColor(srgbRed: 0.350, green: 0.110, blue: 0.130, alpha: 1),
        terminalErrorTextLight: NSColor(srgbRed: 0.600, green: 0.106, blue: 0.106, alpha: 1),
        terminalErrorTextDark: NSColor(srgbRed: 1.000, green: 0.880, blue: 0.880, alpha: 1),
        terminalControlFillLight: NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.065),
        terminalControlFillDark: NSColor(white: 1, alpha: 0.07),
        statusRunningLight: NSColor(srgbRed: 0.082, green: 0.502, blue: 0.239, alpha: 1),
        statusRunningDark: NSColor(srgbRed: 0.290, green: 0.871, blue: 0.502, alpha: 1),
        statusReadyLight: NSColor(srgbRed: 0.008, green: 0.518, blue: 0.780, alpha: 1),
        statusReadyDark: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1),
        statusErrorLight: NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 1),
        statusErrorDark: NSColor(srgbRed: 0.973, green: 0.443, blue: 0.443, alpha: 1),
        statusWarningLight: NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1),
        statusWarningDark: NSColor(srgbRed: 0.984, green: 0.749, blue: 0.141, alpha: 1)
    )

    private static let warmPaperPalette = AppThemePalette(
        preset: .warmPaper,
        accentLight: NSColor(srgbRed: 0.761, green: 0.349, blue: 0.102, alpha: 1),
        accentDark: NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1),
        accentProminentLight: NSColor(srgbRed: 0.659, green: 0.282, blue: 0.071, alpha: 1),
        accentProminentDark: NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1),
        canvasLight: NSColor(srgbRed: 0.957, green: 0.945, blue: 0.918, alpha: 1),
        canvasDark: NSColor(srgbRed: 0.078, green: 0.071, blue: 0.063, alpha: 1),
        sidebarLight: NSColor(srgbRed: 0.918, green: 0.894, blue: 0.851, alpha: 1),
        sidebarDark: NSColor(srgbRed: 0.110, green: 0.098, blue: 0.090, alpha: 1),
        toolbarLight: NSColor(srgbRed: 0.980, green: 0.973, blue: 0.953, alpha: 1),
        toolbarDark: NSColor(srgbRed: 0.122, green: 0.106, blue: 0.094, alpha: 1),
        cardSurfaceLight: NSColor(srgbRed: 0.992, green: 0.984, blue: 0.969, alpha: 0.96),
        cardSurfaceDark: NSColor(srgbRed: 0.141, green: 0.125, blue: 0.114, alpha: 0.96),
        cardRaisedLight: NSColor(srgbRed: 0.996, green: 0.992, blue: 0.980, alpha: 1),
        cardRaisedDark: NSColor(srgbRed: 0.169, green: 0.149, blue: 0.133, alpha: 0.98),
        innerCardLight: NSColor(srgbRed: 0.161, green: 0.145, blue: 0.141, alpha: 0.055),
        innerCardDark: NSColor(srgbRed: 0.961, green: 0.953, blue: 0.941, alpha: 0.06),
        borderLight: NSColor(srgbRed: 0.161, green: 0.145, blue: 0.141, alpha: 0.11),
        borderDark: NSColor(srgbRed: 0.906, green: 0.898, blue: 0.894, alpha: 0.12),
        terminalHeaderLight: NSColor(srgbRed: 0.941, green: 0.925, blue: 0.890, alpha: 1),
        terminalHeaderDark: NSColor(srgbRed: 0.110, green: 0.098, blue: 0.090, alpha: 1),
        terminalFooterLight: NSColor(srgbRed: 0.941, green: 0.925, blue: 0.890, alpha: 1),
        terminalFooterDark: NSColor(srgbRed: 0.098, green: 0.086, blue: 0.078, alpha: 1),
        terminalCardSurfaceDark: NSColor(srgbRed: 0.086, green: 0.075, blue: 0.067, alpha: 1),
        terminalBorderLight: NSColor(srgbRed: 0.161, green: 0.145, blue: 0.141, alpha: 0.12),
        terminalBorderDark: NSColor(srgbRed: 0.906, green: 0.898, blue: 0.894, alpha: 0.13),
        terminalErrorHeaderLight: NSColor(srgbRed: 0.992, green: 0.937, blue: 0.933, alpha: 1),
        terminalErrorHeaderDark: NSColor(srgbRed: 0.280, green: 0.094, blue: 0.090, alpha: 1),
        terminalErrorTextLight: NSColor(srgbRed: 0.600, green: 0.106, blue: 0.106, alpha: 1),
        terminalErrorTextDark: NSColor(srgbRed: 0.996, green: 0.886, blue: 0.878, alpha: 1),
        terminalControlFillLight: NSColor(srgbRed: 0.161, green: 0.145, blue: 0.141, alpha: 0.065),
        terminalControlFillDark: NSColor(srgbRed: 0.961, green: 0.953, blue: 0.941, alpha: 0.07),
        statusRunningLight: NSColor(srgbRed: 0.082, green: 0.502, blue: 0.239, alpha: 1),
        statusRunningDark: NSColor(srgbRed: 0.290, green: 0.871, blue: 0.502, alpha: 1),
        statusReadyLight: NSColor(srgbRed: 0.012, green: 0.412, blue: 0.631, alpha: 1),
        statusReadyDark: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1),
        statusErrorLight: NSColor(srgbRed: 0.725, green: 0.110, blue: 0.110, alpha: 1),
        statusErrorDark: NSColor(srgbRed: 0.973, green: 0.443, blue: 0.443, alpha: 1),
        statusWarningLight: NSColor(srgbRed: 0.706, green: 0.325, blue: 0.035, alpha: 1),
        statusWarningDark: NSColor(srgbRed: 0.984, green: 0.749, blue: 0.141, alpha: 1)
    )

    private static let emeraldConsolePalette = AppThemePalette(
        preset: .emeraldConsole,
        accentLight: NSColor(srgbRed: 0.051, green: 0.580, blue: 0.533, alpha: 1),
        accentDark: NSColor(srgbRed: 0.176, green: 0.831, blue: 0.749, alpha: 1),
        accentProminentLight: NSColor(srgbRed: 0.059, green: 0.463, blue: 0.431, alpha: 1),
        accentProminentDark: NSColor(srgbRed: 0.078, green: 0.722, blue: 0.651, alpha: 1),
        canvasLight: NSColor(srgbRed: 0.937, green: 0.961, blue: 0.949, alpha: 1),
        canvasDark: NSColor(srgbRed: 0.035, green: 0.067, blue: 0.059, alpha: 1),
        sidebarLight: NSColor(srgbRed: 0.890, green: 0.933, blue: 0.914, alpha: 1),
        sidebarDark: NSColor(srgbRed: 0.059, green: 0.102, blue: 0.090, alpha: 1),
        toolbarLight: NSColor(srgbRed: 0.973, green: 0.984, blue: 0.980, alpha: 1),
        toolbarDark: NSColor(srgbRed: 0.067, green: 0.122, blue: 0.106, alpha: 1),
        cardSurfaceLight: NSColor(white: 1, alpha: 0.95),
        cardSurfaceDark: NSColor(srgbRed: 0.078, green: 0.137, blue: 0.122, alpha: 0.96),
        cardRaisedLight: NSColor(white: 1, alpha: 1),
        cardRaisedDark: NSColor(srgbRed: 0.098, green: 0.169, blue: 0.149, alpha: 0.98),
        innerCardLight: NSColor(srgbRed: 0.075, green: 0.165, blue: 0.141, alpha: 0.055),
        innerCardDark: NSColor(srgbRed: 0.851, green: 0.953, blue: 0.922, alpha: 0.06),
        borderLight: NSColor(srgbRed: 0.075, green: 0.165, blue: 0.141, alpha: 0.11),
        borderDark: NSColor(srgbRed: 0.580, green: 0.824, blue: 0.765, alpha: 0.15),
        terminalHeaderLight: NSColor(srgbRed: 0.925, green: 0.957, blue: 0.945, alpha: 1),
        terminalHeaderDark: NSColor(srgbRed: 0.059, green: 0.102, blue: 0.090, alpha: 1),
        terminalFooterLight: NSColor(srgbRed: 0.925, green: 0.957, blue: 0.945, alpha: 1),
        terminalFooterDark: NSColor(srgbRed: 0.051, green: 0.090, blue: 0.078, alpha: 1),
        terminalCardSurfaceDark: NSColor(srgbRed: 0.043, green: 0.075, blue: 0.067, alpha: 1),
        terminalBorderLight: NSColor(srgbRed: 0.075, green: 0.165, blue: 0.141, alpha: 0.12),
        terminalBorderDark: NSColor(srgbRed: 0.580, green: 0.824, blue: 0.765, alpha: 0.16),
        terminalErrorHeaderLight: NSColor(srgbRed: 0.996, green: 0.945, blue: 0.949, alpha: 1),
        terminalErrorHeaderDark: NSColor(srgbRed: 0.286, green: 0.090, blue: 0.125, alpha: 1),
        terminalErrorTextLight: NSColor(srgbRed: 0.624, green: 0.071, blue: 0.224, alpha: 1),
        terminalErrorTextDark: NSColor(srgbRed: 1.000, green: 0.894, blue: 0.902, alpha: 1),
        terminalControlFillLight: NSColor(srgbRed: 0.075, green: 0.165, blue: 0.141, alpha: 0.065),
        terminalControlFillDark: NSColor(srgbRed: 0.851, green: 0.953, blue: 0.922, alpha: 0.07),
        statusRunningLight: NSColor(srgbRed: 0.020, green: 0.588, blue: 0.412, alpha: 1),
        statusRunningDark: NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 1),
        statusReadyLight: NSColor(srgbRed: 0.008, green: 0.518, blue: 0.780, alpha: 1),
        statusReadyDark: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1),
        statusErrorLight: NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 1),
        statusErrorDark: NSColor(srgbRed: 0.984, green: 0.443, blue: 0.522, alpha: 1),
        statusWarningLight: NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1),
        statusWarningDark: NSColor(srgbRed: 0.984, green: 0.749, blue: 0.141, alpha: 1)
    )

    private static let nordicIndigoPalette = AppThemePalette(
        preset: .nordicIndigo,
        accentLight: NSColor(srgbRed: 0.310, green: 0.275, blue: 0.898, alpha: 1),
        accentDark: NSColor(srgbRed: 0.506, green: 0.549, blue: 0.973, alpha: 1),
        accentProminentLight: NSColor(srgbRed: 0.263, green: 0.220, blue: 0.792, alpha: 1),
        accentProminentDark: NSColor(srgbRed: 0.388, green: 0.400, blue: 0.945, alpha: 1),
        canvasLight: NSColor(srgbRed: 0.945, green: 0.949, blue: 0.976, alpha: 1),
        canvasDark: NSColor(srgbRed: 0.051, green: 0.059, blue: 0.102, alpha: 1),
        sidebarLight: NSColor(srgbRed: 0.902, green: 0.910, blue: 0.957, alpha: 1),
        sidebarDark: NSColor(srgbRed: 0.078, green: 0.090, blue: 0.149, alpha: 1),
        toolbarLight: NSColor(srgbRed: 0.976, green: 0.980, blue: 0.996, alpha: 1),
        toolbarDark: NSColor(srgbRed: 0.090, green: 0.102, blue: 0.169, alpha: 1),
        cardSurfaceLight: NSColor(white: 1, alpha: 0.95),
        cardSurfaceDark: NSColor(srgbRed: 0.106, green: 0.122, blue: 0.200, alpha: 0.96),
        cardRaisedLight: NSColor(white: 1, alpha: 1),
        cardRaisedDark: NSColor(srgbRed: 0.133, green: 0.153, blue: 0.247, alpha: 0.98),
        innerCardLight: NSColor(srgbRed: 0.118, green: 0.106, blue: 0.294, alpha: 0.05),
        innerCardDark: NSColor(srgbRed: 0.886, green: 0.902, blue: 0.996, alpha: 0.06),
        borderLight: NSColor(srgbRed: 0.118, green: 0.106, blue: 0.294, alpha: 0.10),
        borderDark: NSColor(srgbRed: 0.647, green: 0.706, blue: 0.988, alpha: 0.15),
        terminalHeaderLight: NSColor(srgbRed: 0.933, green: 0.941, blue: 0.976, alpha: 1),
        terminalHeaderDark: NSColor(srgbRed: 0.078, green: 0.090, blue: 0.149, alpha: 1),
        terminalFooterLight: NSColor(srgbRed: 0.933, green: 0.941, blue: 0.976, alpha: 1),
        terminalFooterDark: NSColor(srgbRed: 0.067, green: 0.078, blue: 0.129, alpha: 1),
        terminalCardSurfaceDark: NSColor(srgbRed: 0.059, green: 0.067, blue: 0.114, alpha: 1),
        terminalBorderLight: NSColor(srgbRed: 0.118, green: 0.106, blue: 0.294, alpha: 0.11),
        terminalBorderDark: NSColor(srgbRed: 0.647, green: 0.706, blue: 0.988, alpha: 0.16),
        terminalErrorHeaderLight: NSColor(srgbRed: 0.996, green: 0.945, blue: 0.949, alpha: 1),
        terminalErrorHeaderDark: NSColor(srgbRed: 0.298, green: 0.094, blue: 0.141, alpha: 1),
        terminalErrorTextLight: NSColor(srgbRed: 0.624, green: 0.071, blue: 0.224, alpha: 1),
        terminalErrorTextDark: NSColor(srgbRed: 1.000, green: 0.894, blue: 0.906, alpha: 1),
        terminalControlFillLight: NSColor(srgbRed: 0.118, green: 0.106, blue: 0.294, alpha: 0.06),
        terminalControlFillDark: NSColor(srgbRed: 0.886, green: 0.902, blue: 0.996, alpha: 0.07),
        statusRunningLight: NSColor(srgbRed: 0.082, green: 0.502, blue: 0.239, alpha: 1),
        statusRunningDark: NSColor(srgbRed: 0.290, green: 0.871, blue: 0.502, alpha: 1),
        statusReadyLight: NSColor(srgbRed: 0.310, green: 0.275, blue: 0.898, alpha: 1),
        statusReadyDark: NSColor(srgbRed: 0.506, green: 0.549, blue: 0.973, alpha: 1),
        statusErrorLight: NSColor(srgbRed: 0.882, green: 0.114, blue: 0.282, alpha: 1),
        statusErrorDark: NSColor(srgbRed: 0.984, green: 0.443, blue: 0.522, alpha: 1),
        statusWarningLight: NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1),
        statusWarningDark: NSColor(srgbRed: 0.984, green: 0.749, blue: 0.141, alpha: 1)
    )
}

/// DevEnv 视觉设计系统：动态委托至当前激活的 `AppThemePreset`。
enum AppTheme {
    private static var palette: AppThemePalette { AppThemePreset.current.uiPalette }

    static var accent: Color { palette.accent }
    static var accentProminent: Color { palette.accentProminent }
    static var canvas: Color { palette.canvas }
    static var sidebar: Color { palette.sidebar }
    static var toolbar: Color { palette.toolbar }
    static var cardSurface: Color { palette.cardSurface }
    static var cardRaised: Color { palette.cardRaised }
    static var innerCard: Color { palette.innerCard }
    static var border: Color { palette.border }

    // 终端画布与工具条（默认原生自适应浅/深色；选择「始终深色」时由容器环境切换为暗色语义）
    static var terminalCanvas: Color { palette.terminalCanvas }
    static var terminalHeader: Color { palette.terminalHeader }
    static var terminalFooter: Color { palette.terminalFooter }
    static var terminalCardSurface: Color { palette.terminalCardSurface }
    static var terminalBorder: Color { palette.terminalBorder }
    static var terminalErrorHeader: Color { palette.terminalErrorHeader }
    static var terminalErrorText: Color { palette.terminalErrorText }
    static var terminalControlFill: Color { palette.terminalControlFill }

    static var statusRunning: Color { palette.statusRunning }
    static var statusReady: Color { palette.statusReady }
    static var statusError: Color { palette.statusError }
    static var statusWarning: Color { palette.statusWarning }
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

func devEnvRunConfigurationBrand(
    _ configuration: ProjectRunConfiguration,
    projectRoot: String? = nil,
    projectProfile: ProjectProfile? = nil
) -> (assetName: String, color: Color)? {
    devEnvRuntimeBrandID(
        forConfiguration: configuration,
        projectRoot: projectRoot,
        projectProfile: projectProfile
    ).flatMap(devEnvRuntimeBrand)
}

func devEnvRuntimeBrandID(
    forConfiguration configuration: ProjectRunConfiguration,
    projectRoot: String? = nil,
    projectProfile: ProjectProfile? = nil
) -> String? {
    // L1: 命令可执行文件直接识别
    if let direct = devEnvRuntimeBrandID(forCommand: configuration.command) {
        return direct
    }
    // L2: 项目内相对路径脚本（如 ./scripts/dev_server.sh）轻读前 4KB 推断
    if let projectRoot,
       let scriptBrand = devEnvRuntimeBrandIDFromLocalScript(
           command: configuration.command,
           projectRoot: projectRoot,
           workingDirectory: configuration.workingDirectory
       ) {
        return scriptBrand
    }
    // L3: 关联项目主运行时兜底
    if let primary = projectProfile?.primaryRuntimeID {
        return primary
    }
    return nil
}

private func devEnvRuntimeBrandIDFromLocalScript(
    command: String,
    projectRoot: String,
    workingDirectory: String?
) -> String? {
    let segments = devEnvCommandSegments(command)
    let rootURL = URL(fileURLWithPath: projectRoot, isDirectory: true).standardizedFileURL
    let baseURL: URL = {
        let trimmed = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed == "." { return rootURL }
        return URL(fileURLWithPath: trimmed, relativeTo: rootURL).standardizedFileURL
    }()

    let shellRunners: Set<String> = ["sh", "bash", "zsh"]
    for tokens in segments {
        guard let rawExecutable = devEnvSegmentRawExecutable(tokens) else { continue }
        var scriptCandidate: String?
        let baseName = URL(fileURLWithPath: rawExecutable).lastPathComponent.lowercased()
        if shellRunners.contains(baseName) {
            if let execIdx = tokens.firstIndex(of: rawExecutable) {
                for next in tokens.dropFirst(execIdx + 1) {
                    if next.hasPrefix("-") { continue }
                    scriptCandidate = next
                    break
                }
            }
        } else if rawExecutable.contains("/") || rawExecutable.hasSuffix(".sh") {
            scriptCandidate = rawExecutable
        }
        guard let candidate = scriptCandidate, !candidate.isEmpty else { continue }
        let scriptURL = URL(fileURLWithPath: candidate, relativeTo: baseURL).standardizedFileURL
        guard scriptURL.path.hasPrefix(rootURL.path + "/") || scriptURL.path == rootURL.path else { continue }
        guard let handle = try? FileHandle(forReadingFrom: scriptURL) else { continue }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4_096),
              let content = String(data: data, encoding: .utf8) else { continue }

        let strippedLines = content
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .joined(separator: "\n")
        if let brandID = devEnvRuntimeBrandID(forCommand: strippedLines) {
            return brandID
        }
    }
    return nil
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
            if ch == "\n" {
                // 反斜杠续行符 `\\\n` 视为普通空白分隔，不粘连前后 token
                flushToken()
            } else if ch == "\r" {
                flushToken()
                if index + 1 < chars.count, chars[index + 1] == "\n" {
                    index += 1
                }
            } else {
                currentToken.append(ch)
            }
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
    devEnvSegmentRawExecutable(tokens).map { URL(fileURLWithPath: $0).lastPathComponent.lowercased() }
}

private func devEnvSegmentRawExecutable(_ tokens: [String]) -> String? {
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
        return token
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

    let flutterExecutables: Set<String> = [
        "flutter", "dart", "fvm", "melos",
    ]
    if flutterExecutables.contains(executable) {
        return "flutter"
    }

    let swiftExecutables: Set<String> = [
        "swift", "xcodebuild", "vapor",
    ]
    if swiftExecutables.contains(executable) {
        return "swift"
    }

    let dockerExecutables: Set<String> = [
        "docker", "docker-compose", "podman", "colima",
    ]
    if dockerExecutables.contains(executable) {
        return "docker"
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
    case "flutter": ("RuntimeFlutterLogo", Color(red: 0.01, green: 0.49, blue: 0.99))
    case "swift": ("RuntimeSwiftLogo", Color(red: 0.94, green: 0.32, blue: 0.22))
    case "docker": ("RuntimeDockerLogo", Color(red: 0.14, green: 0.59, blue: 0.93))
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
