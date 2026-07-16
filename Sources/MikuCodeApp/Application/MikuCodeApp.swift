import AppKit
import SwiftUI

@main
@MainActor
enum MikuCodeApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = MikuApplicationDelegate()
        application.delegate = delegate
        application.applicationIconImage = MikuArtwork.appIcon
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
final class MikuApplicationDelegate: NSObject, NSApplicationDelegate {
    private let displayFrameProvider: @MainActor () -> CGRect
    private let coordinatorFactory: @MainActor (CGRect) -> MikuPanelCoordinator
    private(set) var coordinator: MikuPanelCoordinator?

    init(
        displayFrameProvider: @escaping @MainActor () -> CGRect = MikuApplicationDelegate.currentDisplayFrame,
        coordinatorFactory: @escaping @MainActor (CGRect) -> MikuPanelCoordinator = {
            MikuPanelCoordinator(screenFrame: $0)
        }
    ) {
        self.displayFrameProvider = displayFrameProvider
        self.coordinatorFactory = coordinatorFactory
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator = coordinatorFactory(displayFrameProvider())
        coordinator?.revealFromDock()
        DispatchQueue.main.async {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        coordinator?.updateDisplayFrame(displayFrameProvider())
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        coordinator?.revealFromDock()
    }

    func applicationDidResignActive(_ notification: Notification) {
        coordinator?.returnIdleToDesktop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.shutdown()
    }

    private static func currentDisplayFrame() -> CGRect {
        DisplayFrameSelector.frame(
            containing: NSEvent.mouseLocation,
            in: NSScreen.screens.map(\.frame)
        ) ?? NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1_280, height: 800)
    }
}

@MainActor
struct MikuRootView: View {
    @ObservedObject var presentation: AppPresentationStore
    @ObservedObject var terminalSession: TerminalSessionModel
    let workspace: TerminalWorkspaceModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var resizedTerminalFrame: CGRect?
    @State private var resizeOrigin: CGRect?
    @State private var isActiveMikuHovering = false

    let onOpen: () -> Void
    let onOpeningComplete: () -> Void
    let onClose: () -> Void
    let onClosingComplete: () -> Void
    var terminalFrameOverride: CGRect? = nil
    var terminalRendererPolicy: TerminalRendererPolicy = .automatic

    init(
        presentation: AppPresentationStore,
        terminalSession: TerminalSessionModel,
        workspace: TerminalWorkspaceModel? = nil,
        onOpen: @escaping () -> Void,
        onOpeningComplete: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onClosingComplete: @escaping () -> Void,
        terminalFrameOverride: CGRect? = nil,
        terminalRendererPolicy: TerminalRendererPolicy = .automatic
    ) {
        self.presentation = presentation
        self.terminalSession = terminalSession
        self.workspace = workspace
        self.onOpen = onOpen
        self.onOpeningComplete = onOpeningComplete
        self.onClose = onClose
        self.onClosingComplete = onClosingComplete
        self.terminalFrameOverride = terminalFrameOverride
        self.terminalRendererPolicy = terminalRendererPolicy
    }

    var body: some View {
        GeometryReader { geometry in
            let metrics = PresentationLayout.metrics(in: geometry.size)
            let terminalFrame = resizedTerminalFrame ?? terminalFrameOverride ?? metrics.terminalFrame
            ZStack(alignment: .topLeading) {
                if presentation.state == .idle {
                    idleEntry(frame: metrics.idleEntryFrame)
                        .transition(reduceMotion ? .identity : .opacity)
                } else {
                    activeSurface(
                        terminalFrame: terminalFrame,
                        displaySize: geometry.size
                    )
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
        .task(id: presentation.state) {
            await finishTransientState(presentation.state)
        }
    }

    private func idleEntry(frame: CGRect) -> some View {
        MikuEntryButton(action: onOpen)
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }

    private func activeSurface(terminalFrame: CGRect, displaySize: CGSize) -> some View {
        let mikuFrame = PresentationLayout.mikuFrame(for: terminalFrame, in: displaySize)
        return ZStack(alignment: .topLeading) {
            MikuVisualTokens.activeVeil
                .accessibilityHidden(true)
            Group {
                if let workspace {
                    TerminalWorkspaceView(
                        workspace: workspace,
                        focusRequestID: presentation.focusRequestID,
                        onFocus: presentation.requestTerminalFocus,
                        onClose: onClose,
                        onResize: { edge, translation in
                            resizeTerminal(edge: edge, translation: translation, displaySize: displaySize)
                        },
                        onResizeEnded: { resizeOrigin = nil },
                        rendererPolicy: terminalRendererPolicy
                    )
                } else {
                    TerminalPanel(
                        session: terminalSession,
                        focusRequestID: presentation.focusRequestID,
                        onFocus: presentation.requestTerminalFocus,
                        onClose: onClose,
                        onResize: { edge, translation in
                            resizeTerminal(edge: edge, translation: translation, displaySize: displaySize)
                        },
                        onResizeEnded: { resizeOrigin = nil },
                        rendererPolicy: terminalRendererPolicy
                    )
                }
            }
            .frame(
                width: terminalFrame.width,
                height: terminalFrame.height
            )
            .position(
                x: terminalFrame.midX,
                y: terminalFrame.midY
            )
            Button(action: onClose) {
                ActiveMikuCloseTarget(isHovering: isActiveMikuHovering)
            }
            .buttonStyle(.plain)
                .frame(width: mikuFrame.width, height: mikuFrame.height)
                .position(x: mikuFrame.midX, y: mikuFrame.midY)
                .contentShape(Rectangle())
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

    private func resizeTerminal(
        edge: TerminalBubbleResizeEdge,
        translation: CGSize,
        displaySize: CGSize
    ) {
        let origin = resizeOrigin ?? resizedTerminalFrame ?? PresentationLayout.metrics(in: displaySize).terminalFrame
        if resizeOrigin == nil {
            resizeOrigin = origin
        }
        resizedTerminalFrame = TerminalBubbleLayout.resized(
            origin,
            by: translation,
            edge: edge,
            within: TerminalBubbleLayout.resizeBounds(in: displaySize)
        )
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

struct ActiveMikuCloseTarget: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isHovering: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            MikuCompanion(scale: .active)
            if isHovering {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(MikuVisualTokens.terminalText)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(MikuVisualTokens.agentControl))
                    .overlay {
                        Circle().stroke(MikuVisualTokens.bubbleRim, lineWidth: 1)
                    }
                    .padding(MikuVisualTokens.space3)
                    .transition(
                        reduceMotion
                            ? .identity
                            : .opacity.combined(with: .scale(scale: 0.85))
                    )
                    .accessibilityHidden(true)
            }
        }
    }
}
