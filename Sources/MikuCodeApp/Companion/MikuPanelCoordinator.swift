import AppKit
import CoreGraphics
import SwiftUI

@MainActor
final class MikuPanelCoordinator: NSObject, NSWindowDelegate {
    let panel: MikuPanel
    private(set) var workspaceWindow: WorkspaceWindow?

    private let sessionStore: WorkspaceSessionStore
    private let presentation: AppPresentationStore
    private let hitTestView: OverlayHitTestView
    private let ordersFront: Bool
    private var hostingView: NSHostingView<MikuRootView>!
    private var screenFrame: CGRect

    init(
        screenFrame: CGRect,
        terminalSession: TerminalSessionModel? = nil,
        terminalWorkspace: TerminalWorkspaceModel? = nil,
        ordersFront: Bool = true
    ) {
        self.screenFrame = screenFrame
        // nil in production: the store restores persisted threads (or starts
        // empty, showing the new-thread pane). Injected terminals are for tests.
        let initialTerminal = terminalSession
            ?? (terminalWorkspace?.focusedSession as? TerminalSessionModel)
        sessionStore = WorkspaceSessionStore(initialTerminal: initialTerminal)
        presentation = AppPresentationStore(terminalLifecycle: sessionStore)
        self.ordersFront = ordersFront
        panel = MikuPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hitTestView = OverlayHitTestView(
            frame: CGRect(origin: .zero, size: screenFrame.size)
        )
        super.init()

        configurePanelBase()
        installRootView()
        configurePanelIdle()
        if ordersFront {
            panel.orderFrontRegardless()
        }
    }

    func requestOpen() {
        guard presentation.requestOpen() else { return }
        refreshScreenFrameFromPanel()
        let window = ensureWorkspaceWindow()
        moveWorkspaceWindowToPanelDisplay(window)
        workspacePresentedAt = ProcessInfo.processInfo.systemUptime
        panel.orderOut(nil)
        guard ordersFront else { return }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The workspace window is created once and reused across opens; present it
    /// on the display the idle Miku currently occupies, not wherever it was
    /// created.
    private func moveWorkspaceWindowToPanelDisplay(_ window: WorkspaceWindow) {
        guard let targetScreen = panel.screen ?? NSScreen.main else { return }
        guard let frame = WorkspaceDisplayPlacement.frameForPresentation(
            windowScreenFrame: window.screen?.frame,
            targetScreenFrame: targetScreen.frame,
            targetVisibleFrame: targetScreen.visibleFrame,
            isFullScreen: window.styleMask.contains(.fullScreen)
        ) else { return }
        window.setFrame(frame, display: true)
    }

    /// Close requested by clicking the workspace Miku. The click that opened the
    /// workspace lands on the same screen region the Miku close target appears
    /// in, and stale/replayed events from that press can fire the close button
    /// right after presentation. Only honor closes backed by a fresh mouse event
    /// that genuinely happened inside the presented workspace window.
    private var workspacePresentedAt: TimeInterval = 0

    func requestCloseFromMikuTarget() {
        guard let event = NSApplication.shared.currentEvent,
              event.window === workspaceWindow,
              event.timestamp > workspacePresentedAt else { return }
        requestClose()
    }

    func completeOpening() {
        _ = presentation.finishOpening()
    }

    func requestClose() {
        guard presentation.requestClose() else { return }
        if let workspaceWindow, workspaceWindow.styleMask.contains(.fullScreen) {
            workspaceWindow.toggleFullScreen(nil)
        }
    }

    func completeClosing() {
        guard presentation.finishClosing() else { return }
        workspaceWindow?.orderOut(nil)
        configurePanelIdle(level: .floating)
        guard ordersFront else { return }
        panel.orderFrontRegardless()
    }

    func updateDisplayFrame(_ frame: CGRect) {
        screenFrame = frame
        panel.setFrame(frame, display: true)
        updateIdleInteractiveRegion()
    }

    func revealFromDock() {
        guard presentation.state == .idle else {
            if let workspaceWindow {
                if workspaceWindow.isMiniaturized {
                    workspaceWindow.deminiaturize(nil)
                }
                workspaceWindow.makeKeyAndOrderFront(nil)
            }
            return
        }
        panel.level = .floating
        guard ordersFront else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    func returnIdleToDesktop() {
        guard presentation.state == .idle else { return }
        panel.level = Self.desktopCompanionLevel
        panel.orderFrontRegardless()
    }

    func shutdown() {
        _ = presentation.requestClose()
        // Termination does not run the closing animation task, so stop the
        // threads directly: each terminal saves its snapshot, active agent
        // runs are cancelled, and the store persists the thread index.
        sessionStore.terminate()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestClose()
        return false
    }

    private func configurePanelBase() {
        panel.delegate = self
        panel.onCloseRequest = { [weak self] in self?.requestClose() }
        panel.onIdleEntryClick = { [weak self] point in
            self?.openIdleEntry(at: point)
        }
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.contentView = hitTestView
        hitTestView.autoresizingMask = [.width, .height]
        hitTestView.onBoundsChange = { [weak self] in
            self?.updateIdleInteractiveRegion()
        }
    }

    private func installRootView() {
        let root = MikuRootView(
            presentation: presentation,
            onOpen: { [weak self] in self?.requestOpen() }
        )
        let hostingView = NSHostingView(rootView: root)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hitTestView.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: hitTestView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: hitTestView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: hitTestView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: hitTestView.bottomAnchor)
        ])
        self.hostingView = hostingView
    }

    private func ensureWorkspaceWindow() -> WorkspaceWindow {
        if let workspaceWindow { return workspaceWindow }
        let contentFrame = (panel.screen ?? NSScreen.main)?.visibleFrame ?? screenFrame
        let window = WorkspaceWindow(contentRect: contentFrame)
        window.delegate = self
        window.onCloseRequest = { [weak self] in self?.requestClose() }
        let root = WorkspaceRootView(
            presentation: presentation,
            sessionStore: sessionStore,
            onOpeningComplete: { [weak self] in self?.completeOpening() },
            onClose: { [weak self] in self?.requestCloseFromMikuTarget() },
            onClosingComplete: { [weak self] in self?.completeClosing() }
        )
        window.contentView = NSHostingView(rootView: root)
        workspaceWindow = window
        return window
    }

    private func configurePanelIdle(level: NSWindow.Level? = nil) {
        panel.styleMask = [.borderless, .nonactivatingPanel]
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = level ?? Self.desktopCompanionLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.setFrame(screenFrame, display: true)
        updateIdleInteractiveRegion()
    }

    private func refreshScreenFrameFromPanel() {
        guard let frame = panel.screen?.frame ?? NSScreen.main?.frame else { return }
        updateDisplayFrame(frame)
    }

    private func updateIdleInteractiveRegion() {
        hitTestView.interactiveRegion = PresentationLayout
            .metrics(in: hitTestView.bounds.size)
            .idleEntryFrame
    }

    private func openIdleEntry(at windowPoint: NSPoint) {
        guard presentation.state == .idle else { return }
        let point = hitTestView.convert(windowPoint, from: nil)
        guard hitTestView.interactiveRegion.contains(point) else { return }
        requestOpen()
    }

    private static let desktopCompanionLevel = NSWindow.Level(
        rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
    )
}

final class MikuPanel: NSPanel {
    var onCloseRequest: (() -> Void)?
    var onIdleEntryClick: ((NSPoint) -> Void)?

    override var canBecomeKey: Bool {
        true
    }

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: style,
            backing: backingStoreType,
            defer: flag
        )
        isReleasedWhenClosed = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func performClose(_ sender: Any?) {
        onCloseRequest?()
    }

    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(event)
        guard event.type == .leftMouseUp else { return }
        onIdleEntryClick?(event.locationInWindow)
    }
}

enum PanelCloseKey {
    static func matches(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return event.type == .keyDown
            && modifiers == .command
            && event.charactersIgnoringModifiers?.lowercased() == "w"
    }
}

final class OverlayHitTestView: NSView {
    var idlePassthroughEnabled = true
    var interactiveRegion = CGRect.zero
    var onBoundsChange: (() -> Void)?

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        onBoundsChange?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let fallbackRegion = PresentationLayout.metrics(in: bounds.size).idleEntryFrame
        let activeRegion = interactiveRegion.isEmpty ? fallbackRegion : interactiveRegion
        // `point` arrives in the superview's (unflipped, bottom-left) space, but
        // interactiveRegion lives in this flipped view's space. Convert for the
        // containment check only — otherwise the region is vertically mirrored
        // and clicks on idle Miku pass straight through. super.hitTest still
        // needs the original, unconverted point.
        let localPoint = superview.map { convert(point, from: $0) } ?? point
        if idlePassthroughEnabled, !activeRegion.contains(localPoint) {
            return nil
        }
        return super.hitTest(point)
    }
}
