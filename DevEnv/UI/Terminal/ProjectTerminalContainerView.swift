import AppKit
import SwiftUI

final class ProjectTerminalContainerView: NSView {
    private weak var terminalView: NSView?
    /// 容器还没进入窗口时先记住要接管终端，等真正上屏后再挂载。
    private var wantsTerminal = false
    /// 是否允许挂载/上屏时自动聚焦终端；搜索框或文本输入激活时必须为 false，避免抢焦。
    private var autoFocusesTerminal = true

    /// 已有文本输入框（字段编辑器 `NSText` 或 `NSTextField`）持有焦点时，绝不允许终端抢走焦点。
    static func shouldStealFocus(from firstResponder: NSResponder?) -> Bool {
        guard let firstResponder else { return true }
        if firstResponder is NSText { return false }
        if firstResponder is NSTextField { return false }
        return true
    }

    /// 把共享的终端视图挂到这个容器里。
    /// - Parameter adopting: 新建容器（`makeNSView`）时为 `true`，最新且已经上屏的容器接管终端；
    ///   更新（`false`）时绝不从已持有终端的其他容器手里把它抢回来。否则 SwiftUI 对
    ///   正在销毁的卡片触发一次「僵尸」`updateNSView`（例如离开平铺网格或经 `GeometryReader`
    ///   进入单卡全屏时），会把终端重新挂到一个马上被移除的视图上，导致可见的全屏卡片空白。
    func mount(_ terminalView: NSView, adopting: Bool, autoFocus: Bool = true) {
        self.terminalView = terminalView
        autoFocusesTerminal = autoFocus
        if !adopting, let currentSuperview = terminalView.superview, currentSuperview !== self {
            return
        }
        guard terminalView.superview !== self else { return }
        // 只有已经上屏的容器才能接管共享终端。SwiftUI 在列表/平铺切换以及转场动画里会先
        // 创建一批还没加入窗口的容器；若此时就把终端从可见容器里抢走，终端会挂到一个随后
        // 被销毁的离屏容器上，可见的卡片/详情面板就会白屏。等容器真正上屏再接管。
        guard window != nil else {
            if adopting { wantsTerminal = true }
            return
        }
        adopt(terminalView)
    }

    private func adopt(_ terminalView: NSView) {
        wantsTerminal = false
        guard terminalView.superview !== self else {
            resizeTerminalIfPossible()
            focusTerminalIfAllowed(terminalView)
            return
        }
        addSubview(terminalView)
        resizeTerminalIfPossible()
        focusTerminalIfAllowed(terminalView)
    }

    private func focusTerminalIfAllowed(_ terminalView: NSView) {
        guard autoFocusesTerminal,
              let window,
              Self.shouldStealFocus(from: window.firstResponder) else { return }
        window.makeFirstResponder(terminalView)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        if wantsTerminal, let terminalView {
            adopt(terminalView)
        } else if let terminalView, terminalView.superview === self {
            resizeTerminalIfPossible()
            focusTerminalIfAllowed(terminalView)
        }
    }

    func unmount() {
        wantsTerminal = false
        guard let terminalView, terminalView.superview === self else { return }
        terminalView.removeFromSuperview()
    }

    override func layout() {
        super.layout()
        resizeTerminalIfPossible()
    }

    /// 只把落在「已挂载终端」范围内的点击交给终端。
    /// 容器自身可能比终端子视图更大（例如布局过渡期间 frame 先变大），若不限制，
    /// 容器覆盖到的工具栏等透明区域会吞掉点击，表现为按钮可见但完全点不动。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let terminalView, terminalView.superview === self else { return nil }
        return terminalView.hitTest(convert(point, to: terminalView))
    }

    private func resizeTerminalIfPossible() {
        guard bounds.width > 1, bounds.height > 1,
              let terminalView, terminalView.superview === self else { return }
        terminalView.frame = bounds
    }
}

/// 终端内容区两档内边距（DEC-001: A + DEC-002: A）：
/// - `regular`：大画布（单屏 / 双屏及放大 / 导播台主屏 / 全屏卡片 / 详情终端面板 / 放大弹窗）
/// - `compact`：紧凑小卡片（导播台副屏 / 网格卡片 / 配置管理页平铺卡片）
/// 右侧恒定 `trailing: 0`，保持 SwiftTerm 内置 `.legacy` 滚动条紧贴容器右缘。
enum TerminalContentPaddingStyle: Equatable, Sendable {
    case regular
    case compact

    var edgeInsets: EdgeInsets {
        switch self {
        case .regular:
            EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 0)
        case .compact:
            EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 0)
        }
    }
}

private struct ProjectTerminalRepresentable: NSViewRepresentable {
    let terminalView: NSView
    var autoFocus: Bool = true

    func makeNSView(context _: Context) -> ProjectTerminalContainerView {
        let container = ProjectTerminalContainerView()
        container.mount(terminalView, adopting: true, autoFocus: autoFocus)
        return container
    }

    func updateNSView(_ container: ProjectTerminalContainerView, context _: Context) {
        container.mount(terminalView, adopting: false, autoFocus: autoFocus)
    }

    static func dismantleNSView(_ container: ProjectTerminalContainerView, coordinator _: ()) {
        container.unmount()
    }
}

struct ProjectTerminalView: View {
    let terminalView: NSView
    var autoFocus: Bool = true
    var paddingStyle: TerminalContentPaddingStyle = .regular

    var body: some View {
        ZStack {
            // 留白区域强制与终端画布同色（DEC-018），消除深色卡片底色差拼缝；
            // 点击留白区可聚焦终端，且不抢占正在编辑的文本输入框焦点。
            AppTheme.terminalCanvas
                .contentShape(Rectangle())
                .onTapGesture {
                    Self.focusTerminalIfAllowed(terminalView)
                }

            ProjectTerminalRepresentable(terminalView: terminalView, autoFocus: autoFocus)
                .padding(paddingStyle.edgeInsets)
        }
        .blocksWindowFillDoubleClick()
    }

    @MainActor
    @discardableResult
    static func focusTerminalIfAllowed(_ terminalView: NSView) -> Bool {
        guard let window = terminalView.window,
              ProjectTerminalContainerView.shouldStealFocus(from: window.firstResponder) else {
            return false
        }
        return window.makeFirstResponder(terminalView)
    }
}
