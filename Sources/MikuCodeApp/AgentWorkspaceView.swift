import SwiftUI

@MainActor
struct AgentWorkspaceView: View {
    @ObservedObject var terminalSession: TerminalSessionModel
    @ObservedObject var workspace: AgentWorkspaceModel
    let terminalFocusRequestID: Int
    let onTerminalFocus: () -> Void
    let onClose: () -> Void
    let onResize: (TerminalBubbleResizeEdge, CGSize) -> Void
    let onResizeEnded: () -> Void
    let rendererPolicy: TerminalRendererPolicy
    @FocusState private var isPromptFocused: Bool
    @State private var isRimBreathing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                header
                conversation
                composer(compact: proxy.size.width < AgentWorkspaceLayout.compactComposerWidth)
                if workspace.isTerminalPresented {
                    embeddedTerminal(height: AgentWorkspaceLayout.terminalHeight(for: proxy.size.height))
                }
            }
            .background(AgentWorkspacePalette.surfaceGradient)
            .clipShape(SpeechBubbleShape())
            .overlay { SpeechBubbleShape().stroke(AgentWorkspacePalette.rimGradient, lineWidth: 1) }
            .overlay(alignment: .top) { animatedRim }
            .overlay {
                TerminalResizeHandles(onResize: onResize, onResizeEnded: onResizeEnded)
            }
            .shadow(color: .black.opacity(0.30), radius: 20, x: 0, y: 10)
            .shadow(color: AgentWorkspacePalette.cyan.opacity(0.10), radius: 32, x: 0, y: 0)
        }
        .onAppear {
            isPromptFocused = true
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                isRimBreathing = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MikuCode coding agent workspace")
    }

    private var header: some View {
        HStack(spacing: 12) {
            MikuCodeLogo(compact: true)
            Spacer(minLength: 12)
            WorkspaceStatus(isRunning: terminalSession.isRunning)
            HeaderIconButton(
                symbol: workspace.isTerminalPresented ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
                label: workspace.isTerminalPresented ? "Hide terminal" : "Show terminal",
                tint: workspace.isTerminalPresented ? AgentWorkspacePalette.cyan : AgentWorkspacePalette.muted
            ) {
                withAnimation(.easeOut(duration: 0.18)) {
                    workspace.isTerminalPresented.toggle()
                }
                if workspace.isTerminalPresented {
                    // Yield SwiftUI first responder so the terminal NSTextView can
                    // take focus without @FocusState stealing it back.
                    isPromptFocused = false
                    onTerminalFocus()
                } else {
                    isPromptFocused = true
                }
            }
            HeaderIconButton(
                symbol: "xmark",
                label: "Return Miku to desktop",
                tint: AgentWorkspacePalette.muted,
                action: onClose
            )
        }
        .padding(.leading, 18)
        .padding(.trailing, 18 + AgentWorkspaceLayout.bubbleTailInset)
        .frame(height: AgentWorkspaceLayout.headerHeight)
        .background(AgentWorkspacePalette.headerGradient)
        .overlay(alignment: .bottom) {
            EdgeFade(edge: .bottom)
        }
    }

    /// A soft glow hugging the bubble's top edge rather than a hard animated
    /// hairline. The bubble stroke itself now carries the top-brighter /
    /// bottom-darker gradient (see `AgentWorkspacePalette.rimGradient`); this
    /// overlay only adds a diffuse breathing highlight above the header.
    private var animatedRim: some View {
        LinearGradient(
            colors: [
                .clear,
                AgentWorkspacePalette.cyan.opacity(isRimBreathing ? 0.50 : 0.20),
                .clear
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 20)
        .blur(radius: 9)
        .padding(.trailing, 42)
        .allowsHitTesting(false)
    }

    private var conversation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if workspace.submittedPrompts.isEmpty, workspace.pendingPrompt == nil {
                    WorkspaceWelcome()
                        .padding(.top, 42)
                } else {
                    ForEach(Array(workspace.submittedPrompts.enumerated()), id: \.element.id) { index, prompt in
                        let isCurrentRun = index == workspace.submittedPrompts.count - 1
                            && workspace.runLifecycle == .running
                        AgentPromptCard(prompt: prompt, status: isCurrentRun ? "running" : "sent")
                    }
                    if let prompt = workspace.pendingPrompt {
                        AgentPromptCard(prompt: prompt, status: "sending")
                    }
                    if !workspace.submittedPrompts.isEmpty {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(AgentWorkspacePalette.cyan)
                                .frame(width: 6, height: 6)
                            Text("Running in the integrated terminal")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(AgentWorkspacePalette.muted)
                        }
                        .padding(.top, 2)
                    }
                }
                if let error = workspace.submissionError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AgentWorkspacePalette.error)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.bottom, 26)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxHeight: .infinity)
    }

    private func composer(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact {
                selectorRow
                promptRow
            } else {
                HStack(alignment: .bottom, spacing: 12) {
                    selectorRow
                        .frame(width: 182, alignment: .leading)
                    promptRow
                }
            }
        }
        .padding(14)
        .background(AgentWorkspacePalette.composerGradient)
        .clipShape(RoundedRectangle(cornerRadius: AgentWorkspacePalette.surfaceRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AgentWorkspacePalette.surfaceRadius)
                .stroke(AgentWorkspacePalette.composerRim, lineWidth: 1)
        }
        .overlay { TopHighlight(cornerRadius: AgentWorkspacePalette.surfaceRadius) }
        .shadow(color: .black.opacity(0.22), radius: 12, x: 0, y: 5)
        .padding(.leading, 18)
        .padding(.trailing, 18 + AgentWorkspaceLayout.bubbleTailInset)
        .padding(.vertical, 14)
        .background(AgentWorkspacePalette.headerGradient)
        .overlay(alignment: .top) {
            EdgeFade(edge: .top)
        }
        .disabled(!workspace.isComposerInteractionEnabled)
    }

    private var selectorRow: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(AgentProvider.allCases) { option in
                    Button(option.title) { workspace.provider = option }
                }
            } label: {
                AgentChoicePill(
                    title: workspace.provider.title,
                    tint: workspace.provider.tint,
                    symbol: workspace.provider.symbol
                )
            }
            .menuStyle(.borderlessButton)

            Menu {
                ForEach(AgentApproval.allCases) { option in
                    Button(option.title) { workspace.approval = option }
                }
            } label: {
                AgentChoicePill(
                    title: workspace.approval.title,
                    tint: workspace.approval.tint,
                    symbol: workspace.approval.symbol
                )
            }
            .menuStyle(.borderlessButton)
        }
    }

    private var promptRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Describe what to build…", text: $workspace.prompt, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.white)
                .focused($isPromptFocused)
                .lineLimit(1...5)
                .onSubmit(submit)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(AgentWorkspacePalette.input)
                .overlay {
                    RoundedRectangle(cornerRadius: AgentWorkspacePalette.controlRadius)
                        .stroke(Color.black.opacity(0.22), lineWidth: 1)
                }
                .clipShape(RoundedRectangle(cornerRadius: AgentWorkspacePalette.controlRadius))

            WorkspaceSendButton(enabled: canSubmit, action: submit)
        }
    }

    private func embeddedTerminal(height: CGFloat) -> some View {
        TerminalPanel(
            session: terminalSession,
            focusRequestID: terminalFocusRequestID,
            onFocus: onTerminalFocus,
            onClose: {},
            onResize: { _, _ in },
            onResizeEnded: {},
            rendererPolicy: rendererPolicy,
            showsChrome: false,
            showsResizeHandles: false
        )
        .frame(height: height)
        .padding(.trailing, AgentWorkspaceLayout.bubbleTailInset)
        .background(AgentWorkspacePalette.terminal)
        .overlay(alignment: .top) { EdgeFade(edge: .top) }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var canSubmit: Bool {
        terminalSession.isRunning
            && workspace.provider.supportsApproval
            && workspace.isRunGateOpen
            && !workspace.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        guard canSubmit else { return }
        workspace.submit(to: terminalSession)
        // Hand first responder to the terminal so the running agent owns keyboard
        // input; @FocusState must release or it can reclaim the NSTextView.
        isPromptFocused = false
        onTerminalFocus()
    }
}

private enum AgentWorkspaceLayout {
    static let headerHeight: CGFloat = 52
    static let compactComposerWidth: CGFloat = 620
    // The speech-bubble tail occupies the trailing edge of the workspace frame
    // (SpeechBubbleShape insets the bubble body by up to 40pt); content must not
    // lay out into that clipped zone.
    static let bubbleTailInset: CGFloat = 40

    static func terminalHeight(for workspaceHeight: CGFloat) -> CGFloat {
        min(280, max(116, workspaceHeight * 0.34))
    }
}

private struct WorkspaceWelcome: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MikuCodeLogo(compact: false)
            Text("A local workspace for focused coding sessions.")
                .font(.system(size: 15, weight: .medium))
                .tracking(0.1)
                .foregroundStyle(AgentWorkspacePalette.muted)
            Text("Choose an agent, set its approval mode, then describe the work.")
                .font(.system(size: 12, weight: .medium))
                .tracking(0.15)
                .foregroundStyle(AgentWorkspacePalette.subtle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MikuCodeLogo: View {
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 8 : 10) {
            ZStack {
                RoundedRectangle(cornerRadius: compact ? 7 : 9)
                    .fill(AgentWorkspacePalette.logoBackground)
                Image(systemName: "sparkle")
                    .font(.system(size: compact ? 10 : 14, weight: .bold))
                    .foregroundStyle(AgentWorkspacePalette.cyan)
            }
            .frame(width: compact ? 26 : 34, height: compact ? 26 : 34)

            VStack(alignment: .leading, spacing: compact ? 0 : 3) {
                Text("MIKU CODE")
                    .font(.system(size: compact ? 11 : 17, weight: .bold, design: .default))
                    .tracking(compact ? 1.2 : 1.8)
                    .foregroundStyle(.white.opacity(0.96))
                if !compact {
                    Text("CODING AGENT DESKTOP")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(AgentWorkspacePalette.subtle)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Miku Code")
    }
}

private struct WorkspaceStatus: View {
    let isRunning: Bool

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isRunning ? AgentWorkspacePalette.live : AgentWorkspacePalette.subtle)
                .frame(width: 6, height: 6)
            Text(isRunning ? "LOCAL SHELL READY" : "STARTING")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(AgentWorkspacePalette.subtle)
        }
        .accessibilityLabel(isRunning ? "Local shell ready" : "Local shell starting")
    }
}

private struct HeaderIconButton: View {
    let symbol: String
    let label: String
    let tint: Color
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
        }
        .buttonStyle(HeaderIconButtonStyle(isHovered: isHovered))
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
    }
}

private struct HeaderIconButtonStyle: ButtonStyle {
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                (isHovered || configuration.isPressed) ? AgentWorkspacePalette.controlHover : AgentWorkspacePalette.control
            )
            .clipShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.14), value: isHovered)
    }
}

private struct AgentPromptCard: View {
    let prompt: AgentPrompt
    let status: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                AgentTag(title: prompt.provider.title, tint: prompt.provider.tint)
                AgentTag(title: prompt.approval.title, tint: prompt.approval.tint)
                Text(status.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(AgentWorkspacePalette.subtle)
            }
            Text(prompt.text)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.white)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AgentWorkspacePalette.message)
        .overlay(alignment: .leading) {
            Rectangle().fill(prompt.provider.tint).frame(width: 2)
        }
        .overlay { TopHighlight(cornerRadius: AgentWorkspacePalette.cardRadius) }
        .clipShape(RoundedRectangle(cornerRadius: AgentWorkspacePalette.cardRadius))
    }
}

private struct AgentTag: View {
    let title: String
    let tint: Color

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(tint.opacity(0.14))
            .clipShape(Capsule())
    }
}

private struct AgentChoicePill: View {
    let title: String
    let tint: Color
    let symbol: String
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
            Text(title)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(AgentWorkspacePalette.subtle)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(tint.opacity(isHovered ? 0.20 : 0.12))
        .overlay { Capsule().stroke(tint.opacity(isHovered ? 0.36 : 0.18), lineWidth: 1) }
        .clipShape(Capsule())
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

/// Confident primary action: a two-stop teal fill with hover/pressed feedback
/// and a dimmed-but-legible disabled state (never fully invisible).
private struct WorkspaceSendButton: View {
    let enabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text("Send")
                Image(systemName: "arrow.up")
            }
            .font(.system(size: 12, weight: .bold))
            .frame(minWidth: 74, minHeight: 40)
        }
        .buttonStyle(WorkspaceSendButtonStyle(enabled: enabled, isHovered: isHovered))
        .disabled(!enabled)
        .onHover { isHovered = enabled && $0 }
        .accessibilityLabel("Start coding session")
    }
}

private struct WorkspaceSendButtonStyle: ButtonStyle {
    let enabled: Bool
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? AgentWorkspacePalette.sendText : AgentWorkspacePalette.sendDisabledText)
            .background {
                if enabled {
                    AgentWorkspacePalette.sendGradient
                } else {
                    AgentWorkspacePalette.control
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: AgentWorkspacePalette.controlRadius)
                    .stroke(
                        enabled ? Color.white.opacity(isHovered ? 0.32 : 0.16) : AgentWorkspacePalette.hairline,
                        lineWidth: 1
                    )
            }
            .clipShape(RoundedRectangle(cornerRadius: AgentWorkspacePalette.controlRadius))
            .shadow(
                color: enabled ? AgentWorkspacePalette.cyan.opacity(isHovered ? 0.32 : 0.18) : .clear,
                radius: isHovered ? 12 : 7,
                x: 0,
                y: 3
            )
            .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.55)
            .scaleEffect(configuration.isPressed ? 0.97 : (isHovered ? 1.015 : 1))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.16), value: isHovered)
    }
}

/// A soft, non-edge-to-edge tone shift used in place of hard 1px hairlines to
/// separate stacked surfaces (header/content, composer/content, terminal/content).
private struct EdgeFade: View {
    enum Edge { case top, bottom }

    let edge: Edge
    var height: CGFloat = 14
    var opacity: Double = 0.24

    var body: some View {
        LinearGradient(
            colors: edge == .top
                ? [Color.black.opacity(opacity), .clear]
                : [.clear, Color.black.opacity(opacity)],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .frame(maxHeight: .infinity, alignment: edge == .top ? .top : .bottom)
        .allowsHitTesting(false)
    }
}

/// A faint top-brighter rim light that reads as an inner glow, giving elevated
/// cards (composer, prompt bubbles) a lifted feel instead of a flat outline.
private struct TopHighlight: View {
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.16), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
    }
}

private enum AgentWorkspacePalette {
    // One radius family shared by every rounded surface, stepped along the
    // app's 4pt spacing base so control / card / dock read as a deliberate set.
    static let controlRadius: CGFloat = 10
    static let cardRadius: CGFloat = 14
    static let surfaceRadius: CGFloat = 18

    private static let surfaceTop = Color(red: 0.040, green: 0.074, blue: 0.114)
    private static let surfaceBottom = Color(red: 0.014, green: 0.030, blue: 0.052)
    static let surfaceGradient = LinearGradient(colors: [surfaceTop, surfaceBottom], startPoint: .top, endPoint: .bottom)

    private static let headerTop = Color(red: 0.056, green: 0.100, blue: 0.152)
    private static let headerBottom = Color(red: 0.032, green: 0.068, blue: 0.110)
    static let headerGradient = LinearGradient(colors: [headerTop, headerBottom], startPoint: .top, endPoint: .bottom)

    private static let composerTop = Color(red: 0.074, green: 0.132, blue: 0.198)
    private static let composerBottom = Color(red: 0.042, green: 0.086, blue: 0.138)
    static let composerGradient = LinearGradient(colors: [composerTop, composerBottom], startPoint: .top, endPoint: .bottom)

    static let input = Color(red: 0.018, green: 0.046, blue: 0.080)
    static let terminal = Color(red: 0.012, green: 0.028, blue: 0.050)
    static let message = Color(red: 0.084, green: 0.174, blue: 0.258).opacity(0.20)
    static let control = Color.white.opacity(0.07)
    static let controlHover = Color.white.opacity(0.12)

    private static let rimTop = Color(red: 0.560, green: 0.850, blue: 1.000).opacity(0.40)
    private static let rimBottom = Color(red: 0.220, green: 0.430, blue: 0.560).opacity(0.14)
    static let rimGradient = LinearGradient(colors: [rimTop, rimBottom], startPoint: .top, endPoint: .bottom)

    static let hairline = Color.white.opacity(0.06)
    static let composerRim = Color.white.opacity(0.09)
    static let muted = Color(red: 0.800, green: 0.890, blue: 0.970).opacity(0.86)
    static let subtle = Color(red: 0.620, green: 0.750, blue: 0.860).opacity(0.68)
    static let cyan = Color(red: 0.360, green: 0.820, blue: 1.000)
    static let live = Color(red: 0.390, green: 0.920, blue: 0.740)

    private static let sendTop = Color(red: 0.430, green: 0.870, blue: 1.000)
    private static let sendBottom = Color(red: 0.200, green: 0.640, blue: 0.900)
    static let sendGradient = LinearGradient(colors: [sendTop, sendBottom], startPoint: .top, endPoint: .bottom)
    static let sendText = Color(red: 0.008, green: 0.048, blue: 0.086)
    static let sendDisabledText = Color.white.opacity(0.38)
    static let logoBackground = Color(red: 0.070, green: 0.180, blue: 0.270)
    static let error = Color(red: 1.000, green: 0.500, blue: 0.500)
}
