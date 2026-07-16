import AppKit
import SwiftUI

enum TerminalWorkspaceSplitAction: Equatable {
    case newTab
    case splitRight
    case splitBottom
}

enum TerminalWorkspaceShortcut {
    static func action(for event: NSEvent) -> TerminalWorkspaceSplitAction? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        if key == "t" {
            return modifiers == .command ? .newTab : nil
        }
        guard key == "d" else { return nil }
        switch modifiers {
        case .command:
            return .splitRight
        case [.command, .shift]:
            return .splitBottom
        default:
            return nil
        }
    }
}

enum TerminalWorkspaceHeaderLayout {
    static let tabWidth: CGFloat = 48
    static let separatorWidth: CGFloat = 1
    static let compactHeaderWidth: CGFloat = 480
    static let reservedHeaderWidth: CGFloat = 244

    static func tabContentWidth(for tabCount: Int) -> CGFloat {
        guard tabCount > 0 else { return 0 }
        return CGFloat(tabCount) * tabWidth
            + CGFloat(max(0, tabCount - 1)) * separatorWidth
    }

    static var compactTabStripWidth: CGFloat {
        compactHeaderWidth - reservedHeaderWidth
    }
}

enum TerminalWorkspaceLayout {
    static func leafFrames(
        for node: TerminalWorkspaceNode,
        in frame: CGRect
    ) -> [TerminalWorkspaceLeafID: CGRect] {
        switch node {
        case let .leaf(leaf):
            return [leaf.id: frame]
        case let .split(orientation, first, second):
            let firstFrame: CGRect
            let secondFrame: CGRect
            switch orientation {
            case .vertical:
                let width = frame.width / 2
                firstFrame = CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height)
                secondFrame = CGRect(x: frame.minX + width, y: frame.minY, width: width, height: frame.height)
            case .horizontal:
                let height = frame.height / 2
                firstFrame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height)
                secondFrame = CGRect(x: frame.minX, y: frame.minY + height, width: frame.width, height: height)
            }
            return leafFrames(for: first, in: firstFrame)
                .merging(leafFrames(for: second, in: secondFrame), uniquingKeysWith: { $1 })
        }
    }
}

@MainActor
struct TerminalWorkspaceView: View {
    @ObservedObject var workspace: TerminalWorkspaceModel
    let focusRequestID: Int
    let onFocus: () -> Void
    let onClose: () -> Void
    let onResize: (TerminalBubbleResizeEdge, CGSize) -> Void
    let onResizeEnded: () -> Void
    let rendererPolicy: TerminalRendererPolicy

    var body: some View {
        VStack(spacing: 0) {
            TerminalWorkspaceHeader(
                tabs: workspace.state.tabs,
                selectedTabID: workspace.state.selectedTabID,
                isRunning: workspace.focusedSession is TerminalSessionModel
                    && (workspace.focusedSession as? TerminalSessionModel)?.isRunning == true,
                onClose: onClose,
                onSelectTab: workspace.selectTab
            )
            GeometryReader { geometry in
                if let tab = workspace.selectedTab {
                    let frames = TerminalWorkspaceLayout.leafFrames(
                        for: tab.root,
                        in: geometry.frame(in: .local)
                    )
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(frames.keys), id: \.self) { leafID in
                            if let session = workspace.session(for: leafID) as? TerminalSessionModel,
                               let frame = frames[leafID] {
                                TerminalPaneView(
                                    session: session,
                                    isFocused: workspace.focusedLeafID == leafID,
                                    focusRequestID: workspace.focusedLeafID == leafID ? focusRequestID : 0,
                                    onFocus: {
                                        workspace.focus(leafID)
                                        onFocus()
                                    },
                                    rendererPolicy: rendererPolicy
                                )
                                .frame(width: frame.width, height: frame.height)
                                .position(x: frame.midX, y: frame.midY)
                            }
                        }
                    }
                }
            }
        }
        .modifier(TerminalPanelChrome(
            isEnabled: true,
            showsResizeHandles: true,
            onResize: onResize,
            onResizeEnded: onResizeEnded
        ))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Local shell terminal workspace")
    }
}

@MainActor
private struct TerminalWorkspaceHeader: View {
    let tabs: [TerminalWorkspaceTab]
    let selectedTabID: TerminalTabID
    let isRunning: Bool
    let onClose: () -> Void
    let onSelectTab: (TerminalTabID) -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("miku-code")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(MikuVisualTokens.terminalText)
                Text("agent terminal")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(MikuVisualTokens.agentMeta)
            }
            .padding(.leading, MikuVisualTokens.space6)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        if index > 0 {
                            Rectangle()
                                .fill(MikuVisualTokens.bubbleRim)
                                .frame(width: 1, height: 22)
                        }
                        Button {
                            onSelectTab(tab.id)
                        } label: {
                            Text("tab \(index + 1)")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(MikuVisualTokens.terminalText)
                                .frame(
                                    width: TerminalWorkspaceHeaderLayout.tabWidth,
                                    height: 28
                                )
                                .background(
                                    tab.id == selectedTabID
                                        ? MikuVisualTokens.agentControl
                                        : Color.clear
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Terminal tab \(index + 1)")
                        .accessibilityAddTraits(tab.id == selectedTabID ? .isSelected : [])
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, MikuVisualTokens.space4)

            Spacer(minLength: 0)
            HStack(spacing: MikuVisualTokens.space1) {
                Circle()
                    .fill(isRunning ? MikuVisualTokens.mikuTeal : MikuVisualTokens.agentMeta)
                    .frame(width: 6, height: 6)
                Text(isRunning ? "LIVE" : "READY")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(MikuVisualTokens.agentMeta)
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(MikuVisualTokens.terminalText)
            .background(Circle().fill(MikuVisualTokens.agentControl))
            .accessibilityLabel("Return Miku to desktop")
            .padding(.trailing, MikuVisualTokens.space8 + MikuVisualTokens.space4)
        }
        .frame(height: 46)
        .background(MikuVisualTokens.agentHeader)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MikuVisualTokens.bubbleRim)
                .frame(height: 1)
        }
    }
}

@MainActor
struct TerminalPaneView: View {
    @ObservedObject var session: TerminalSessionModel
    let isFocused: Bool
    let focusRequestID: Int
    let onFocus: () -> Void
    let rendererPolicy: TerminalRendererPolicy

    var body: some View {
        TerminalPanel(
            session: session,
            focusRequestID: focusRequestID,
            onFocus: onFocus,
            onClose: {},
            onResize: { _, _ in },
            onResizeEnded: {},
            rendererPolicy: rendererPolicy,
            showsChrome: false,
            showsResizeHandles: false
        )
        .overlay {
            if !isFocused {
                Rectangle().fill(Color.black.opacity(0.08))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onFocus)
    }
}

struct TerminalPanelChrome: ViewModifier {
    let isEnabled: Bool
    let showsResizeHandles: Bool
    let onResize: (TerminalBubbleResizeEdge, CGSize) -> Void
    let onResizeEnded: () -> Void

    func body(content: Content) -> some View {
        content
            .background {
                if isEnabled {
                    SpeechBubbleShape().fill(LinearGradient(
                        colors: [MikuVisualTokens.bubbleTop, MikuVisualTokens.bubbleBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                }
            }
            .overlay {
                if isEnabled {
                    SpeechBubbleShape().stroke(MikuVisualTokens.bubbleRim, lineWidth: 1)
                }
            }
            .overlay {
                if isEnabled && showsResizeHandles {
                    TerminalResizeHandles(onResize: onResize, onResizeEnded: onResizeEnded)
                }
            }
            .shadow(
                color: isEnabled ? MikuVisualTokens.mikuTealDeep.opacity(0.24) : .clear,
                radius: isEnabled ? MikuVisualTokens.space6 : 0,
                x: 0,
                y: isEnabled ? MikuVisualTokens.space2 : 0
            )
    }
}
