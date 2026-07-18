import SwiftUI

@MainActor
struct AgentWorkspaceView: View {
    @ObservedObject var terminalSession: TerminalSessionModel
    @ObservedObject var workspace: AgentWorkspaceModel
    let terminalFocusRequestID: Int
    let onTerminalFocus: () -> Void
    let onChooseWorkingDirectory: () -> Void
    let onClose: () -> Void
    let onResize: (TerminalBubbleResizeEdge, CGSize) -> Void
    let onResizeEnded: () -> Void
    let rendererPolicy: TerminalRendererPolicy
    @FocusState private var isPromptFocused: Bool
    @State private var isRimBreathing = false
    @State private var activePicker: AgentPicker?

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                sidebar
                VStack(spacing: 0) {
                    header
                    if workspace.selectedSection == .threads {
                        conversation(height: proxy.size.height)
                        composer
                        if workspace.isTerminalPresented {
                            embeddedTerminal(height: AgentWorkspaceLayout.terminalHeight(for: proxy.size.height))
                        }
                    } else {
                        sectionContent
                    }
                }
            }
            .background(AgentWorkspacePalette.surface)
            .clipShape(SpeechBubbleShape())
            .overlay { SpeechBubbleShape().stroke(AgentWorkspacePalette.rim, lineWidth: 1) }
            .overlay(alignment: .top) { animatedRim }
            .overlay {
                TerminalResizeHandles(
                    onResize: onResize,
                    onResizeEnded: onResizeEnded,
                    leadingInset: 188
                )
            }
            .shadow(color: .black.opacity(0.32), radius: 22, x: 0, y: 12)
        }
        .onAppear {
            isPromptFocused = true
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                isRimBreathing = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MikuCode coding agent workspace")
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: workspace.newThread) {
                Label("New thread", systemImage: "square.and.pencil")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(SidebarActionButtonStyle(isSelected: false))
            .contentShape(Rectangle())

            SidebarNavigationButton(title: "Automations", symbol: "clock", isSelected: workspace.selectedSection == .automations) {
                workspace.selectSection(.automations)
            }
            SidebarNavigationButton(title: "Skills", symbol: "cube", isSelected: workspace.selectedSection == .skills) {
                workspace.selectSection(.skills)
            }

            Divider().overlay(AgentWorkspacePalette.hairline).padding(.vertical, 4)
            HStack {
                Label("Threads", systemImage: "folder")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(AgentWorkspacePalette.subtle)
                Spacer()
                Text("\(workspace.threads.count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(AgentWorkspacePalette.subtle)
            }
            .padding(.horizontal, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(workspace.threads) { thread in
                        Button {
                            workspace.selectThread(thread.id)
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(thread.id == workspace.selectedThreadID ? AgentWorkspacePalette.cyan : AgentWorkspacePalette.subtle.opacity(0.55))
                                    .frame(width: 5, height: 5)
                                Text(thread.title).lineLimit(1)
                                Spacer(minLength: 4)
                                if thread.promptCount > 0 {
                                    Text("\(thread.promptCount)")
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundStyle(AgentWorkspacePalette.subtle)
                                }
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AgentWorkspacePalette.muted)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(thread.id == workspace.selectedThreadID ? AgentWorkspacePalette.control : .clear)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 188)
        .background(AgentWorkspacePalette.sidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(AgentWorkspacePalette.hairline).frame(width: 1) }
    }

    private var sectionContent: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: workspace.selectedSection.symbol)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(AgentWorkspacePalette.cyan)
            Text(workspace.selectedSection.title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
            Text(workspace.selectedSection == .skills ? "Skills will be available to every coding thread." : "Automations can be added to the workspace later.")
                .font(.system(size: 14))
                .foregroundStyle(AgentWorkspacePalette.muted)
            Button("New thread", action: workspace.newThread)
                .buttonStyle(WorkspaceSendButtonStyle(enabled: true))
                .frame(width: 140, height: 42)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AgentWorkspacePalette.surface)
    }

    private var header: some View {
        HStack(spacing: 12) {
            MikuCodeLogo(compact: true)
            Spacer(minLength: 12)
            WorkspaceStatus(
                isRunning: terminalSession.isRunning,
                statusText: terminalSession.statusText
            )
            HeaderIconButton(
                symbol: workspace.isTerminalPresented ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
                label: workspace.isTerminalPresented ? "Hide terminal" : "Show terminal",
                tint: workspace.isTerminalPresented ? AgentWorkspacePalette.cyan : AgentWorkspacePalette.muted
            ) {
                withAnimation(.easeOut(duration: 0.18)) {
                    workspace.isTerminalPresented.toggle()
                }
                if workspace.isTerminalPresented {
                    terminalSession.start()
                    onTerminalFocus()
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
        Rectangle()
            .fill(AgentWorkspacePalette.cyan.opacity(isRimBreathing ? 0.72 : 0.30))
        .frame(height: 1)
        .padding(.trailing, 42)
        .allowsHitTesting(false)
    }

    private func conversation(height: CGFloat) -> some View {
        ScrollView {
            if workspace.submittedPrompts.isEmpty, workspace.pendingPrompt == nil {
                VStack(spacing: 10) {
                    WorkspaceWelcome(
                        directoryTitle: directoryTitle,
                        onNewThread: beginNewThread,
                        onChooseWorkingDirectory: onChooseWorkingDirectory
                    )
                    if let error = workspace.submissionError {
                        submissionErrorLabel(error)
                    }
                }
                    .frame(
                        maxWidth: .infinity,
                        minHeight: max(250, height - 180),
                        alignment: .center
                    )
                    .padding(.horizontal, 28)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(workspace.submittedPrompts) { prompt in
                        AgentPromptCard(prompt: prompt, status: "sent")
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
                    if let error = workspace.submissionError {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(AgentWorkspacePalette.error)
                    }
                }
                .frame(maxWidth: 700, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.bottom, 26)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            selectorRow
            promptRow
        }
        .padding(14)
        .background(AgentWorkspacePalette.composer)
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(AgentWorkspacePalette.composerRim, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .background(AgentWorkspacePalette.header)
        .overlay(alignment: .top) {
            Rectangle().fill(AgentWorkspacePalette.hairline).frame(height: 1)
        }
        .disabled(!workspace.isComposerInteractionEnabled)
    }

    private var selectorRow: some View {
        HStack(spacing: 12) {
            Button {
                activePicker = .provider
            } label: {
                AgentChoicePill(
                    title: workspace.provider.title,
                    tint: workspace.provider.tint,
                    symbol: workspace.provider.symbol
                )
            }
            .buttonStyle(.plain)
            .contentShape(Capsule())

            Button {
                activePicker = .approval
            } label: {
                AgentChoicePill(
                    title: workspace.approval.title,
                    tint: workspace.approval.tint,
                    symbol: workspace.approval.symbol
                )
            }
            .buttonStyle(.plain)
            .contentShape(Capsule())

            Button(action: onChooseWorkingDirectory) {
                HStack(spacing: 7) {
                    Image(systemName: "folder")
                        .font(.system(size: 12, weight: .bold))
                    Text(directoryTitle)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(AgentWorkspacePalette.subtle)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AgentWorkspacePalette.muted)
                .padding(.horizontal, 11)
                .frame(height: 40)
                .background(AgentWorkspacePalette.control)
                .overlay { Capsule().stroke(AgentWorkspacePalette.inputRim, lineWidth: 1) }
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .contentShape(Capsule())
            .help("Choose the working directory for the next local session")
        }
        .popover(item: $activePicker) { picker in
            AgentPickerPopover(picker: picker, workspace: workspace) {
                activePicker = nil
                isPromptFocused = true
            }
        }
    }

    private var directoryTitle: String {
        guard let workingDirectoryPath = terminalSession.workingDirectoryPath,
              !workingDirectoryPath.isEmpty else {
            return "Choose folder"
        }
        return URL(fileURLWithPath: workingDirectoryPath).lastPathComponent
    }

    private func beginNewThread() {
        workspace.newThread()
        onChooseWorkingDirectory()
        isPromptFocused = true
    }

    private var promptRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message \(workspace.provider.title)…", text: $workspace.prompt, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.white)
                .focused($isPromptFocused)
                .lineLimit(1...5)
                .onSubmit(submit)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(AgentWorkspacePalette.input)
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(
                            isPromptFocused
                                ? AgentWorkspacePalette.cyan.opacity(0.78)
                                : AgentWorkspacePalette.inputRim,
                            lineWidth: 1
                        )
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .animation(.easeOut(duration: 0.16), value: isPromptFocused)

            Button(action: submit) {
                HStack(spacing: 6) {
                    Text("Send")
                    Image(systemName: "arrow.up")
                }
                .font(.system(size: 14, weight: .bold))
                .frame(minWidth: 104, minHeight: 46)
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
        .onTapGesture(perform: onTerminalFocus)
    }

    private var canSubmit: Bool {
        workspace.provider.supportsApproval
            && !workspace.isAwaitingPromptDelivery
            && !workspace.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        guard canSubmit else { return }
        terminalSession.start()
        workspace.submit(to: terminalSession)
        onTerminalFocus()
    }

    private func submissionErrorLabel(_ error: String) -> some View {
        Label(error, systemImage: "exclamationmark.circle")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(AgentWorkspacePalette.error)
            .multilineTextAlignment(.center)
    }
}

private enum AgentWorkspaceLayout {
    static let headerHeight: CGFloat = 52

    static func terminalHeight(for workspaceHeight: CGFloat) -> CGFloat {
        min(280, max(116, workspaceHeight * 0.34))
    }
}

private struct WorkspaceWelcome: View {
    let directoryTitle: String
    let onNewThread: () -> Void
    let onChooseWorkingDirectory: () -> Void

    var body: some View {
        VStack(alignment: .center, spacing: 14) {
            MikuCodeLogo(compact: false)
            Text("Select a folder to start a new thread")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AgentWorkspacePalette.muted)
            HStack(spacing: 8) {
                Button(action: onNewThread) {
                    Label("New thread", systemImage: "square.and.pencil")
                }
                .buttonStyle(WorkspaceSendButtonStyle(enabled: true))
                .frame(width: 132, height: 40)
                Button(action: onChooseWorkingDirectory) {
                    Label(directoryTitle, systemImage: "folder")
                        .lineLimit(1)
                }
                .buttonStyle(WorkspaceSecondaryButtonStyle())
                .frame(maxWidth: 180, minHeight: 40)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

private struct MikuCodeLogo: View {
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 8 : 10) {
            ZStack {
                RoundedRectangle(cornerRadius: compact ? 5 : 6)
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
    let statusText: String

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text(statusLabel)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(0.3)
                .foregroundStyle(statusColor)
        }
        .accessibilityLabel(statusLabel)
    }

    private var statusLabel: String {
        if statusText == "DIRECTORY LOCKED" { return "DIRECTORY LOCKED" }
        if statusText == "DIRECTORY ERROR" { return "DIRECTORY ERROR" }
        if statusText == "STOPPED" { return "READY TO START" }
        return statusText
    }

    private var statusColor: Color {
        statusLabel.hasPrefix("DIRECTORY") ? AgentWorkspacePalette.error :
            (isRunning ? AgentWorkspacePalette.live : AgentWorkspacePalette.subtle)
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
        .clipShape(RoundedRectangle(cornerRadius: 6))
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
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
            Text(title)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(AgentWorkspacePalette.subtle)
        }
        .font(.system(size: 15, weight: .bold))
        .foregroundStyle(tint)
        .padding(.horizontal, 13)
        .frame(height: 40)
        .background(tint.opacity(isHovering ? 0.34 : 0.22))
        .overlay { Capsule().stroke(tint.opacity(isHovering ? 0.86 : 0.60), lineWidth: 1) }
        .clipShape(Capsule())
        .shadow(color: tint.opacity(isHovering ? 0.22 : 0), radius: 8)
        .scaleEffect(isHovering ? 1.025 : 1)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovering)
    }
}

private struct WorkspaceSendButtonStyle: ButtonStyle {
    let enabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? AgentWorkspacePalette.sendText : AgentWorkspacePalette.disabledSendText)
            .background(enabled ? AgentWorkspacePalette.send : AgentWorkspacePalette.disabledSend)
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(enabled ? Color.white.opacity(0.32) : AgentWorkspacePalette.disabledSendRim, lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct WorkspaceSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(AgentWorkspacePalette.muted)
            .padding(.horizontal, 12)
            .background(AgentWorkspacePalette.control)
            .overlay { RoundedRectangle(cornerRadius: 5).stroke(AgentWorkspacePalette.inputRim, lineWidth: 1) }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

private struct SidebarActionButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(AgentWorkspacePalette.muted)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(isSelected ? AgentWorkspacePalette.control : AgentWorkspacePalette.sidebarControl)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

private struct SidebarNavigationButton: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isSelected ? AgentWorkspacePalette.cyan : AgentWorkspacePalette.muted)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isSelected ? AgentWorkspacePalette.control : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }
}

private enum AgentPicker: String, Identifiable {
    case provider
    case approval

    var id: Self { self }
}

private struct AgentPickerPopover: View {
    let picker: AgentPicker
    @ObservedObject var workspace: AgentWorkspaceModel
    let onSelect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(picker == .provider ? "Agent" : "Approval")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(AgentWorkspacePalette.subtle)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            if picker == .provider {
                ForEach(AgentProvider.allCases) { option in
                    pickerButton(
                        option.title,
                        tint: option.tint,
                        symbol: option.symbol,
                        isEnabled: option.supportsApproval
                    ) {
                        workspace.provider = option
                        onSelect()
                    }
                }
            } else {
                ForEach(AgentApproval.allCases) { option in
                    pickerButton(option.title, tint: option.tint, symbol: option.symbol) {
                        workspace.approval = option
                        onSelect()
                    }
                }
            }
        }
        .padding(8)
        .frame(width: 190)
        .background(AgentWorkspacePalette.surface)
    }

    private func pickerButton(
        _ title: String,
        tint: Color,
        symbol: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Label(title, systemImage: symbol)
                if !isEnabled {
                    Text("unavailable")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(AgentWorkspacePalette.subtle)
                }
            }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isEnabled ? tint : AgentWorkspacePalette.subtle)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AgentWorkspacePalette.control)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .disabled(!isEnabled)
    }
}

private enum AgentWorkspacePalette {
    static let surface = Color(red: 0.018, green: 0.075, blue: 0.135)
    static let sidebar = Color(red: 0.012, green: 0.054, blue: 0.096)
    static let sidebarControl = Color.white.opacity(0.045)
    static let header = Color(red: 0.025, green: 0.120, blue: 0.205)
    static let composer = Color(red: 0.040, green: 0.180, blue: 0.295)
    static let input = Color(red: 0.012, green: 0.070, blue: 0.125)
    static let inputRim = Color(red: 0.280, green: 0.560, blue: 0.760).opacity(0.40)
    static let terminal = Color(red: 0.008, green: 0.046, blue: 0.082)
    static let message = Color(red: 0.140, green: 0.350, blue: 0.520).opacity(0.30)
    static let control = Color.white.opacity(0.105)
    static let rim = Color(red: 0.360, green: 0.800, blue: 1.000).opacity(0.52)
    static let hairline = Color(red: 0.390, green: 0.770, blue: 1.000).opacity(0.26)
    static let composerRim = Color(red: 0.390, green: 0.780, blue: 1.000).opacity(0.50)
    static let muted = Color(red: 0.800, green: 0.900, blue: 0.990).opacity(0.90)
    static let subtle = Color(red: 0.620, green: 0.780, blue: 0.920).opacity(0.88)
    static let cyan = Color(red: 0.360, green: 0.820, blue: 1.000)
    static let live = Color(red: 0.390, green: 0.920, blue: 0.740)
    static let send = Color(red: 0.400, green: 0.850, blue: 1.000)
    static let sendText = Color(red: 0.006, green: 0.055, blue: 0.100)
    static let disabledSend = Color(red: 0.120, green: 0.270, blue: 0.400)
    static let disabledSendText = Color(red: 0.720, green: 0.840, blue: 0.950)
    static let disabledSendRim = Color(red: 0.360, green: 0.620, blue: 0.830).opacity(0.56)
    static let logoBackground = Color(red: 0.055, green: 0.265, blue: 0.410)
    static let error = Color(red: 1.000, green: 0.500, blue: 0.500)
}
