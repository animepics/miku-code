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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let onOpen: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let metrics = PresentationLayout.metrics(in: geometry.size)
            ZStack(alignment: .topLeading) {
                if presentation.state == .idle {
                    idleEntry(frame: metrics.idleEntryFrame)
                        .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(stateAnimation, value: presentation.state)
        }
        .background(Color.clear)
    }

    private func idleEntry(frame: CGRect) -> some View {
        MikuEntryButton(action: onOpen)
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }

    private var stateAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: MikuVisualTokens.openingDuration)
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
