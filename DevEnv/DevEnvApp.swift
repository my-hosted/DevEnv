import AppKit
import Combine
import SwiftUI

extension Notification.Name {
    static let devEnvStatusBarAction = Notification.Name("DevEnv.statusBarAction")
    static let devEnvCheckForUpdates = Notification.Name("DevEnv.checkForUpdates")
    static let devEnvFocusSearch = Notification.Name("DevEnv.focusSearch")
    static let devEnvFocusSidebarSearch = Notification.Name("DevEnv.focusSidebarSearch")
    static let devEnvSearchNext = Notification.Name("DevEnv.searchNext")
    static let devEnvSearchPrevious = Notification.Name("DevEnv.searchPrevious")
    static let devEnvTerminalFontZoomIn = Notification.Name("DevEnv.terminalFontZoomIn")
    static let devEnvTerminalFontZoomOut = Notification.Name("DevEnv.terminalFontZoomOut")
    static let devEnvTerminalFontZoomReset = Notification.Name("DevEnv.terminalFontZoomReset")
    static let devEnvClearTerminal = Notification.Name("DevEnv.clearTerminal")
    static let devEnvScrollTerminalToBottom = Notification.Name("DevEnv.scrollTerminalToBottom")
    static let devEnvRefresh = Notification.Name("DevEnv.refresh")
    static let devEnvToggleSidebar = Notification.Name("DevEnv.toggleSidebar")
    static let devEnvToggleInspector = Notification.Name("DevEnv.toggleInspector")
    static let devEnvSwitchActiveSession = Notification.Name("DevEnv.switchActiveSession")
}

enum DevEnvStatusBarAction: String {
    case open
    case showRuns
    case focusTerminal
    case openRoute
}

/// 透明几何标记视图：用于告诉 `WindowFillToggle` 当前区域属于 SwiftUI `.plain` 交互控件，
/// 避免在 `ScrollView + LazyVStack` 侧栏行或 46pt 顶栏按钮上快速双击时误触发窗口缩放。
/// `hitTest` 始终返回 `nil`，绝不拦截 SwiftUI 自身的点击、悬停或滚轮事件。
final class WindowFillInteractiveRegionView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct WindowFillExclusionMarker: NSViewRepresentable {
    func makeNSView(context _: Context) -> WindowFillInteractiveRegionView {
        WindowFillInteractiveRegionView(frame: .zero)
    }

    func updateNSView(_: WindowFillInteractiveRegionView, context _: Context) {}
}

extension View {
    /// 标记此交互控件/容器不可响应双击铺满窗口（REV-004）。
    func blocksWindowFillDoubleClick() -> some View {
        background(WindowFillExclusionMarker())
    }
}

/// 双击主窗口顶部或左侧导航空白处，让窗口铺满屏幕 / 还原。
enum WindowFillToggle {
    /// SwiftUI 在 macOS 上会把交互控件桥接成若干 AppKit 视图；命中这些视图时不触发铺满。
    /// 名称匹配是启发式判断：匹配不到只会多触发一次铺满，不会损坏窗口。
    private static let interactiveViewNameHints = [
        "KeyViewProxy",             // 按钮、开关、滑杆等可聚焦控件
        "AppKitTextField",          // 文本输入框
        "ListTableRowView",         // 列表行 / 单元
        "ListTableCellView",
        "NSTableRowView",
        "NSTableCellView",
        "NSScroller",               // 滚动条
        "TerminalView",             // 内置终端
        "ProjectTerminalContainerView",
    ]

    @MainActor
    static func toggle(_ window: NSWindow) {
        guard isFillable(window) else { return }
        // 用「缩放」而不是原生全屏：让普通窗口铺满可用屏幕区域，再次触发即可还原。
        window.zoom(nil)
    }

    /// 判断一次双击是否应触发铺满：只在「顶部条」或「左侧导航空白处」生效，且不落在控件上。
    @MainActor
    static func shouldToggle(at pointInWindow: NSPoint, in window: NSWindow) -> Bool {
        guard isFillable(window), let contentView = window.contentView else { return false }
        let point = contentView.convert(pointInWindow, from: nil)
        guard isInEligibleRegion(point, in: window, contentView: contentView) else { return false }
        return !containsInteractiveControl(at: point, in: contentView, reference: contentView)
    }

    @MainActor
    private static func isFillable(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && window.sheetParent == nil && !(window is NSPanel)
    }

    /// 顶部窗口条，或左侧导航区域。
    @MainActor
    private static func isInEligibleRegion(_ point: NSPoint, in window: NSWindow, contentView: NSView) -> Bool {
        let yFromTop = contentView.isFlipped ? point.y : contentView.bounds.height - point.y
        let titlebarHeight = max(46, contentView.safeAreaInsets.top, window.frame.height - window.contentLayoutRect.height)
        if yFromTop <= titlebarHeight {
            // 顶部左端的窗口交通灯按钮交给系统处理，避免抢占。
            return point.x > 88
        }
        if let rightEdge = sidebarRightEdge(in: contentView), point.x <= rightEdge { return true }
        return false
    }

    /// 通过 NavigationSplitView 底层的 NSSplitView 取左侧导航列的右边界。
    @MainActor
    private static func sidebarRightEdge(in contentView: NSView) -> CGFloat? {
        guard let splitView = firstSplitView(in: contentView) else { return nil }
        let columns = splitView.subviews.filter { $0.frame.width > 50 && $0.frame.height > 50 }
        guard let sidebar = columns.min(by: { $0.frame.width < $1.frame.width }),
              sidebar.frame.width < splitView.bounds.width * 0.5
        else { return nil }
        return sidebar.convert(sidebar.bounds, to: contentView).maxX
    }

    @MainActor
    private static func firstSplitView(in view: NSView) -> NSSplitView? {
        if let splitView = view as? NSSplitView { return splitView }
        for subview in view.subviews {
            if let found = firstSplitView(in: subview) { return found }
        }
        return nil
    }

    @MainActor
    private static func containsInteractiveControl(at point: NSPoint, in root: NSView, reference: NSView) -> Bool {
        for subview in root.subviews {
            guard subview.frame.width > 0, subview.frame.height > 0, !subview.isHidden else { continue }
            let rect = subview.convert(subview.bounds, to: reference)
            if rect.contains(point), isInteractive(subview) { return true }
            if containsInteractiveControl(at: point, in: subview, reference: reference) { return true }
        }
        return false
    }

    @MainActor
    private static func isInteractive(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let candidate = current {
            if candidate is WindowFillInteractiveRegionView { return true }
            let name = String(describing: type(of: candidate))
            if interactiveViewNameHints.contains(where: { name.contains($0) }) { return true }
            // 列表容器本身覆盖整列，不能整体视为控件；其中的行/单元由上面的名称命中判定。
            let isListContainer = candidate is NSTableView || candidate is NSCollectionView
            if !isListContainer, candidate is NSControl || candidate is NSText { return true }
            current = candidate.superview
        }
        return false
    }
}

/// 将红黄绿标准窗口按钮纵向居中到 46pt 融合顶栏中心（DEC-017: A，对齐 Magpie 单行顶栏比例）。
/// 通过监听系统标题栏容器与关闭按钮自身的 `frameDidChangeNotification`，在 AppKit 布局重算后即时恢复居中，
/// 无定时轮询、无私有 API；原生全屏态由系统托管标题栏，不做干预。
@MainActor
enum WindowTrafficLightsAligner {
    private static var isAligning = false
    private static var observerTokensByWindow: [ObjectIdentifier: [NSObjectProtocol]] = [:]

    static func attach(to window: NSWindow, headerHeight: CGFloat = WindowChromeLayout.topBarHeight) {
        align(in: window, headerHeight: headerHeight)
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            align(in: window, headerHeight: headerHeight)
        }

        let key = ObjectIdentifier(window)
        guard observerTokensByWindow[key] == nil,
              let closeButton = window.standardWindowButton(.closeButton),
              let titlebarView = closeButton.superview,
              let titlebarContainer = titlebarView.superview else { return }

        closeButton.postsFrameChangedNotifications = true
        titlebarContainer.postsFrameChangedNotifications = true
        let themeFrame = titlebarContainer.superview
        themeFrame?.postsFrameChangedNotifications = true

        let center = NotificationCenter.default
        let realign: @Sendable (Notification) -> Void = { [weak window] _ in
            Task { @MainActor in
                guard let window else { return }
                align(in: window, headerHeight: headerHeight)
            }
        }
        var tokens: [NSObjectProtocol] = [
            center.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: closeButton,
                queue: .main,
                using: realign
            ),
            center.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: titlebarContainer,
                queue: .main,
                using: realign
            ),
            center.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    detach(key: key)
                }
            },
        ]
        if let themeFrame {
            tokens.append(
                center.addObserver(
                    forName: NSView.frameDidChangeNotification,
                    object: themeFrame,
                    queue: .main,
                    using: realign
                )
            )
        }
        observerTokensByWindow[key] = tokens
    }

    static func align(in window: NSWindow, headerHeight: CGFloat = WindowChromeLayout.topBarHeight) {
        guard !isAligning, !window.styleMask.contains(.fullScreen) else { return }
        let buttons: [NSButton] = [
            window.standardWindowButton(.closeButton),
            window.standardWindowButton(.miniaturizeButton),
            window.standardWindowButton(.zoomButton),
        ].compactMap { $0 }
        guard let titlebarView = buttons.first?.superview,
              let titlebarContainer = titlebarView.superview else { return }

        isAligning = true
        defer { isAligning = false }

        // 1. 先恢复标题栏容器与三颗标准按钮可见性（AppKit 在修改标准按钮 isHidden 时可能同步重排标题栏，
        //    因此必须先于 frame / origin 居中赋值执行）。
        if titlebarContainer.isHidden { titlebarContainer.isHidden = false }
        if titlebarContainer.alphaValue < 0.99 { titlebarContainer.alphaValue = 1.0 }
        if titlebarView.isHidden { titlebarView.isHidden = false }
        if titlebarView.alphaValue < 0.99 { titlebarView.alphaValue = 1.0 }
        for button in buttons {
            if button.isHidden { button.isHidden = false }
            if button.alphaValue < 0.99 { button.alphaValue = 1.0 }
        }

        // 2. 同步标题栏容器全几何（origin.x / origin.y / width / height），防止窗口缩放或状态恢复时漂移。
        if let themeFrame = titlebarContainer.superview {
            let expectedOriginY = themeFrame.isFlipped ? 0 : (themeFrame.bounds.height - headerHeight)
            let expectedFrame = NSRect(
                x: 0,
                y: expectedOriginY,
                width: themeFrame.bounds.width,
                height: headerHeight
            )
            if abs(titlebarContainer.frame.origin.x - expectedFrame.origin.x) > 0.5
                || abs(titlebarContainer.frame.origin.y - expectedFrame.origin.y) > 0.5
                || abs(titlebarContainer.frame.width - expectedFrame.width) > 0.5
                || abs(titlebarContainer.frame.height - expectedFrame.height) > 0.5 {
                titlebarContainer.frame = expectedFrame
            }
            if abs(titlebarView.frame.origin.x) > 0.5
                || abs(titlebarView.frame.origin.y) > 0.5
                || abs(titlebarView.frame.width - titlebarContainer.bounds.width) > 0.5
                || abs(titlebarView.frame.height - titlebarContainer.bounds.height) > 0.5 {
                titlebarView.frame = titlebarContainer.bounds
            }
        }

        // 3. 将红黄绿按钮居中对齐于 46pt 顶栏中线。
        let targetCenterYFromTop = headerHeight / 2.0
        for (index, button) in buttons.enumerated() {
            let size = button.frame.size
            let x = 14.0 + CGFloat(index) * 20.0
            let y: CGFloat = if titlebarView.isFlipped {
                round(targetCenterYFromTop - size.height / 2.0)
            } else {
                round(titlebarView.bounds.height - targetCenterYFromTop - size.height / 2.0)
            }
            if abs(button.frame.origin.x - x) > 0.5 || abs(button.frame.origin.y - y) > 0.5 {
                button.setFrameOrigin(NSPoint(x: x, y: y))
            }
        }
    }

    private static func detach(key: ObjectIdentifier) {
        guard let tokens = observerTokensByWindow.removeValue(forKey: key) else { return }
        let center = NotificationCenter.default
        for token in tokens {
            center.removeObserver(token)
        }
    }
}

@MainActor
final class DevEnvAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSMenuDelegate {
    @MainActor
    struct PopoverEventMonitorFactory {
        var addGlobalMouseDown: (@escaping @MainActor (Int?) -> Void) -> Any?
        var addLocalEscapeKeyDown: (@escaping @MainActor () -> Bool) -> Any?
        var removeMonitor: (Any) -> Void
        var addActiveSpaceDidChange: @MainActor (@escaping @MainActor () -> Void) -> NSObjectProtocol
        var removeWorkspaceObserver: @MainActor (NSObjectProtocol) -> Void

        init(
            addGlobalMouseDown: @escaping (@escaping @MainActor (Int?) -> Void) -> Any?,
            addLocalEscapeKeyDown: @escaping (@escaping @MainActor () -> Bool) -> Any?,
            removeMonitor: @escaping (Any) -> Void,
            addActiveSpaceDidChange: @escaping @MainActor (@escaping @MainActor () -> Void) -> NSObjectProtocol = PopoverEventMonitorFactory.liveAddActiveSpaceDidChange,
            removeWorkspaceObserver: @escaping @MainActor (NSObjectProtocol) -> Void = PopoverEventMonitorFactory.liveRemoveWorkspaceObserver
        ) {
            self.addGlobalMouseDown = addGlobalMouseDown
            self.addLocalEscapeKeyDown = addLocalEscapeKeyDown
            self.removeMonitor = removeMonitor
            self.addActiveSpaceDidChange = addActiveSpaceDidChange
            self.removeWorkspaceObserver = removeWorkspaceObserver
        }

        private static func liveAddActiveSpaceDidChange(_ handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    handler()
                }
            }
        }

        private static func liveRemoveWorkspaceObserver(_ observer: NSObjectProtocol) {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }

        static let live = PopoverEventMonitorFactory(
            addGlobalMouseDown: { handler in
                NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
                    let eventNumber = StatusBarClickActionPolicy.mouseEventNumber(from: event)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            handler(eventNumber)
                        }
                    }
                }
            },
            addLocalEscapeKeyDown: { handler in
                NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
                    guard event.keyCode == 53 else { return event }
                    let consumed = MainActor.assumeIsolated { handler() }
                    return consumed ? nil : event
                }
            },
            removeMonitor: { monitor in
                NSEvent.removeMonitor(monitor)
            }
        )
    }

    let projectsModel: ProjectsViewModel
    let runCoordinator: ProjectRunCoordinator
    let updateController: UpdateController
    let localControlController: LocalControlController
    let skillController: DevEnvSkillController
    let statusBarPanelModel: StatusBarPanelModel
    private lazy var updateWindowController = UpdateWindowController(controller: updateController)
    private(set) var statusItem: NSStatusItem?
    private(set) var statusMenu = NSMenu()
    private(set) var statusPopover = NSPopover()
    private(set) var statusBarIconState = StatusBarIconState(runningCount: 0, readyCount: 0, exceptionalCount: 0)
    private(set) var statusBarIconRenderCount = 0
    private(set) var statusMenuRebuildCount = 0
    private(set) var isPopoverContentMounted = false
    private(set) var popoverCloseTeardownCount = 0
    private var popoverMonitorFactory: PopoverEventMonitorFactory
    private var popoverGlobalClickMonitor: Any?
    private var popoverLocalKeyMonitor: Any?
    private var popoverActiveSpaceObserver: NSObjectProtocol?
    private(set) var statusContextMenuHostPanel: NSPanel?
    private weak var adoptedStatusContextMenuWindow: NSWindow?
    private var statusContextMenuKnownWindowIDs: Set<ObjectIdentifier> = []
    private var statusContextMenuAnchorWindow: NSWindow?
    private var statusContextMenuActiveSpaceObserver: NSObjectProtocol?
    private var popoverCloseInitiatedExplicitly = false
    private var isClosingStatusPopover = false
    private var autoDismissRecordedForCurrentClose = false
    private var popoverPresentationID: UInt64 = 0
    private var lastPopoverAutoDismissTime: Date?
    private var lastPopoverAutoDismissEventNumber: Int?
    private var cancellables: Set<AnyCancellable> = []
    private var windowObservers: [NSObjectProtocol] = []
    private var fillDoubleClickMonitor: Any?
    private var mainWindowOpener: (() -> Void)?
    private var fallbackMainWindow: NSWindow?
    private var isMainWindowReady = false
    private var pendingMainWindowRequest: MainWindowRequest?
    private(set) var launchedInBackground: Bool
    private(set) var suppressedAutoUpdateOnLaunch = false

    var hasActivePopoverMonitors: Bool {
        popoverGlobalClickMonitor != nil
            || popoverLocalKeyMonitor != nil
            || popoverActiveSpaceObserver != nil
    }

    var hasActiveStatusContextMenuResources: Bool {
        statusContextMenuHostPanel != nil
            || adoptedStatusContextMenuWindow != nil
            || statusContextMenuActiveSpaceObserver != nil
            || !statusContextMenuKnownWindowIDs.isEmpty
            || statusContextMenuAnchorWindow != nil
    }

    var isStatusPopoverPresented: Bool {
        (statusPopover.isShown || isPopoverContentMounted) && !isClosingStatusPopover
    }

    private struct MainWindowRequest {
        var action: DevEnvStatusBarAction = .open
        var configurationID: String?
        var detailTab: String?
        var openInspector = false
        var route: MainRoute?
        var workspaceID: String?
    }

    override convenience init() {
        let projectsModel = ProjectsViewModel()
        self.init(
            projectsModel: projectsModel,
            runCoordinator: ProjectRunCoordinator(projectsModel: projectsModel)
        )
    }

    init(
        projectsModel: ProjectsViewModel,
        runCoordinator: ProjectRunCoordinator,
        localControlController: LocalControlController? = nil,
        skillController: DevEnvSkillController? = nil,
        updateController: UpdateController = UpdateController(),
        launchedInBackground: Bool? = nil,
        popoverMonitorFactory: PopoverEventMonitorFactory = .live
    ) {
        self.projectsModel = projectsModel
        self.runCoordinator = runCoordinator
        self.updateController = updateController
        self.localControlController = localControlController ?? LocalControlController(
            projectsModel: projectsModel,
            runCoordinator: runCoordinator
        )
        self.skillController = skillController ?? DevEnvSkillController()
        self.statusBarPanelModel = StatusBarPanelModel(
            projectsModel: projectsModel,
            runCoordinator: runCoordinator
        )
        self.launchedInBackground = launchedInBackground ?? CommandLine.arguments.contains("--background")
        self.popoverMonitorFactory = popoverMonitorFactory
        super.init()
        configureStatusPopoverAndCallbacks()
        observeStatusBarInputs()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStatusItem()
        installFillDoubleClickMonitor()
        observeWindowLifecycle()
        updateStatusBarButtonIfNeeded(force: true)
        let isRunningUnderXCTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        if !isRunningUnderXCTest {
            localControlController.startIfEnabled()
            skillController.autoSyncIfEnabled()
        }
        let skipMainWindow = launchedInBackground
        DispatchQueue.main.async { [weak self] in
            self?.updateDockVisibility()
            if !skipMainWindow {
                self?.openMainWindow()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        openMainWindow()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        statusBarPanelModel.cancelInlineBatchStart()
        closeStatusPopover(forceImmediateTeardown: true)
        statusMenu.cancelTrackingWithoutAnimation()
        tearDownStatusContextMenuPresentation()
        let shouldTerminate = runCoordinator.terminateAllForApplicationExit()
        if shouldTerminate {
            localControlController.stop()
        }
        return shouldTerminate ? .terminateNow : .terminateCancel
    }

    private func configureStatusPopoverAndCallbacks() {
        statusPopover.behavior = .transient
        // 禁用关闭淡出动画（Task-BarClick-003）：macOS 26/27 下 animates = true 的关闭动画耗时 ~533ms
        // 且期间 isShown 仍为 true 并阻塞重开；关闭动画后开合均在 ~1ms 内同步完成，消除点击死区。
        statusPopover.animates = false
        statusPopover.delegate = self
        statusMenu.delegate = self

        statusBarPanelModel.onFocusTerminal = { [weak self] configurationID, openInspector in
            self?.focusTerminalInMainWindow(configurationID: configurationID, openInspector: openInspector)
        }
        statusBarPanelModel.onShowConfiguration = { [weak self] configurationID in
            self?.openMainWindow(configurationID: configurationID, detailTab: "详情")
        }
        statusBarPanelModel.onOpenMainRoute = { [weak self] route, workspaceID in
            self?.openMainWindow(route: route, workspaceID: workspaceID)
        }
        statusBarPanelModel.onOpenMainWindow = { [weak self] in
            self?.openMainWindow()
        }
        statusBarPanelModel.onCheckForUpdates = { [weak self] in
            self?.checkForUpdates(userInitiated: true)
        }
        statusBarPanelModel.onQuitApp = {
            NSApplication.shared.terminate(nil)
        }
        statusBarPanelModel.onClosePopover = { [weak self] in
            self?.closeStatusPopover()
        }
        localControlController.onFocusTerminal = { [weak self] configurationID, openInspector in
            guard let self else { return false }
            self.focusTerminalInMainWindow(configurationID: configurationID, openInspector: openInspector)
            return true
        }
    }

    private func installStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            // 使用 mouseDown 响应（REV-001）：避免 `.transient` Popover 在 mouseDown 关闭后被 mouseUp 立即重开。
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.toolTip = "DevEnv"
        }
        statusItem = item
        updateStatusBarButtonIfNeeded(force: true)
    }

    private func installFillDoubleClickMonitor() {
        guard fillDoubleClickMonitor == nil else { return }
        fillDoubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleFillDoubleClick(event)
            }
            return event
        }
    }

    private func handleFillDoubleClick(_ event: NSEvent) {
        guard event.clickCount == 2,
              let window = event.window,
              WindowFillToggle.shouldToggle(at: event.locationInWindow, in: window)
        else { return }
        WindowFillToggle.toggle(window)
    }

    /// 仅监听运行会话变化并按状态值去重更新顶部图标；Popver 关闭态与右键菜单零后台重建（DEC-002）。
    private func observeStatusBarInputs() {
        runCoordinator.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.updateStatusBarButtonIfNeeded() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .devEnvCheckForUpdates)
            .sink { [weak self] _ in
                Task { @MainActor in self?.checkForUpdates(userInitiated: true) }
            }
            .store(in: &cancellables)
    }

    private func observeWindowLifecycle() {
        let center = NotificationCenter.default
        for name in [
            NSWindow.didBecomeMainNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.willCloseNotification,
        ] {
            windowObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let window = notification.object as? NSWindow
                Task { @MainActor in
                    if name != NSWindow.willCloseNotification,
                       let window,
                       window.styleMask.contains(.titled),
                       !(window is NSPanel) {
                        Self.configureMainWindow(window)
                    }
                    await Task.yield()
                    self?.updateDockVisibility()
                }
            })
        }
        for name in [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification,
        ] {
            windowObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { notification in
                guard let window = notification.object as? NSWindow else { return }
                Task { @MainActor in
                    guard window.styleMask.contains(.titled), !(window is NSPanel) else { return }
                    Self.alignTrafficLights(in: window)
                }
            })
        }
    }

    private func updateDockVisibility() {
        let hasMainWindow = NSApplication.shared.windows.contains { window in
            window.styleMask.contains(.titled) && (window.isVisible || window.isMiniaturized)
        }
        NSApplication.shared.setActivationPolicy(hasMainWindow ? .regular : .accessory)
    }

    func connectMainWindow(open: @escaping () -> Void) {
        mainWindowOpener = open
        isMainWindowReady = true
        // SwiftUI 主窗口已经出现，关闭可能存在的 AppKit 兜底窗口，避免出现两个主窗口。
        dismissFallbackMainWindow()
        deliverPendingMainWindowRequest()
    }

    func disconnectMainWindow() {
        isMainWindowReady = false
    }

    func openMainWindow(configurationID: String? = nil, detailTab: String? = nil) {
        enqueueMainWindowRequest(
            MainWindowRequest(
                action: .open,
                configurationID: configurationID,
                detailTab: detailTab,
                openInspector: false
            )
        )
    }

    /// 统一的主窗口终端聚焦入口（DEC-001: A），供状态栏与 CLI `devenv focus` 复用：
    /// 唤起主窗口并将指定运行配置聚焦到终端舞台（尊重双屏/导播台布局，不对未启动配置隐式拉空 Shell）。
    func focusTerminalInMainWindow(configurationID: String, openInspector: Bool = false) {
        enqueueMainWindowRequest(
            MainWindowRequest(
                action: .focusTerminal,
                configurationID: configurationID,
                detailTab: nil,
                openInspector: openInspector
            )
        )
    }

    /// 打开主窗口并直达指定顶层路由（可选同步切换工作区），供状态栏账号/端口/运行监控跳转复用。
    func openMainWindow(route: MainRoute, workspaceID: String? = nil) {
        enqueueMainWindowRequest(
            MainWindowRequest(
                action: .openRoute,
                route: route,
                workspaceID: workspaceID
            )
        )
    }

    private func enqueueMainWindowRequest(_ request: MainWindowRequest) {
        launchedInBackground = false
        pendingMainWindowRequest = request
        NSApplication.shared.setActivationPolicy(.regular)
        // 正常情况下由 SwiftUI 单例 Window 场景创建并前置主窗口。
        // 但在「登录时重新打开窗口」等状态恢复 / 后台启动路径下，SwiftUI 不会自动创建 Window 场景窗口，
        // DevEnvMainWindowContent.onAppear 不会触发，mainWindowOpener 始终为 nil。
        // 此时 (以及任何窗口已关闭后) 兜底用 AppKit 直接呈现主窗口，避免菜单栏 / Dock 唤起变成静默空操作。
        if let opener = mainWindowOpener {
            opener()
        } else {
            // 延迟短时间后再兜底建窗：正常启动时 SwiftUI Window 场景会很快自动显示并注册 opener，
            // 先复查，避免与随后出现的 SwiftUI 窗口重复。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self else { return }
                if self.mainWindowOpener == nil {
                    self.presentFallbackMainWindow()
                }
            }
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        ensureMainWindowVisible()
        deliverPendingMainWindowRequest()
    }

    /// 兜底主窗口：当 SwiftUI Window 场景无法自动建窗时，用 AppKit 自持窗口承载同一 ContentView。
    private func presentFallbackMainWindow() {
        // 复用已有的兜底窗口（例如关闭后再次唤起）。
        if let window = fallbackMainWindow {
            ensureVisibleFrame(for: window)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        Self.configureMainWindow(window)
        window.contentViewController = NSHostingController(rootView: ContentView(
            projectsModel: projectsModel,
            runCoordinator: runCoordinator,
            localControlController: localControlController,
            skillController: skillController
        ))
        fallbackMainWindow = window
        if let screen = NSScreen.main {
            let size = NSSize(width: 1280, height: 800)
            let origin = NSPoint(
                x: screen.visibleFrame.midX - size.width / 2,
                y: screen.visibleFrame.midY - size.height / 2
            )
            window.setFrame(NSRect(origin: origin, size: size), display: false)
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func dismissFallbackMainWindow() {
        guard let window = fallbackMainWindow else { return }
        fallbackMainWindow = nil
        window.orderOut(nil)
        window.close()
    }

    /// 让主窗口落在某块屏幕的可见区域内；若窗口完全落在所有屏幕之外则移回主屏居中。
    private func ensureMainWindowVisible() {
        for window in NSApplication.shared.windows {
            guard window.styleMask.contains(.titled), !(window is NSPanel) else { continue }
            ensureVisibleFrame(for: window)
        }
    }

    private func ensureVisibleFrame(for window: NSWindow) {
        let frame = window.frame
        let onAnyScreen = NSScreen.screens.contains { screen in
            screen.visibleFrame.intersects(frame)
        }
        guard !onAnyScreen, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let size = window.frame.size
        let origin = NSPoint(
            x: screen.visibleFrame.midX - size.width / 2,
            y: screen.visibleFrame.midY - size.height / 2
        )
        window.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    static func configureMainWindow(_ window: NSWindow) {
        window.styleMask.formUnion([.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView])
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.title = "DevEnv"
        window.isReleasedWhenClosed = false
        WindowTrafficLightsAligner.attach(to: window)
    }

    static func alignTrafficLights(in window: NSWindow, headerHeight: CGFloat = WindowChromeLayout.topBarHeight) {
        WindowTrafficLightsAligner.align(in: window, headerHeight: headerHeight)
    }

    private func deliverPendingMainWindowRequest() {
        guard isMainWindowReady, let request = pendingMainWindowRequest else { return }
        pendingMainWindowRequest = nil
        var userInfo: [AnyHashable: Any] = [:]
        if let configurationID = request.configurationID { userInfo["configurationID"] = configurationID }
        if let detailTab = request.detailTab { userInfo["detailTab"] = detailTab }
        if request.openInspector { userInfo["openInspector"] = true }
        if let route = request.route { userInfo["route"] = route.rawValue }
        if let workspaceID = request.workspaceID { userInfo["workspaceID"] = workspaceID }
        let notificationInfo = userInfo.isEmpty ? nil : userInfo
        postStatusBarAction(request.action, userInfo: notificationInfo)
    }

    // MARK: - 状态栏图标、Popover 与右键精简菜单（DEC-002 ~ DEC-007）

    func updateStatusBarButtonIfNeeded(force: Bool = false) {
        let nextState = StatusBarIconState.from(summary: runCoordinator.sessionSummary)
        guard force || nextState != statusBarIconState else { return }
        statusBarIconState = nextState
        statusBarIconRenderCount += 1

        guard let button = statusItem?.button else { return }
        button.image = makeStatusBarIconImage(showsFailureDot: nextState.showsFailureDot)
        if nextState.showsRunningCount {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .baselineOffset: -0.5,
            ]
            button.attributedTitle = NSAttributedString(string: " \(nextState.runningCount)", attributes: attributes)
            button.imagePosition = .imageLeading
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
        }
        button.toolTip = nextState.toolTip
    }

    private func makeStatusBarIconImage(showsFailureDot: Bool) -> NSImage? {
        guard let base = NSImage(named: "StatusBarIcon")?.copy() as? NSImage else { return nil }
        base.size = NSSize(width: 18, height: 18)
        if !showsFailureDot {
            base.isTemplate = true
            return base
        }

        // 存在 Run Failure 异常时叠加红色圆点指示（DEC-006: A）；
        // 在绘制回调内按当前菜单条外观用 labelColor 绘制模板图标，确保深浅菜单条均高对比可读。
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let iconRect = NSRect(x: 0, y: 0, width: 18, height: 18)
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.beginTransparencyLayer(in: iconRect, auxiliaryInfo: nil)
                base.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                ctx.setBlendMode(.sourceAtop)
                ctx.setFillColor(NSColor.labelColor.cgColor)
                ctx.fill(iconRect)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            } else {
                base.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            let dotRect = NSRect(x: rect.width - 6.5, y: rect.height - 6.5, width: 6, height: 6)
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let event = NSApp?.currentEvent
        let isSecondaryClick = event?.type == .rightMouseDown
            || event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) == true)
        _ = handleStatusItemAction(
            isSecondaryClick: isSecondaryClick,
            eventNumber: StatusBarClickActionPolicy.mouseEventNumber(from: event),
            now: Date(),
            relativeTo: sender
        )
    }

    @discardableResult
    func handleStatusItemAction(
        isSecondaryClick: Bool,
        eventNumber: Int? = nil,
        now: Date = Date(),
        relativeTo button: NSStatusBarButton? = nil
    ) -> StatusBarClickDecision {
        let elapsed = lastPopoverAutoDismissTime.map { now.timeIntervalSince($0) }
        let decision = StatusBarClickActionPolicy.decide(
            isSecondaryClick: isSecondaryClick,
            isPopoverShown: isStatusPopoverPresented,
            eventNumber: eventNumber,
            lastAutoDismissEventNumber: lastPopoverAutoDismissEventNumber,
            elapsedSinceAutoDismiss: elapsed
        )
        switch decision {
        case .showContextMenu:
            clearPopoverAutoDismissRecord()
            if let anchor = button ?? statusItem?.button {
                presentStatusContextMenu(from: anchor)
            } else {
                closeStatusPopover(forceImmediateTeardown: true)
                rebuildStatusMenu()
            }
        case .closePopover:
            clearPopoverAutoDismissRecord()
            closeStatusPopover()
        case .ignoreReentry:
            clearPopoverAutoDismissRecord()
        case .openPopover:
            clearPopoverAutoDismissRecord()
            openStatusPopover(relativeTo: button ?? statusItem?.button)
        }
        return decision
    }

    func toggleStatusPopover(relativeTo button: NSStatusBarButton? = nil) {
        _ = handleStatusItemAction(isSecondaryClick: false, relativeTo: button)
    }

    func openStatusPopover(relativeTo button: NSStatusBarButton? = nil) {
        guard let anchor = button ?? statusItem?.button, anchor.window != nil else { return }
        if statusPopover.isShown {
            popoverCloseInitiatedExplicitly = true
            statusPopover.close()
        }
        popoverPresentationID &+= 1
        popoverCloseInitiatedExplicitly = false
        isClosingStatusPopover = false
        autoDismissRecordedForCurrentClose = false
        clearPopoverAutoDismissRecord()
        let rootView = StatusBarPopoverView(
            panelModel: statusBarPanelModel,
            projectsModel: projectsModel,
            runCoordinator: runCoordinator
        )
        let hostingController = NSHostingController(rootView: rootView)
        statusPopover.appearance = NSApplication.shared.appearance
        statusPopover.contentViewController = hostingController
        isPopoverContentMounted = true
        installPopoverMonitors()
        statusBarPanelModel.handlePopoverDidOpen()
        statusPopover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        guard statusPopover.isShown else {
            tearDownStatusPopoverContent()
            return
        }
        configurePopoverWindowForFullScreenSpaces(statusPopover)
        let mainWindows = NSApplication.shared.windows.filter { window in
            window.styleMask.contains(.titled) && !(window is NSPanel)
        }
        let hasVisibleMainWindow = mainWindows.contains(where: \.isVisible)
        let hasMiniaturizedMainWindow = mainWindows.contains(where: \.isMiniaturized)
        if StatusBarClickActionPolicy.shouldActivateApplicationForPopover(
            hasVisibleMainWindow: hasVisibleMainWindow,
            hasMiniaturizedMainWindow: hasMiniaturizedMainWindow
        ) {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        statusPopover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
    }

    func popoverWillShow(_ notification: Notification) {
        guard (notification.object as? NSPopover) == nil || (notification.object as? NSPopover) === statusPopover else {
            return
        }
        configurePopoverWindowForFullScreenSpaces(statusPopover)
    }

    private func configurePopoverWindowForFullScreenSpaces(_ popover: NSPopover) {
        guard let window = popover.contentViewController?.view.window else { return }
        let normalized = StatusBarClickActionPolicy.normalizedPopoverWindowCollectionBehavior(window.collectionBehavior)
        if window.collectionBehavior != normalized {
            window.collectionBehavior = normalized
        }
    }

    func closeStatusPopover(forceImmediateTeardown: Bool = false) {
        performCloseStatusPopover(
            forceImmediateTeardown: forceImmediateTeardown,
            isExplicit: true,
            autoDismissEventNumber: nil,
            now: Date()
        )
    }

    func closeStatusPopoverFromExternalClick(eventNumber: Int?, now: Date = Date()) {
        performCloseStatusPopover(
            forceImmediateTeardown: false,
            isExplicit: false,
            autoDismissEventNumber: eventNumber,
            now: now
        )
    }

    private func performCloseStatusPopover(
        forceImmediateTeardown: Bool,
        isExplicit: Bool,
        autoDismissEventNumber: Int?,
        now: Date
    ) {
        popoverCloseInitiatedExplicitly = isExplicit
        isClosingStatusPopover = true
        if isExplicit {
            autoDismissRecordedForCurrentClose = false
        } else {
            recordPopoverAutoDismissIfNeeded(eventNumber: autoDismissEventNumber, now: now)
            autoDismissRecordedForCurrentClose = true
        }
        removePopoverMonitors()
        statusBarPanelModel.clearSensitiveStateForClosing()
        if statusPopover.isShown {
            if forceImmediateTeardown {
                statusPopover.close()
                tearDownStatusPopoverContent()
            } else {
                // `animates = false` 下由 `performClose(nil)` 同步隐藏窗口并经 `popoverDidClose` 执行单次卸载（REV-005 / Task-BarClick-003）。
                statusPopover.performClose(nil)
            }
        } else if isPopoverContentMounted || statusPopover.contentViewController != nil {
            tearDownStatusPopoverContent()
        } else {
            isClosingStatusPopover = false
            popoverCloseInitiatedExplicitly = false
            autoDismissRecordedForCurrentClose = false
        }
    }

    func popoverWillClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) == nil || (notification.object as? NSPopover) === statusPopover else {
            return
        }
        isClosingStatusPopover = true
        removePopoverMonitors()
        statusBarPanelModel.clearSensitiveStateForClosing()
        if !popoverCloseInitiatedExplicitly && !autoDismissRecordedForCurrentClose {
            let eventNumber = StatusBarClickActionPolicy.mouseEventNumber(from: NSApp?.currentEvent)
            recordPopoverAutoDismissIfNeeded(
                eventNumber: eventNumber,
                now: Date()
            )
            autoDismissRecordedForCurrentClose = true
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) == nil || (notification.object as? NSPopover) === statusPopover else {
            return
        }
        let hadMountedOrClosingState = isPopoverContentMounted
            || statusPopover.contentViewController != nil
            || isClosingStatusPopover
        if hadMountedOrClosingState && !autoDismissRecordedForCurrentClose {
            let eventNumber = popoverCloseInitiatedExplicitly
                ? nil
                : StatusBarClickActionPolicy.mouseEventNumber(from: NSApp?.currentEvent)
            recordPopoverAutoDismissIfNeeded(
                eventNumber: eventNumber,
                now: Date()
            )
        } else {
            popoverCloseInitiatedExplicitly = false
        }
        isClosingStatusPopover = false
        autoDismissRecordedForCurrentClose = false
        tearDownStatusPopoverContent()
    }

    func recordPopoverAutoDismissIfNeeded(eventNumber: Int?, now: Date = Date()) {
        if !popoverCloseInitiatedExplicitly {
            lastPopoverAutoDismissEventNumber = eventNumber
            lastPopoverAutoDismissTime = now
        }
        popoverCloseInitiatedExplicitly = false
    }

    private func clearPopoverAutoDismissRecord() {
        lastPopoverAutoDismissEventNumber = nil
        lastPopoverAutoDismissTime = nil
    }

    func installPopoverMonitorsForMountedPopover() {
        popoverPresentationID &+= 1
        isClosingStatusPopover = false
        popoverCloseInitiatedExplicitly = false
        autoDismissRecordedForCurrentClose = false
        isPopoverContentMounted = statusPopover.contentViewController != nil
        installPopoverMonitors()
    }

    private func installPopoverMonitors() {
        removePopoverMonitors()
        let capturedPresentationID = popoverPresentationID
        popoverGlobalClickMonitor = popoverMonitorFactory.addGlobalMouseDown { [weak self] eventNumber in
            guard let self,
                  self.popoverPresentationID == capturedPresentationID,
                  self.isStatusPopoverPresented else { return }
            self.closeStatusPopoverFromExternalClick(eventNumber: eventNumber)
        }
        popoverLocalKeyMonitor = popoverMonitorFactory.addLocalEscapeKeyDown { [weak self] in
            guard let self,
                  self.popoverPresentationID == capturedPresentationID,
                  self.isStatusPopoverPresented else { return false }
            self.closeStatusPopover()
            return true
        }
        popoverActiveSpaceObserver = popoverMonitorFactory.addActiveSpaceDidChange { [weak self] in
            guard let self,
                  self.popoverPresentationID == capturedPresentationID,
                  self.isStatusPopoverPresented else { return }
            self.closeStatusPopover()
        }
    }

    private func removePopoverMonitors() {
        if let monitor = popoverGlobalClickMonitor {
            popoverMonitorFactory.removeMonitor(monitor)
            popoverGlobalClickMonitor = nil
        }
        if let monitor = popoverLocalKeyMonitor {
            popoverMonitorFactory.removeMonitor(monitor)
            popoverLocalKeyMonitor = nil
        }
        if let observer = popoverActiveSpaceObserver {
            popoverMonitorFactory.removeWorkspaceObserver(observer)
            popoverActiveSpaceObserver = nil
        }
    }

    private func tearDownStatusPopoverContent() {
        removePopoverMonitors()
        isClosingStatusPopover = false
        popoverCloseInitiatedExplicitly = false
        autoDismissRecordedForCurrentClose = false
        guard isPopoverContentMounted || statusPopover.contentViewController != nil else { return }
        isPopoverContentMounted = false
        popoverCloseTeardownCount += 1
        statusBarPanelModel.handlePopoverDidClose()
        statusPopover.contentViewController = nil
    }

    private func presentStatusContextMenu(from button: NSStatusBarButton) {
        closeStatusPopover(forceImmediateTeardown: true)
        rebuildStatusMenu()
        guard StatusBarClickActionPolicy.canPresentContextMenu(anchorWindowFrame: button.window?.frame) else {
            statusItem?.menu = nil
            tearDownStatusContextMenuPresentation()
            return
        }
        prepareStatusContextMenuHost(for: button)
        button.highlight(true)
        defer {
            button.highlight(false)
            statusItem?.menu = nil
            tearDownStatusContextMenuPresentation()
        }
        let origin = StatusBarClickActionPolicy.contextMenuPopUpOrigin(
            buttonBounds: button.bounds,
            isFlipped: button.isFlipped
        )
        _ = statusMenu.popUp(positioning: nil, at: origin, in: button)
    }

    /// 在目标屏幕建立 `1×1` 透明无阴影的非激活宿主 `NSPanel`，配合 `menuWillOpen` 纳管原生菜单窗
    /// 进入外部原生全屏 Space，并注册临时 Space 切换监听以便切换时收起（Task-BarRightClick-006）。
    func prepareStatusContextMenuHost(for button: NSStatusBarButton) {
        tearDownStatusContextMenuPresentation()
        statusContextMenuAnchorWindow = button.window
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = button.window?.screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
        if let screen = targetScreen {
            let panelFrame = StatusBarClickActionPolicy.contextMenuHostPanelFrame(
                anchorWindowFrame: button.window?.frame ?? .zero,
                screenFrame: screen.frame,
                mouseLocation: mouseLocation
            )
            let panel = NSPanel(
                contentRect: panelFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.level = .popUpMenu
            panel.collectionBehavior = StatusBarClickActionPolicy.normalizedContextMenuHostPanelCollectionBehavior(
                panel.collectionBehavior
            )
            panel.orderFrontRegardless()
            statusContextMenuHostPanel = panel
        }
        statusContextMenuKnownWindowIDs = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        statusContextMenuActiveSpaceObserver = popoverMonitorFactory.addActiveSpaceDidChange { [weak self] in
            guard let self else { return }
            self.statusMenu.cancelTrackingWithoutAnimation()
            self.tearDownStatusContextMenuPresentation()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        adoptStatusContextMenuWindowIfNeeded(in: NSApplication.shared.windows)
    }

    @discardableResult
    func adoptStatusContextMenuWindowIfNeeded(in windows: [NSWindow]) -> NSWindow? {
        guard let panel = statusContextMenuHostPanel else { return nil }
        if let existingChild = adoptedStatusContextMenuWindow {
            panel.removeChildWindow(existingChild)
            adoptedStatusContextMenuWindow = nil
        }
        let descriptors = windows.map { window in
            StatusBarMenuWindowDescriptor(
                isNewlyCreated: !statusContextMenuKnownWindowIDs.contains(ObjectIdentifier(window)),
                isHostPanel: window === panel,
                isAnchorButtonWindow: window === statusContextMenuAnchorWindow,
                hasParent: window.parent != nil,
                isPanel: window is NSPanel,
                isTitled: window.styleMask.contains(.titled),
                collectionBehavior: window.collectionBehavior
            )
        }
        guard let selectedIndex = StatusBarClickActionPolicy.selectTopLevelContextMenuWindowIndex(from: descriptors) else {
            return nil
        }
        let menuWindow = windows[selectedIndex]
        let normalized = StatusBarClickActionPolicy.normalizedContextMenuWindowCollectionBehavior(
            menuWindow.collectionBehavior
        )
        if menuWindow.collectionBehavior != normalized {
            menuWindow.collectionBehavior = normalized
        }
        panel.addChildWindow(menuWindow, ordered: .above)
        adoptedStatusContextMenuWindow = menuWindow
        return menuWindow
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        statusItem?.menu = nil
        tearDownStatusContextMenuPresentation()
    }

    func tearDownStatusContextMenuPresentation() {
        if let observer = statusContextMenuActiveSpaceObserver {
            popoverMonitorFactory.removeWorkspaceObserver(observer)
            statusContextMenuActiveSpaceObserver = nil
        }
        if let panel = statusContextMenuHostPanel {
            if let child = adoptedStatusContextMenuWindow {
                panel.removeChildWindow(child)
                adoptedStatusContextMenuWindow = nil
            }
            panel.orderOut(nil)
            panel.close()
            statusContextMenuHostPanel = nil
        } else {
            adoptedStatusContextMenuWindow = nil
        }
        statusContextMenuKnownWindowIDs.removeAll()
        statusContextMenuAnchorWindow = nil
    }

    /// 懒构建右键精简原生菜单（DEC-002）：仅在右键展开或测试显式调用时构建，绝不在后台空闲态重绘。
    func rebuildStatusMenu() {
        statusMenuRebuildCount += 1
        let menu = makeMenu(width: 228)

        let open = menuAction("打开 DevEnv", action: #selector(openDevEnv(_:)))
        open.image = NSImage(named: "AppIcon")?.copy() as? NSImage
        open.image?.size = NSSize(width: 18, height: 18)
        menu.addItem(open)
        menu.addItem(.separator())

        let iconState = StatusBarIconState.from(summary: runCoordinator.sessionSummary)
        let summary = NSMenuItem(title: iconState.compactSummaryText, action: nil, keyEquivalent: "")
        summary.isEnabled = false
        summary.image = NSImage(size: NSSize(width: 12, height: 18), flipped: false) { rect in
            let color: NSColor = if iconState.showsFailureDot {
                .systemRed
            } else if iconState.runningCount > 0 {
                .systemGreen
            } else if iconState.readyCount > 0 {
                .systemBlue
            } else {
                .secondaryLabelColor
            }
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 2, y: rect.midY - 4, width: 8, height: 8)).fill()
            return true
        }
        menu.addItem(summary)
        menu.addItem(.separator())

        let allConfigurations = runCoordinator.runConfigurations()
        let stopTitle = runCoordinator.canCloseBatch(in: allConfigurations) ? "全部工作区关闭" : "全部工作区停止"
        let stop = menuAction(stopTitle, symbol: "stop.fill", action: #selector(requestStopAll(_:)))
        stop.isEnabled = runCoordinator.canStopBatch(in: allConfigurations)
        menu.addItem(stop)
        menu.addItem(.separator())

        let checkUpdates = menuAction(
            "检查更新…",
            symbol: "arrow.triangle.2.circlepath",
            action: #selector(checkForUpdatesMenu(_:))
        )
        menu.addItem(checkUpdates)
        menu.addItem(.separator())

        let quit = menuAction(
            "退出 DevEnv…",
            symbol: "rectangle.portrait.and.arrow.right",
            action: #selector(quitDevEnv(_:))
        )
        quit.keyEquivalent = "q"
        menu.addItem(quit)

        statusMenu.removeAllItems()
        for item in menu.items {
            menu.removeItem(item)
            statusMenu.addItem(item)
        }
        statusMenu.minimumWidth = menu.minimumWidth
        statusMenu.font = menu.font
        statusMenu.autoenablesItems = false
        if #available(macOS 27.0, *) {
            showMenuImages(in: statusMenu)
        }
    }

    @available(macOS 27.0, *)
    private func showMenuImages(in menu: NSMenu) {
        for item in menu.items {
            // Access the macOS 27 property at runtime so the pinned Xcode 26 SDK can still compile this app.
            if item.image != nil { item.setValue(1, forKey: "preferredImageVisibility") }
            if let submenu = item.submenu { showMenuImages(in: submenu) }
        }
    }

    private func makeMenu(width: CGFloat) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.minimumWidth = width
        menu.font = .systemFont(ofSize: 13)
        return menu
    }

    private func menuAction(_ title: String, symbol: String? = nil, action: Selector, id: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = id
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    @objc private func requestStopAll(_ sender: NSMenuItem) {
        statusBarPanelModel.requestBatchStop(workspaceID: sender.representedObject as? String)
    }

    @objc private func openDevEnv(_: NSMenuItem) {
        openMainWindow()
    }

    @objc private func quitDevEnv(_: NSMenuItem) {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - 检查更新

    @objc private func checkForUpdatesMenu(_: NSMenuItem) {
        checkForUpdates(userInitiated: true)
    }

    /// 检查更新。用户主动触发时总会呈现窗口；启动时的自动检查只在发现新版本且未被跳过时呈现。
    func checkForUpdates(userInitiated: Bool) {
        Task { @MainActor in
            await updateController.check()
            if userInitiated || (updateController.hasAvailableUpdate && !updateController.isCurrentUpdateSkipped) {
                updateWindowController.show()
            }
        }
    }

    /// 启动后静默检查一次；发现新版本时弹出更新窗口。
    /// 若以 `--background` 静默后台拉起，跳过自动更新弹窗，避免抢占焦点。
    func autoCheckForUpdatesOnLaunch() async {
        guard !launchedInBackground else {
            suppressedAutoUpdateOnLaunch = true
            return
        }
        let shouldPresent = await updateController.autoCheckOnLaunch()
        if shouldPresent {
            updateWindowController.show()
        }
    }

    private func postStatusBarAction(
        _ action: DevEnvStatusBarAction,
        userInfo: [AnyHashable: Any]? = nil
    ) {
        DispatchQueue.main.async {
            var info = userInfo ?? [:]
            info["action"] = action.rawValue
            NotificationCenter.default.post(name: .devEnvStatusBarAction, object: nil, userInfo: info)
        }
    }
}

@main
struct DevEnvApp: App {
    static let mainWindowID = "main"

    @NSApplicationDelegateAdaptor(DevEnvAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("DevEnv", id: Self.mainWindowID) {
            DevEnvMainWindowContent(appDelegate: appDelegate)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    appDelegate.checkForUpdates(userInitiated: true)
                }
            }
            CommandGroup(after: .textEditing) {
                Button("搜索…") {
                    NotificationCenter.default.post(name: .devEnvFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
                Button("查找下一个") {
                    NotificationCenter.default.post(name: .devEnvSearchNext, object: nil)
                }
                .keyboardShortcut("g", modifiers: .command)
                Button("查找上一个") {
                    NotificationCenter.default.post(name: .devEnvSearchPrevious, object: nil)
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("快速定位终端…") {
                    NotificationCenter.default.post(name: .devEnvFocusSidebarSearch, object: nil)
                }
                .keyboardShortcut("p", modifiers: .command)
                Divider()
                Button("放大终端字体") {
                    NotificationCenter.default.post(name: .devEnvTerminalFontZoomIn, object: nil)
                }
                .keyboardShortcut("+", modifiers: .command)
                Button("缩小终端字体") {
                    NotificationCenter.default.post(name: .devEnvTerminalFontZoomOut, object: nil)
                }
                .keyboardShortcut("-", modifiers: .command)
                Button("重置终端字体") {
                    NotificationCenter.default.post(name: .devEnvTerminalFontZoomReset, object: nil)
                }
                .keyboardShortcut("0", modifiers: .command)
                Button("清空当前终端") {
                    NotificationCenter.default.post(name: .devEnvClearTerminal, object: nil)
                }
                .keyboardShortcut("k", modifiers: .command)
                Button("滚至终端底部") {
                    NotificationCenter.default.post(name: .devEnvScrollTerminalToBottom, object: nil)
                }
                Divider()
                Button("刷新") {
                    NotificationCenter.default.post(name: .devEnvRefresh, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
                Button("切换侧边栏") {
                    NotificationCenter.default.post(name: .devEnvToggleSidebar, object: nil)
                }
                .keyboardShortcut("\\", modifiers: .command)
                Button("切换配置详情抽屉") {
                    NotificationCenter.default.post(name: .devEnvToggleInspector, object: nil)
                }
                .keyboardShortcut("i", modifiers: .command)
                Divider()
                ForEach(1 ... 9, id: \.self) { index in
                    Button("切换到第 \(index) 个活跃终端") {
                        NotificationCenter.default.post(
                            name: .devEnvSwitchActiveSession,
                            object: nil,
                            userInfo: ["index": index - 1]
                        )
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                }
            }
        }
    }
}

private struct DevEnvMainWindowContent: View {
    @Environment(\.openWindow) private var openWindow
    let appDelegate: DevEnvAppDelegate

    var body: some View {
        ContentView(
            projectsModel: appDelegate.projectsModel,
            runCoordinator: appDelegate.runCoordinator,
            localControlController: appDelegate.localControlController,
            skillController: appDelegate.skillController
        )
            .onAppear {
                appDelegate.connectMainWindow { [openWindow] in
                    openWindow(id: DevEnvApp.mainWindowID)
                }
            }
            .onDisappear {
                appDelegate.disconnectMainWindow()
            }
            .task {
                await appDelegate.autoCheckForUpdatesOnLaunch()
            }
    }
}
