import AppKit
import SwiftUI

@main
@MainActor
enum MikuCodeApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = MikuApplicationDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
final class MikuApplicationDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: MikuPanelCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = currentDisplayFrame()
        coordinator = MikuPanelCoordinator(screenFrame: frame)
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
        let screens = NSScreen.screens
        return DisplayFrameSelector.frame(
            containing: NSEvent.mouseLocation,
            in: screens.map(\.frame)
        ) ?? NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1_280, height: 800)
    }
}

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
            MikuCompanion(scale: .active)
                .frame(width: metrics.mikuFrame.width, height: metrics.mikuFrame.height)
                .position(x: metrics.mikuFrame.midX, y: metrics.mikuFrame.midY)
                .accessibilityHidden(true)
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

private struct MikuEntryButton: View {
    @State private var isHovering = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: MikuVisualTokens.space2) {
            if isHovering {
                Button(action: action) {
                    HStack(spacing: MikuVisualTokens.space1) {
                        Image(systemName: "terminal.fill")
                        Text("Terminal")
                    }
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(MikuVisualTokens.terminalText)
                    .padding(.horizontal, MikuVisualTokens.space3)
                    .frame(height: 34)
                    .background(MiniTerminalBubbleShape().fill(MikuVisualTokens.bubbleTop))
                    .overlay {
                        MiniTerminalBubbleShape().stroke(MikuVisualTokens.bubbleRim, lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityLabel("Open terminal")
            }
            MikuCompanion(scale: .idle, looksAtUser: isHovering)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(MikuVisualTokens.space2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: MikuVisualTokens.pressDuration)) {
                isHovering = hovering
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Miku companion")
        .accessibilityHint("Hover to reveal the terminal control")
    }
}

struct MikuCompanion: View {
    enum Scale {
        case idle
        case active
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFloating = false
    let scale: Scale
    let looksAtUser: Bool

    init(scale: Scale, looksAtUser: Bool = false) {
        self.scale = scale
        self.looksAtUser = looksAtUser
    }

    var body: some View {
        GeometryReader { geometry in
            Image(nsImage: MikuArtwork.image)
                .resizable()
                .scaledToFit()
                .clipShape(Circle())
                .overlay {
                    Circle()
                        .stroke(
                            MikuVisualTokens.mikuTeal.opacity(looksAtUser ? 0.92 : 0.36),
                            lineWidth: looksAtUser ? 2 : 1
                        )
                }
                .scaleEffect(looksAtUser ? 1.06 : 1)
                .saturation(looksAtUser ? 1.2 : 0.86)
                .brightness(looksAtUser ? 0.04 : 0)
                .offset(y: floatingOffset)
                .shadow(
                    color: MikuVisualTokens.mikuTeal.opacity(scale == .idle ? 0.28 : 0.18),
                    radius: scale == .idle ? 16 : 24
                )
        }
        .onAppear { updateFloatingMotion() }
        .onChange(of: reduceMotion) { _, _ in updateFloatingMotion() }
    }

    private var floatingOffset: CGFloat {
        guard scale == .idle, !reduceMotion else { return 0 }
        return isFloating ? -4 : 2
    }

    private func character(in size: CGSize) -> some View {
        let width = size.width
        let height = size.height
        let headSize = min(width * 0.44, height * 0.22)
        let bodyWidth = min(width * 0.30, height * 0.17)
        let hairWidth = min(width * 0.28, height * 0.16)

        return ZStack {
            twinTail(width: hairWidth, height: height * 0.58)
                .rotationEffect(.degrees(-8))
                .position(x: width * 0.20, y: height * 0.48)
            twinTail(width: hairWidth, height: height * 0.58)
                .rotationEffect(.degrees(8))
                .position(x: width * 0.80, y: height * 0.48)
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [MikuVisualTokens.mikuNeutral, Color.white.opacity(0.44)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: bodyWidth, height: height * 0.43)
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(MikuVisualTokens.mikuTealDeep)
                        .frame(width: bodyWidth * 0.48, height: height * 0.18)
                        .offset(y: height * 0.10)
                }
                .position(x: width * 0.52, y: height * 0.70)
            Circle()
                .fill(
                    LinearGradient(
                        colors: [MikuVisualTokens.mikuNeutral, Color.white.opacity(0.62)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: headSize, height: headSize)
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(MikuVisualTokens.mikuTeal)
                        .frame(width: headSize * 0.96, height: headSize * 0.48)
                        .offset(y: -headSize * 0.08)
                }
                .overlay {
                    HStack(spacing: headSize * (looksAtUser ? 0.14 : 0.18)) {
                        Circle().fill(MikuVisualTokens.mikuTealDeep)
                        Circle().fill(MikuVisualTokens.mikuTealDeep)
                    }
                    .frame(
                        width: headSize * (looksAtUser ? 0.42 : 0.36),
                        height: headSize * (looksAtUser ? 0.10 : 0.055)
                    )
                    .offset(y: headSize * (looksAtUser ? 0.02 : 0.08))
                }
                .position(x: width * 0.52, y: height * 0.30)
            HStack(spacing: headSize * 0.78) {
                RoundedRectangle(cornerRadius: MikuVisualTokens.space1)
                    .fill(MikuVisualTokens.mikuTealDeep)
                RoundedRectangle(cornerRadius: MikuVisualTokens.space1)
                    .fill(MikuVisualTokens.mikuTealDeep)
            }
            .frame(width: headSize * 1.38, height: headSize * 0.12)
            .position(x: width * 0.52, y: height * 0.27)
        }
        .frame(width: width, height: height)
    }

    private func twinTail(width: CGFloat, height: CGFloat) -> some View {
        Capsule()
            .fill(
                LinearGradient(
                    colors: [MikuVisualTokens.mikuTeal, MikuVisualTokens.mikuTealDeep],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: width, height: height)
            .overlay {
                Capsule()
                    .stroke(Color.white.opacity(0.16), lineWidth: 1)
            }
    }

    private func updateFloatingMotion() {
        guard scale == .idle, !reduceMotion else {
            isFloating = false
            return
        }
        withAnimation(
            .easeInOut(duration: MikuVisualTokens.idleFloatDuration)
                .repeatForever(autoreverses: true)
        ) {
            isFloating = true
        }
    }
}

private enum MikuArtwork {
    static let image: NSImage = {
        guard let url = Bundle.module.url(forResource: "MikuCodeIcon", withExtension: "png"),
              let image = NSImage(contentsOf: url)
        else {
            return NSImage(size: NSSize(width: 1, height: 1))
        }
        return image
    }()
}

private struct MiniTerminalBubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 14
        var path = Path(roundedRect: rect, cornerRadius: radius)
        path.move(to: CGPoint(x: rect.midX - 7, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY + 7))
        path.addLine(to: CGPoint(x: rect.midX + 7, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
