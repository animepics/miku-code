import SwiftUI

@MainActor
struct AgentWorkspaceView: View {
    @ObservedObject var terminalSession: TerminalSessionModel
    let terminalFocusRequestID: Int
    let onTerminalFocus: () -> Void
    let onClose: () -> Void

    @State private var provider = AgentProvider.codex
    @State private var approval = AgentApproval.accept
    @State private var prompt = ""
    @State private var submittedPrompts: [AgentPrompt] = []
    @State private var isTerminalPresented = false
    @FocusState private var isPromptFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            conversation
            composer
            if isTerminalPresented {
                embeddedTerminal
            }
        }
        .background(AgentWorkspacePalette.surface)
        .clipShape(SpeechBubbleShape())
        .overlay {
            SpeechBubbleShape()
                .stroke(AgentWorkspacePalette.rim, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.26), radius: 20, x: 0, y: 10)
        .onAppear {
            isPromptFocused = true
        }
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
                    isTerminalPresented.toggle()
                }
            } label: {
                Image(systemName: "terminal")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(isTerminalPresented ? AgentWorkspacePalette.teal : AgentWorkspacePalette.muted)
            .background(AgentWorkspacePalette.control)
            .clipShape(Circle())
            .accessibilityLabel(isTerminalPresented ? "Hide terminal" : "Show terminal")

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
        .overlay(alignment: .bottom) {
            Rectangle().fill(AgentWorkspacePalette.rim).frame(height: 1)
        }
    }

    private var conversation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if submittedPrompts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What are we building?")
                            .font(.system(size: 21, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("Choose an agent, set its permission mode, then describe the task.")
                            .font(.system(size: 13, design: .rounded))
                            .foregroundStyle(AgentWorkspacePalette.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 44)
                } else {
                    ForEach(submittedPrompts) { submittedPrompt in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("you · \(submittedPrompt.provider.title) · \(submittedPrompt.approval.title)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(AgentWorkspacePalette.teal)
                            Text(submittedPrompt.text)
                                .font(.system(size: 14, design: .rounded))
                                .foregroundStyle(.white)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AgentWorkspacePalette.message)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    HStack(spacing: 8) {
                        Circle().fill(AgentWorkspacePalette.teal).frame(width: 6, height: 6)
                        Text("Running in the integrated terminal")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(AgentWorkspacePalette.muted)
                    }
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
                        Button(option.title) { provider = option }
                    }
                } label: {
                    AgentWorkspacePill(title: provider.title)
                }
                .menuStyle(.borderlessButton)

                Menu {
                    ForEach(AgentApproval.allCases) { option in
                        Button(option.title) { approval = option }
                    }
                } label: {
                    AgentWorkspacePill(title: approval.title)
                }
                .menuStyle(.borderlessButton)
                Spacer()
            }

            HStack(alignment: .bottom, spacing: 10) {
                TextField("Ask the coding agent…", text: $prompt, axis: .vertical)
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
                .disabled(trimmedPrompt.isEmpty)
                .opacity(trimmedPrompt.isEmpty ? 0.38 : 1)
                .accessibilityLabel("Start coding session")
            }
            .padding(12)
            .background(AgentWorkspacePalette.composer)
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(AgentWorkspacePalette.rim, lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .padding(20)
        .background(AgentWorkspacePalette.header)
        .overlay(alignment: .top) {
            Rectangle().fill(AgentWorkspacePalette.rim).frame(height: 1)
        }
    }

    private var embeddedTerminal: some View {
        TerminalPanel(
            session: terminalSession,
            focusRequestID: terminalFocusRequestID,
            onFocus: onTerminalFocus,
            onClose: {},
            onResize: { _, _ in },
            onResizeEnded: {},
            showsChrome: false,
            showsResizeHandles: false
        )
        .frame(height: 260)
        .background(Color.black.opacity(0.34))
        .overlay(alignment: .top) {
            Rectangle().fill(AgentWorkspacePalette.rim).frame(height: 1)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .onTapGesture(perform: onTerminalFocus)
    }

    private var trimmedPrompt: String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit() {
        guard !trimmedPrompt.isEmpty else { return }
        let request = AgentRunRequest(
            provider: provider,
            approval: approval,
            prompt: trimmedPrompt
        )
        submittedPrompts.append(AgentPrompt(
            provider: provider,
            approval: approval,
            text: trimmedPrompt
        ))
        prompt = ""
        isTerminalPresented = true
        onTerminalFocus()
        terminalSession.submit(request.shellCommand)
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
    static let surface = Color(red: 0.045, green: 0.060, blue: 0.090)
    static let header = Color(red: 0.060, green: 0.078, blue: 0.112)
    static let composer = Color(red: 0.075, green: 0.098, blue: 0.136)
    static let message = Color.white.opacity(0.065)
    static let control = Color.white.opacity(0.075)
    static let rim = Color.white.opacity(0.12)
    static let muted = Color.white.opacity(0.56)
    static let teal = Color(red: 0.35, green: 0.88, blue: 0.86)
}

enum AgentProvider: String, CaseIterable, Identifiable {
    case codex
    case claude
    case pi
    case openCode

    var id: Self { self }

    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .pi: "Pi"
        case .openCode: "OpenCode"
        }
    }
}

enum AgentApproval: String, CaseIterable, Identifiable {
    case plan
    case accept
    case auto

    var id: Self { self }

    var title: String {
        switch self {
        case .plan: "Plan"
        case .accept: "Accept"
        case .auto: "Auto"
        }
    }
}

struct AgentRunRequest: Equatable {
    let provider: AgentProvider
    let approval: AgentApproval
    let prompt: String

    var shellCommand: String {
        switch provider {
        case .codex:
            let sandbox = switch approval {
            case .plan: "read-only"
            case .accept: "workspace-write"
            case .auto: "danger-full-access"
            }
            return "codex exec --sandbox \(sandbox) \(Self.quote(prompt))"
        case .claude:
            let permissionMode = switch approval {
            case .plan: "plan"
            case .accept: "acceptEdits"
            case .auto: "bypassPermissions"
            }
            return "claude --permission-mode \(permissionMode) \(Self.quote(prompt))"
        case .pi:
            return "pi \(Self.quote(prompt))"
        case .openCode:
            return "opencode run \(Self.quote(prompt))"
        }
    }

    private static func quote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

private struct AgentPrompt: Identifiable {
    let id = UUID()
    let provider: AgentProvider
    let approval: AgentApproval
    let text: String
}
