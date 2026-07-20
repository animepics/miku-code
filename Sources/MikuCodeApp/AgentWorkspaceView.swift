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
            .background(AgentWorkspacePalette.surface)
            .clipShape(SpeechBubbleShape())
            .overlay { SpeechBubbleShape().stroke(AgentWorkspacePalette.rim, lineWidth: 1) }
            .overlay(alignment: .top) { animatedRim }
            .overlay {
                TerminalResizeHandles(onResize: onResize, onResizeEnded: onResizeEnded)
            }
            .shadow(color: .black.opacity(0.32), radius: 22, x: 0, y: 12)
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
        .padding(.trailing, 58)
        .frame(height: AgentWorkspaceLayout.headerHeight)
        .background(AgentWorkspacePalette.header)
        .overlay(alignment: .bottom) {
            Rectangle().fill(AgentWorkspacePalette.hairline).frame(height: 1)
        }
    }

    private var animatedRim: some View {
        LinearGradient(
            colors: [
                .clear,
                AgentWorkspacePalette.cyan.opacity(isRimBreathing ? 0.72 : 0.30),
                .clear
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 1)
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
        .background(AgentWorkspacePalette.composer)
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .stroke(AgentWorkspacePalette.composerRim, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(AgentWorkspacePalette.header)
        .overlay(alignment: .top) {
            Rectangle().fill(AgentWorkspacePalette.hairline).frame(height: 1)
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
                .clipShape(RoundedRectangle(cornerRadius: 11))

            Button(action: submit) {
                HStack(spacing: 6) {
                    Text("Send")
                    Image(systemName: "arrow.up")
                }
                .font(.system(size: 12, weight: .bold))
                .frame(minWidth: 74, minHeight: 40)
            }
            .buttonStyle(WorkspaceSendButtonStyle(enabled: canSubmit))
            .disabled(!canSubmit)
            .accessibilityLabel("Start coding session")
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
        .background(AgentWorkspacePalette.terminal)
        .overlay(alignment: .top) { Rectangle().fill(AgentWorkspacePalette.hairline).frame(height: 1) }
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

    static func terminalHeight(for workspaceHeight: CGFloat) -> CGFloat {
        min(280, max(116, workspaceHeight * 0.34))
    }
}

private struct WorkspaceWelcome: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MikuCodeLogo(compact: false)
            Text("A local workspace for focused coding sessions.")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(AgentWorkspacePalette.muted)
            Text("Choose an agent, set its approval mode, then describe the work.")
                .font(.system(size: 12, weight: .regular))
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

            VStack(alignment: .leading, spacing: compact ? 0 : 2) {
                Text("MIKU CODE")
                    .font(.system(size: compact ? 11 : 17, weight: .bold, design: .default))
                    .tracking(compact ? 1.2 : 1.8)
                    .foregroundStyle(.white)
                if !compact {
                    Text("CODING AGENT DESKTOP")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .tracking(0.7)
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
                .tracking(0.4)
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

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(AgentWorkspacePalette.control)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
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
        .clipShape(RoundedRectangle(cornerRadius: 14))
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
        .background(tint.opacity(0.14))
        .overlay { Capsule().stroke(tint.opacity(0.28), lineWidth: 1) }
        .clipShape(Capsule())
    }
}

private struct WorkspaceSendButtonStyle: ButtonStyle {
    let enabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? AgentWorkspacePalette.sendText : AgentWorkspacePalette.subtle)
            .background(enabled ? AgentWorkspacePalette.send : AgentWorkspacePalette.control)
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private enum AgentWorkspacePalette {
    static let surface = Color(red: 0.025, green: 0.055, blue: 0.095)
    static let header = Color(red: 0.035, green: 0.082, blue: 0.136)
    static let composer = Color(red: 0.050, green: 0.113, blue: 0.181)
    static let input = Color(red: 0.020, green: 0.052, blue: 0.090)
    static let terminal = Color(red: 0.014, green: 0.032, blue: 0.055)
    static let message = Color(red: 0.080, green: 0.170, blue: 0.255).opacity(0.20)
    static let control = Color.white.opacity(0.075)
    static let rim = Color(red: 0.350, green: 0.730, blue: 0.970).opacity(0.34)
    static let hairline = Color(red: 0.420, green: 0.750, blue: 0.960).opacity(0.16)
    static let composerRim = Color(red: 0.410, green: 0.740, blue: 0.970).opacity(0.30)
    static let muted = Color(red: 0.780, green: 0.880, blue: 0.970).opacity(0.80)
    static let subtle = Color(red: 0.620, green: 0.750, blue: 0.860).opacity(0.72)
    static let cyan = Color(red: 0.360, green: 0.820, blue: 1.000)
    static let live = Color(red: 0.390, green: 0.920, blue: 0.740)
    static let send = Color(red: 0.390, green: 0.820, blue: 1.000)
    static let sendText = Color(red: 0.010, green: 0.055, blue: 0.095)
    static let logoBackground = Color(red: 0.070, green: 0.180, blue: 0.270)
    static let error = Color(red: 1.000, green: 0.500, blue: 0.500)
}
