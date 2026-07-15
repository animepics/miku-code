import AppKit
import SwiftUI

@MainActor
struct MikuEntryButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    let action: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: openTerminal) {
                MikuCompanion(scale: .idle, looksAtUser: isHovering)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityLabel("Open MikuCode terminal")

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
                .offset(x: 4, y: -4)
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
            guard !reduceMotion else {
                isHovering = hovering
                return
            }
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
                .scaleEffect(scale == .idle ? 1.16 : 1)
                .scaleEffect(looksAtUser ? 1.035 : 1)
                .saturation(looksAtUser ? 1.08 : 0.98)
                .brightness(looksAtUser ? 0.025 : 0)
                .offset(y: floatingOffset)
                .shadow(
                    color: MikuVisualTokens.mikuTeal.opacity(scale == .idle ? 0.14 : 0.10),
                    radius: scale == .idle ? 12 : 18
                )
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.22),
                    value: looksAtUser
                )
                .onAppear { updateMotion() }
                .onChange(of: reduceMotion) { _, _ in updateMotion() }
        }
    }

    private var currentArtwork: NSImage {
        if scale == .active {
            return MikuArtwork.focus
        }
        return MikuArtwork.idle
    }

    private var floatingOffset: CGFloat {
        guard scale == .idle, !reduceMotion else { return 0 }
        return isFloating ? -4 : 2
    }

    private func updateMotion() {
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

@MainActor
enum MikuArtwork {
    static let appIcon = image(named: "MikuCodeIcon")
    static let idle = image(named: "MikuIdle")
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
