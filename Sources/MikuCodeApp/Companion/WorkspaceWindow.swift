import AppKit
import SwiftUI

/// The presented coding-agent workspace is a standard macOS window: native
/// traffic lights anchored at the bubble's top-left, native drag, resize, and
/// full screen. Only the background is transparent — outside the bubble and
/// behind the Miku rail the desktop shows through.
final class WorkspaceWindow: NSWindow {
    /// Matches AgentWorkspaceLayout.headerHeight so the traffic lights center
    /// vertically inside the bubble header.
    static let titlebarHeight: CGFloat = 52

    var onCloseRequest: (() -> Void)?
    var onNewTab: (() -> Void)?
    var onSplitRight: (() -> Void)?
    var onSplitBottom: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        title = "MikuCode"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        minSize = CGSize(width: 900, height: 600)
        collectionBehavior = [.fullScreenPrimary]
        installTallTitlebar()
    }

    /// An empty full-height titlebar accessory grows the hidden titlebar to the
    /// bubble-header height, which makes AppKit center the standard close,
    /// minimize, and zoom buttons vertically inside the bubble header.
    private func installTallTitlebar() {
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = NSView(
            frame: CGRect(x: 0, y: 0, width: 0, height: Self.titlebarHeight)
        )
        accessory.layoutAttribute = .right
        addTitlebarAccessoryViewController(accessory)
    }

    override func performClose(_ sender: Any?) {
        onCloseRequest?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let action = TerminalWorkspaceShortcut.action(for: event) {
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

@MainActor
struct WorkspaceRootView: View {
    @ObservedObject var presentation: AppPresentationStore
    @ObservedObject var sessionStore: WorkspaceSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isActiveMikuHovering = false

    let onOpeningComplete: () -> Void
    let onClose: () -> Void
    let onClosingComplete: () -> Void
    var terminalRendererPolicy: TerminalRendererPolicy = .automatic

    var body: some View {
        GeometryReader { geometry in
            let metrics = PresentationLayout.workspaceMetrics(in: geometry.size)
            ZStack(alignment: .topLeading) {
                if presentation.state != .idle {
                    activeSurface(metrics: metrics)
                        .opacity(presentation.state == .closing ? 0 : 1)
                        .scaleEffect(
                            presentation.state == .closing ? 0.985 : 1,
                            anchor: .bottomTrailing
                        )
                        .transition(
                            reduceMotion
                                ? .identity
                                : .opacity.combined(
                                    with: .scale(scale: 0.965, anchor: .bottomTrailing)
                                )
                        )
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(stateAnimation, value: presentation.state)
        }
        .background(Color.clear)
        // The bubble owns the full window, including the (hidden) titlebar area,
        // so the native traffic lights sit on the bubble rather than above it.
        .ignoresSafeArea()
        .task(id: presentation.state) {
            await finishTransientState(presentation.state)
        }
    }

    private func activeSurface(metrics: PresentationLayoutMetrics) -> some View {
        let selected = sessionStore.selected
        return ZStack(alignment: .topLeading) {
            AgentWorkspaceView(
                sessionStore: sessionStore,
                terminalSession: selected.terminal,
                workspace: selected.agent,
                terminalFocusRequestID: presentation.focusRequestID,
                onTerminalFocus: presentation.requestTerminalFocus,
                rendererPolicy: terminalRendererPolicy
            )
            .id(selected.id)
            .frame(width: metrics.terminalFrame.width, height: metrics.terminalFrame.height)
            .position(x: metrics.terminalFrame.midX, y: metrics.terminalFrame.midY)
            Button(action: onClose) {
                ActiveMikuCloseTarget(isHovering: isActiveMikuHovering)
            }
            .buttonStyle(.plain)
                .frame(width: metrics.mikuFrame.width, height: metrics.mikuFrame.height)
                .position(x: metrics.mikuFrame.midX, y: metrics.mikuFrame.midY)
                .onHover { hovering in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: MikuVisualTokens.pressDuration)) {
                        isActiveMikuHovering = hovering
                    }
                }
                .accessibilityLabel("Return Miku to desktop")
                .accessibilityHint("Click the focused Miku to close the terminal")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MikuCode terminal")
    }

    private var stateAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return presentation.state == .closing
            ? .easeIn(duration: MikuVisualTokens.closingDuration)
            : .easeOut(duration: MikuVisualTokens.openingDuration)
    }

    private func finishTransientState(_ state: PresentationState) async {
        switch state {
        case .opening:
            if !reduceMotion {
                try? await Task.sleep(for: .seconds(MikuVisualTokens.openingDuration))
            }
            guard !Task.isCancelled else { return }
            onOpeningComplete()
        case .closing:
            if !reduceMotion {
                try? await Task.sleep(for: .seconds(MikuVisualTokens.closingDuration))
            }
            guard !Task.isCancelled else { return }
            onClosingComplete()
        case .idle, .terminal:
            break
        }
    }
}
