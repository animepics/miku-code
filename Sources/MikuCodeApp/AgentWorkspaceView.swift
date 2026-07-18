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

    var body: some View {
        VStack(spacing: 0) {
            header
            conversation
            composer
            if workspace.isTerminalPresented {
                embeddedTerminal
            }
        }
        .background(AgentWorkspacePalette.surface)
        .clipShape(SpeechBubbleShape())
        .overlay { SpeechBubbleShape().stroke(AgentWorkspacePalette.rim, lineWidth: 1) }
        .overlay {
            TerminalResizeHandles(onResize: onResize, onResizeEnded: onResizeEnded)
        }
        .shadow(color: .black.opacity(0.26), radius: 20, x: 0, y: 10)
        .onAppear { isPromptFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MikuCode coding agent workspace")
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("miku-code")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Spacer()
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    workspace.isTerminalPresented.toggle()
                }
                if workspace.isTerminalPresented { onTerminalFocus() }
            } label: {
                Image(systemName: "terminal")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(workspace.isTerminalPresented ? AgentWorkspacePalette.teal : AgentWorkspacePalette.muted)
            .background(AgentWorkspacePalette.control)
            .clipShape(Circle())
            .accessibilityLabel(workspace.isTerminalPresented ? "Hide terminal" : "Show terminal")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(AgentWorkspacePalette.muted)
            .background(AgentWorkspacePalette.control)
            .clipShape(Circle())
            .accessibilityLabel("Return Miku to desktop")
        }
        .padding(.leading, 20)
        .padding(.trailing, 52)
        .frame(height: 46)
        .background(AgentWorkspacePalette.header)
        .overlay(alignment: .bottom) { Rectangle().fill(AgentWorkspacePalette.rim).frame(height: 1) }
    }

    private var conversation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if workspace.submittedPrompts.isEmpty, workspace.pendingPrompt == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("""
                        M   M III K  K U  U  / CCCC  OOO  DDD  EEEE
                        MM MM  I  K K  U  U  / C    O   O D  D E
                        M M M  I  KK   U  U  / C    O   O D  D EEE
                        M   M  I  K K  U  U  / C    O   O D  D E
                        M   M III K  K  UU   / CCCC  OOO  DDD  EEEE
                        """)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(AgentWorkspacePalette.teal)
                            .fixedSize(horizontal: true, vertical: false)
                        Text("local coding agent desktop")
                            .font(.system(size: 12, design: .rounded))
                            .foregroundStyle(AgentWorkspacePalette.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 44)
                } else {
                    ForEach(workspace.submittedPrompts) { prompt in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("you · \(prompt.provider.title) · \(prompt.approval.title)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(AgentWorkspacePalette.teal)
                            Text(prompt.text)
                                .font(.system(size: 14, design: .rounded))
                                .foregroundStyle(.white)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AgentWorkspacePalette.message)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    if let prompt = workspace.pendingPrompt {
                        AgentPromptCard(prompt: prompt, status: "waiting for terminal capacity")
                    }
                    if !workspace.submittedPrompts.isEmpty {
                        HStack(spacing: 8) {
                        Circle().fill(AgentWorkspacePalette.teal).frame(width: 6, height: 6)
                        Text("Running in the integrated terminal")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(AgentWorkspacePalette.muted)
                        }
                    }
                }
                if let error = workspace.submissionError {
                    Text(error)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(Color.red.opacity(0.92))
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(AgentProvider.allCases) { option in
                        Button(option.title) { workspace.provider = option }
                            .disabled(!option.supportsApproval)
                    }
                } label: {
                    AgentWorkspacePill(title: workspace.provider.title)
                }
                .menuStyle(.borderlessButton)

                Menu {
                    ForEach(AgentApproval.allCases) { option in
                        Button(option.title) { workspace.approval = option }
                    }
                } label: {
                    AgentWorkspacePill(title: workspace.approval.title)
                }
                .menuStyle(.borderlessButton)
                Spacer()
            }

            HStack(alignment: .bottom, spacing: 10) {
                TextField("Ask the coding agent…", text: $workspace.prompt, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, design: .rounded))
                    .foregroundStyle(.white)
                    .focused($isPromptFocused)
                    .lineLimit(1...5)
                    .onSubmit(submit)

                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.black)
                .background(AgentWorkspacePalette.teal)
                .clipShape(Circle())
                .disabled(!canSubmit)
                .opacity(canSubmit ? 1 : 0.38)
                .accessibilityLabel("Start coding session")
            }
            .padding(12)
            .background(AgentWorkspacePalette.composer)
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(AgentWorkspacePalette.rim, lineWidth: 1) }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .padding(20)
        .background(AgentWorkspacePalette.header)
        .overlay(alignment: .top) { Rectangle().fill(AgentWorkspacePalette.rim).frame(height: 1) }
        .disabled(!workspace.isComposerInteractionEnabled)
    }

    private var embeddedTerminal: some View {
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
        .frame(height: 260)
        .background(Color.black.opacity(0.34))
        .overlay(alignment: .top) { Rectangle().fill(AgentWorkspacePalette.rim).frame(height: 1) }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .onTapGesture(perform: onTerminalFocus)
    }

    private var canSubmit: Bool {
        terminalSession.isRunning
            && workspace.provider.supportsApproval
            && !workspace.isAwaitingPromptDelivery
            && !workspace.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        guard canSubmit else { return }
        workspace.submit(to: terminalSession)
        onTerminalFocus()
    }
}

private struct AgentPromptCard: View {
    let prompt: AgentPrompt
    let status: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("you · \(prompt.provider.title) · \(status)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(AgentWorkspacePalette.teal)
            Text(prompt.text)
                .font(.system(size: 14, design: .rounded))
                .foregroundStyle(.white)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AgentWorkspacePalette.message)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct AgentWorkspacePill: View {
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
        }
        .font(.system(size: 10, weight: .semibold, design: .rounded))
        .foregroundStyle(AgentWorkspacePalette.muted)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(AgentWorkspacePalette.control)
        .clipShape(Capsule())
    }
}

private enum AgentWorkspacePalette {
    static let surface = Color(red: 0.026, green: 0.073, blue: 0.122)
    static let header = Color(red: 0.040, green: 0.105, blue: 0.166)
    static let composer = Color(red: 0.055, green: 0.130, blue: 0.196)
    static let message = Color(red: 0.100, green: 0.255, blue: 0.350).opacity(0.18)
    static let control = Color(red: 0.310, green: 0.700, blue: 0.890).opacity(0.16)
    static let rim = Color(red: 0.340, green: 0.760, blue: 0.960).opacity(0.28)
    static let muted = Color(red: 0.710, green: 0.840, blue: 0.940).opacity(0.70)
    static let teal = Color(red: 0.390, green: 0.820, blue: 0.990)
}
