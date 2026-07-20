import AppKit
import CoreGraphics
import SwiftUI

@MainActor
final class MikuPanelCoordinator: NSObject, NSWindowDelegate {
    let panel: MikuPanel

    private let terminalSession: TerminalSessionModel
    private let agentWorkspace = AgentWorkspaceModel()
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
        self.terminalSession = terminalSession
            ?? (terminalWorkspace?.focusedSession as? TerminalSessionModel)
            ?? TerminalSessionModel()
        presentation = AppPresentationStore(terminalLifecycle: self.terminalSession)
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
        configurePanel(for: .idle)
        if ordersFront {
            panel.orderFrontRegardless()
        }
    }

    func requestOpen() {
        guard presentation.requestOpen() else { return }
        refreshScreenFrameFromPanel()
        configurePanel(for: .opening)
        guard ordersFront else { return }
        NSApplication.shared.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func completeOpening() {
        guard presentation.finishOpening() else { return }
        configurePanel(for: .terminal)
        guard ordersFront else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    func requestClose() {
        guard presentation.requestClose() else { return }
        configurePanel(for: .closing)
    }

    func completeClosing() {
        guard presentation.finishClosing() else { return }
        configurePanel(for: .idle, idleLevel: .floating)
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
            panel.makeKeyAndOrderFront(nil)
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
            terminalSession: terminalSession,
            agentWorkspace: agentWorkspace,
            onOpen: { [weak self] in self?.requestOpen() },
            onOpeningComplete: { [weak self] in self?.completeOpening() },
            onClose: { [weak self] in self?.requestClose() },
            onClosingComplete: { [weak self] in self?.completeClosing() }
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

    private func configurePanel(
        for state: PresentationState,
        idleLevel: NSWindow.Level? = nil
    ) {
        panel.isTerminalPresented = state != .idle
        hitTestView.idlePassthroughEnabled = state == .idle

        if state == .idle {
            panel.styleMask = [.borderless, .nonactivatingPanel]
            panel.becomesKeyOnlyIfNeeded = true
            panel.level = idleLevel ?? Self.desktopCompanionLevel
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        } else {
            panel.styleMask = [.borderless]
            // The workspace must behave like a regular app window: a borderless
            // panel with becomesKeyOnlyIfNeeded never becomes key from clicks, so
            // once another app is active every click, focus change, and cursor
            // update in the workspace is dead.
            panel.becomesKeyOnlyIfNeeded = false
            panel.level = .normal
            panel.collectionBehavior = [.moveToActiveSpace]
        }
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
    var isTerminalPresented = false
    var onCloseRequest: (() -> Void)?
    var onIdleEntryClick: ((NSPoint) -> Void)?
    var onSplitRight: (() -> Void)?
    var onSplitBottom: (() -> Void)?
    var onNewTab: (() -> Void)?

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        isTerminalPresented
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
        // A borderless panel does not activate its app on click. When another
        // app is frontmost, re-activate on the first click into the presented
        // workspace so buttons, focus, and cursor tracking come back to life.
        if isTerminalPresented, event.type == .leftMouseDown, !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
            makeKeyAndOrderFront(nil)
        }
        super.sendEvent(event)
        guard event.type == .leftMouseUp, !isTerminalPresented else { return }
        onIdleEntryClick?(event.locationInWindow)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isTerminalPresented, let action = TerminalWorkspaceShortcut.action(for: event) {
            switch action {
            case .newTab:
                guard let onNewTab else { return super.performKeyEquivalent(with: event) }
                onNewTab()
            case .splitRight:
                guard let onSplitRight else { return super.performKeyEquivalent(with: event) }
                onSplitRight()
            case .splitBottom:
                guard let onSplitBottom else { return super.performKeyEquivalent(with: event) }
                onSplitBottom()
            }
            return true
        }
        if PanelCloseKey.matches(event) {
            onCloseRequest?()
            return true
        }
        return super.performKeyEquivalent(with: event)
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
