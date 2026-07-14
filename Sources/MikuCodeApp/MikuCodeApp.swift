import SwiftUI
enum AppMode: String, CaseIterable, Sendable {
    case idle
    case focusing
    case terminalOpen
    case resetting
    var next: AppMode {
        switch self {
        case .idle: .focusing
        case .focusing: .terminalOpen
        case .terminalOpen: .resetting
        case .resetting: .idle
        }
    }
    func canTransition(to destination: AppMode) -> Bool {
        destination == next
    }
    var canOpenPreview: Bool { self == .idle }
}
@main
struct MikuCodeApp: App {
    var body: some Scene {
        Window("MikuCode", id: "main") {
            StageView()
        }
        .defaultSize(width: 760, height: 500)
    }
}
private struct StageView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mode = AppMode.idle
    private var avatarSize: CGFloat {
        switch mode {
        case .idle, .resetting: 116
        case .focusing: 152
        case .terminalOpen: 196
        }
    }
    var body: some View {
        ZStack {
            desktopBackground
            VStack(spacing: 0) {
                titleBar
                Spacer(minLength: 24)
                HStack(spacing: 24) {
                    if mode == .terminalOpen {
                        TerminalPanel()
                            .frame(minWidth: 272, idealWidth: 340, maxWidth: 390)
                            .layoutPriority(1)
                            .transition(
                                .move(edge: .leading)
                                    .combined(with: .opacity)
                            )
                    } else {
                        Spacer(minLength: 0)
                    }
                    Button(action: beginFocus) {
                        PendingAvatar(size: avatarSize, isActive: mode != .idle)
                    }
                    .buttonStyle(.plain)
                    .disabled(!mode.canOpenPreview)
                    .frame(minWidth: avatarSize)
                    .accessibilityLabel("Asset-pending avatar")
                    .accessibilityHint(mode.canOpenPreview ? "Opens the visual terminal preview" : "")
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 32)
                Spacer(minLength: 24)
                controls
            }
            .padding(.bottom, 30)
        }
        .frame(minWidth: 620, minHeight: 420)
    }
    private var desktopBackground: some View {
        ZStack {
            Color(red: 0.045, green: 0.055, blue: 0.075)
            LinearGradient(
                colors: [
                    Color.white.opacity(0.045),
                    Color.clear,
                    Color(red: 0.10, green: 0.15, blue: 0.18).opacity(0.34)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color.cyan.opacity(0.055))
                .frame(width: 340, height: 340)
                .blur(radius: 18)
                .offset(x: 280, y: 120)
        }
        .ignoresSafeArea()
    }
    private var titleBar: some View {
        HStack(spacing: 8) {
            ForEach([Color.red, .yellow, .green], id: \.self) { color in
                Circle()
                    .fill(color.opacity(0.72))
                    .frame(width: 9, height: 9)
            }
            Text("MIKU CODE / INTERACTION PREVIEW")
                .font(.system(.caption, design: .monospaced, weight: .semibold))
                .foregroundStyle(.white.opacity(0.58))
                .padding(.leading, 6)
            Spacer()
            Text(modeLabel)
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white.opacity(0.07), in: Capsule())
        }
        .padding(.horizontal, 20)
        .frame(height: 42)
        .background(.black.opacity(0.22))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.white.opacity(0.07))
                .frame(height: 1)
        }
    }
    @ViewBuilder
    private var controls: some View {
        switch mode {
        case .idle, .focusing:
            Button(action: beginFocus) {
                Label(
                    mode == .idle ? "Open Miku Code" : "Focusing…",
                    systemImage: "rectangle.and.hand.point.up.left"
                )
                .frame(minWidth: 150)
            }
            .buttonStyle(StageButtonStyle(isPrimary: true))
            .disabled(!mode.canOpenPreview)
            .keyboardShortcut(.defaultAction)
        case .terminalOpen:
            Button(action: reset) {
                Label("Replay", systemImage: "arrow.counterclockwise")
                    .frame(minWidth: 150)
            }
            .buttonStyle(StageButtonStyle(isPrimary: false))
            .keyboardShortcut(.defaultAction)
        case .resetting:
            Text("RESETTING")
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .foregroundStyle(.white.opacity(0.52))
                .frame(height: 34)
        }
    }
    private var modeLabel: String {
        switch mode {
        case .idle: "IDLE"
        case .focusing: "FOCUSING"
        case .terminalOpen: "TERMINAL OPEN"
        case .resetting: "RESETTING"
        }
    }
    private func beginFocus() {
        guard mode.canOpenPreview else { return }
        if reduceMotion {
            transition(to: .focusing)
            transition(to: .terminalOpen)
            return
        }
        withAnimation(.easeInOut(duration: 0.42)) {
            transition(to: .focusing)
        } completion: {
            guard mode == .focusing else { return }
            withAnimation(.spring(duration: 0.52, bounce: 0.16)) {
                transition(to: .terminalOpen)
            }
        }
    }
    private func reset() {
        guard mode == .terminalOpen else { return }
        if reduceMotion {
            transition(to: .resetting)
            transition(to: .idle)
            return
        }
        withAnimation(.easeInOut(duration: 0.32)) {
            transition(to: .resetting)
        } completion: {
            guard mode == .resetting else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                transition(to: .idle)
            }
        }
    }
    private func transition(to destination: AppMode) {
        guard mode.canTransition(to: destination) else { return }
        mode = destination
    }
}
private struct PendingAvatar: View {
    let size: CGFloat
    let isActive: Bool
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.16), .white.opacity(0.07)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                Circle()
                    .stroke(
                        .white.opacity(isActive ? 0.42 : 0.22),
                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])
                    )
                VStack(spacing: size * 0.055) {
                    Circle()
                        .fill(.white.opacity(0.68))
                        .frame(width: size * 0.25, height: size * 0.25)
                    Capsule()
                        .fill(.white.opacity(0.48))
                        .frame(width: size * 0.45, height: size * 0.24)
                }
            }
            .frame(width: size, height: size)
            .shadow(color: .cyan.opacity(isActive ? 0.16 : 0), radius: 22)
            Text("ASSET PENDING")
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .tracking(1.2)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(.white.opacity(0.48))
        }
        .frame(width: size)
    }
}
struct SpeechBubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let tailWidth: CGFloat = 18
        let radius = min(18, rect.height / 2)
        let bubbleMaxX = rect.maxX - tailWidth
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addLine(to: CGPoint(x: bubbleMaxX - radius, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: bubbleMaxX, y: rect.minY + radius), control: CGPoint(x: bubbleMaxX, y: rect.minY))
        path.addLine(to: CGPoint(x: bubbleMaxX, y: rect.midY - 12))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: bubbleMaxX, y: rect.midY + 12))
        path.addLine(to: CGPoint(x: bubbleMaxX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: bubbleMaxX - radius, y: rect.maxY), control: CGPoint(x: bubbleMaxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
private struct StageButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let isPrimary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.callout, weight: .semibold))
            .foregroundStyle(.white.opacity(configuration.isPressed ? 0.68 : 0.9))
            .padding(.horizontal, 18)
            .frame(height: 36)
            .background(
                isPrimary ? Color.cyan.opacity(0.2) : Color.white.opacity(0.08),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(
                        isPrimary ? Color.cyan.opacity(0.42) : Color.white.opacity(0.16),
                        lineWidth: 1
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(isEnabled ? 1 : 0.62)
    }
}
