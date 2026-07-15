import AppKit
import SwiftUI

@MainActor
struct MikuEntryButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var hasPushedPointer = false
    let action: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            Button(action: openTerminal) {
                MikuCompanion(scale: .idle, looksAtUser: isHovering)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityLabel("Open MikuCode terminal")

            if isHovering {
                Button(action: openTerminal) {
                    Image(systemName: "terminal")
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .foregroundStyle(MikuVisualTokens.terminalText)
                        .frame(width: 58, height: 42)
                        .background(MiniTerminalBubbleShape().fill(MikuVisualTokens.bubbleTop))
                        .overlay {
                            MiniTerminalBubbleShape().stroke(
                                MikuVisualTokens.mikuTeal.opacity(0.95),
                                lineWidth: 1.5
                            )
                        }
                }
                .buttonStyle(.plain)
                .offset(y: 2)
                .transition(
                    reduceMotion
                        ? .identity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
                .accessibilityLabel("Open terminal")
            }
        }
        .padding(MikuVisualTokens.space2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { hovering in
            updatePointer(hovering: hovering)
            guard !reduceMotion else {
                isHovering = hovering
                return
            }
            withAnimation(.easeOut(duration: MikuVisualTokens.pressDuration)) {
                isHovering = hovering
            }
        }
        .onDisappear { updatePointer(hovering: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Miku companion")
        .accessibilityHint("Click Miku to open the terminal")
    }

    func openTerminal() {
        action()
    }

    private func updatePointer(hovering: Bool) {
        if hovering, !hasPushedPointer {
            NSCursor.pointingHand.push()
            hasPushedPointer = true
        } else if !hovering, hasPushedPointer {
            NSCursor.pop()
            hasPushedPointer = false
        }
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
    @State private var isBreathing = false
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
            if scale == .idle {
                artwork(looksAtUser ? MikuArtwork.hover : MikuArtwork.idle)
            } else {
                artwork(MikuArtwork.focus)
            }
        }
    }

    private func artwork(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .scaleEffect(scale == .idle ? 1.16 : 1, anchor: .bottom)
            .scaleEffect(scale == .idle && isBreathing ? 1.006 : 1, anchor: .bottom)
            .scaleEffect(looksAtUser ? 1.035 : 1, anchor: .bottom)
            .saturation(scale == .idle ? 0.98 : 1)
            .brightness(looksAtUser ? 0.025 : 0)
            .offset(y: floatingOffset)
            .rotationEffect(.degrees(scale == .idle && isBreathing ? 0.3 : -0.3))
            .shadow(
                color: MikuVisualTokens.mikuTeal.opacity(scale == .idle ? 0.14 : 0.10),
                radius: scale == .idle ? 12 : 18
            )
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.18),
                value: looksAtUser
            )
            .onAppear { updateMotion() }
            .onChange(of: reduceMotion) { _, _ in updateMotion() }
    }

    private var floatingOffset: CGFloat {
        guard scale == .idle, !reduceMotion else { return 0 }
        return isFloating ? -2 : 1
    }

    private func updateMotion() {
        guard scale == .idle, !reduceMotion else {
            isFloating = false
            isBreathing = false
            return
        }
        withAnimation(.easeInOut(duration: MikuVisualTokens.idleFloatDuration).repeatForever(autoreverses: true)) {
            isFloating = true
        }
        withAnimation(.easeInOut(duration: MikuVisualTokens.idleBreathingDuration).repeatForever(autoreverses: true)) {
            isBreathing = true
        }
    }
}

@MainActor
enum MikuArtwork {
    static let appIcon = image(named: "MikuCodeIcon")
    static let idle = image(named: "MikuIdle")
    static let hover = image(named: "MikuHover")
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
        let tailHeight: CGFloat = 8
        let bubbleRect = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: rect.width,
            height: max(1, rect.height - tailHeight)
        )
        let radius: CGFloat = min(14, bubbleRect.height / 2)
        var path = Path(roundedRect: bubbleRect, cornerRadius: radius)
        path.move(to: CGPoint(x: rect.midX - 8, y: bubbleRect.maxY - 1))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX + 8, y: bubbleRect.maxY - 1))
        path.closeSubpath()
        return path
    }
}
