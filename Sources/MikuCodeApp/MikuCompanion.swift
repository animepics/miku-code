import AppKit
import Combine
import SwiftUI

@MainActor
struct MikuEntryButton: View {
    @State private var isHovering = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: MikuVisualTokens.space2) {
            if isHovering {
                Button(action: openTerminal) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(MikuVisualTokens.terminalText)
                        .frame(width: 34, height: 34)
                        .background(MiniTerminalBubbleShape().fill(MikuVisualTokens.bubbleTop))
                        .overlay {
                            MiniTerminalBubbleShape().stroke(
                                MikuVisualTokens.bubbleRim,
                                lineWidth: 1
                            )
                        }
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityLabel("Open terminal")
            }

            Button(action: openTerminal) {
                MikuCompanion(scale: .idle, looksAtUser: isHovering)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityLabel("Open MikuCode terminal")
        }
        .padding(MikuVisualTokens.space2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { hovering in
            withAnimation(.easeOut(duration: MikuVisualTokens.pressDuration)) {
                isHovering = hovering
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Miku companion")
        .accessibilityHint("Click Miku to open the terminal")
    }

    func openTerminal() {
        action()
    }
}

@MainActor
struct MikuCompanion: View {
    enum Scale {
        case idle
        case active
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFloating = false
    @State private var isWalkingRight = false
    let scale: Scale
    let looksAtUser: Bool

    init(scale: Scale, looksAtUser: Bool = false) {
        self.scale = scale
        self.looksAtUser = looksAtUser
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if scale == .idle {
                Ellipse()
                    .fill(MikuVisualTokens.mikuTeal.opacity(0.20))
                    .frame(width: 108, height: 14)
                    .blur(radius: 7)
                    .offset(y: -14)
                    .accessibilityHidden(true)
            }
            Image(nsImage: currentArtwork)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .scaleEffect(scale == .idle ? 1.06 : 1)
                .scaleEffect(looksAtUser ? 1.035 : 1)
                .saturation(looksAtUser ? 1.08 : 0.98)
                .brightness(looksAtUser ? 0.025 : 0)
                .offset(x: walkingOffset, y: floatingOffset)
                .shadow(
                    color: MikuVisualTokens.mikuTeal.opacity(scale == .idle ? 0.14 : 0.10),
                    radius: scale == .idle ? 12 : 18
                )
                .animation(.easeInOut(duration: 0.22), value: looksAtUser)
                .animation(.easeInOut(duration: 0.22), value: isWalkingRight)
                .onAppear { updateMotion() }
                .onChange(of: reduceMotion) { _, _ in updateMotion() }
                .onReceive(
                    Timer.publish(
                        every: MikuVisualTokens.idleWalkDuration,
                        on: .main,
                        in: .common
                    ).autoconnect()
                ) { _ in
                    guard scale == .idle, !looksAtUser, !reduceMotion else { return }
                    withAnimation(.easeInOut(duration: MikuVisualTokens.idleTurnDuration)) {
                        isWalkingRight.toggle()
                    }
                }
        }
    }

    private var currentArtwork: NSImage {
        if looksAtUser || scale == .active {
            return MikuArtwork.focus
        }
        return isWalkingRight ? MikuArtwork.walkRight : MikuArtwork.walkLeft
    }

    private var walkingOffset: CGFloat {
        guard scale == .idle, !looksAtUser, !reduceMotion else { return 0 }
        return isWalkingRight ? 30 : -30
    }

    private var floatingOffset: CGFloat {
        guard scale == .idle, !reduceMotion else { return 0 }
        return isFloating ? -4 : 2
    }

    private func updateMotion() {
        guard scale == .idle, !reduceMotion else {
            isFloating = false
            isWalkingRight = false
            return
        }
        withAnimation(
            .easeInOut(duration: MikuVisualTokens.idleTurnDuration)
        ) {
            isWalkingRight = true
        }
        withAnimation(
            .easeInOut(duration: MikuVisualTokens.idleFloatDuration)
                .repeatForever(autoreverses: true)
        ) {
            isFloating = true
        }
    }
}

@MainActor
enum MikuArtwork {
    static let appIcon = image(named: "MikuCodeIcon")
    static let walkLeft = image(named: "MikuWalkLeft")
    static let walkRight = image(named: "MikuWalkRight")
    static let focus = image(named: "MikuFocus")

    private static func image(named name: String) -> NSImage {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url)
        else {
            return NSImage(size: NSSize(width: 1, height: 1))
        }
        return image
    }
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
