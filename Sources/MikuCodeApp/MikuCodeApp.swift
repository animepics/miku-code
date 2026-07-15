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
    private var coordinator: MikuPanelCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator = MikuPanelCoordinator(screenFrame: currentDisplayFrame())
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        coordinator?.updateDisplayFrame(currentDisplayFrame())
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.shutdown()
    }

    private func currentDisplayFrame() -> CGRect {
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let onOpen: () -> Void
    let onOpeningComplete: () -> Void
    let onClose: () -> Void
    let onClosingComplete: () -> Void
    var terminalRendererPolicy: TerminalRendererPolicy = .automatic

    var body: some View {
        GeometryReader { geometry in
            let metrics = PresentationLayout.metrics(in: geometry.size)
            ZStack(alignment: .topLeading) {
                if presentation.state == .idle {
                    idleEntry(frame: metrics.idleEntryFrame)
                        .transition(reduceMotion ? .identity : .opacity)
                } else {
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
        .task(id: presentation.state) {
            await finishTransientState(presentation.state)
        }
    }

    private func idleEntry(frame: CGRect) -> some View {
        MikuEntryButton(action: onOpen)
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }

    private func activeSurface(metrics: PresentationLayoutMetrics) -> some View {
        ZStack(alignment: .topLeading) {
            MikuVisualTokens.activeVeil
                .accessibilityHidden(true)
            TerminalPanel(
                session: terminalSession,
                focusRequestID: presentation.focusRequestID,
                onClose: onClose,
                rendererPolicy: terminalRendererPolicy
            )
            .frame(
                width: metrics.terminalFrame.width,
                height: metrics.terminalFrame.height
            )
            .position(
                x: metrics.terminalFrame.midX,
                y: metrics.terminalFrame.midY
            )
            Button(action: onClose) {
                MikuCompanion(scale: .active)
            }
            .buttonStyle(.plain)
                .frame(width: metrics.mikuFrame.width, height: metrics.mikuFrame.height)
                .position(x: metrics.mikuFrame.midX, y: metrics.mikuFrame.midY)
                .accessibilityLabel("Close terminal")
                .accessibilityHint("Return MikuCode to the desktop")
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
