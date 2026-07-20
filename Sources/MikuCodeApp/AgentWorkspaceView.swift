import SwiftUI

@MainActor
struct AgentWorkspaceView: View {
    @ObservedObject var sessionStore: WorkspaceSessionStore
    let selected: WorkspaceSessionEntry?
    let terminalFocusRequestID: Int
    let onTerminalFocus: () -> Void
    let rendererPolicy: TerminalRendererPolicy
    @State private var isRimBreathing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                SessionSidebar(store: sessionStore, onCreate: createThread)
                if let selected {
                    SessionContentView(
                        entry: selected,
                        terminalSession: selected.terminal,
                        workspace: selected.agent,
                        workspaceHeight: proxy.size.height,
                        terminalFocusRequestID: terminalFocusRequestID,
                        onTerminalFocus: onTerminalFocus,
                        rendererPolicy: rendererPolicy
                    )
                    .id(selected.id)
                } else {
                    NewThreadPane(store: sessionStore)
                }
            }
            .background(AgentWorkspacePalette.surfaceGradient)
            .clipShape(SpeechBubbleShape())
            .overlay { SpeechBubbleShape().stroke(AgentWorkspacePalette.rimGradient, lineWidth: 1) }
            .overlay(alignment: .top) { animatedRim }
            .shadow(color: .black.opacity(0.30), radius: 20, x: 0, y: 10)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                isRimBreathing = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MikuCode coding agent workspace")
    }

    /// Sidebar "+" reuses the last chosen folder, otherwise asks for one first.
    private func createThread() {
        if sessionStore.defaultWorkingDirectory != nil {
            sessionStore.createSession()
        } else if let picked = WorkspaceFolderPicker.choose() {
            sessionStore.createSession(workingDirectory: picked)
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
}

/// The conversation + composer + embedded terminal for one selected thread.
@MainActor
private struct SessionContentView: View {
    let entry: WorkspaceSessionEntry
    @ObservedObject var terminalSession: TerminalSessionModel
    @ObservedObject var workspace: AgentWorkspaceModel
    let workspaceHeight: CGFloat
    let terminalFocusRequestID: Int
    let onTerminalFocus: () -> Void
    let rendererPolicy: TerminalRendererPolicy
    @FocusState private var isPromptFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            conversation
            composer
            if workspace.isTerminalPresented {
                embeddedTerminal(height: AgentWorkspaceLayout.terminalHeight(for: workspaceHeight))
            }
        }
        .onAppear { isPromptFocused = true }
    }

    private var header: some View {
        HStack(spacing: 12) {
            MikuCodeLogo(compact: true)
            if let folder = entry.abbreviatedWorkingDirectory {
                Text(folder)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(AgentWorkspacePalette.subtle)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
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
        }
        .padding(.leading, 18)
        .padding(.trailing, 18 + AgentWorkspaceLayout.bubbleTailInset)
        .frame(height: AgentWorkspaceLayout.headerHeight)
        .background(AgentWorkspacePalette.headerGradient)
        .overlay(alignment: .bottom) {
            EdgeFade(edge: .bottom)
        }
    }

    private var conversation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if workspace.submittedPrompts.isEmpty, workspace.pendingPrompt == nil {
                    WorkspaceWelcome()
                        .padding(.top, 96)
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
            .frame(maxWidth: AgentWorkspaceLayout.contentColumnWidth, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.bottom, 26)
            // Center the conversation column so it lines up with the composer.
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }

    /// Codex-Desktop-style composer: one elevated bright input card holding the
    /// multi-line prompt on top and, on a single row beneath it, the provider
    /// and approval selectors on the left with a circular send on the right.
    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Describe what to build…", text: $workspace.prompt, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14.5, weight: .regular))
                .foregroundStyle(.white)
                .focused($isPromptFocused)
                .lineLimit(3...10)
                .onSubmit(submit)
                .frame(minHeight: 64, alignment: .topLeading)
                .padding(.horizontal, 16)
                .padding(.top, 14)

            HStack(spacing: 8) {
                selectorMenu(
                    options: AgentProvider.allCases,
                    selection: workspace.provider,
                    label: "Agent",
                    select: { workspace.provider = $0 }
                ) { option in
                    AgentChoicePill(title: option.title, tint: option.tint) {
                        ProviderMark(provider: option, size: 13)
                    }
                }
                selectorMenu(
                    options: AgentApproval.allCases,
                    selection: workspace.approval,
                    label: "Approval",
                    select: { workspace.approval = $0 }
                ) { option in
                    AgentChoicePill(title: option.title, tint: option.tint) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 10, weight: .bold))
                    }
                }
                Spacer(minLength: 8)
                WorkspaceSendButton(enabled: canSubmit, action: submit)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .background(AgentWorkspacePalette.inputCardGradient)
        .clipShape(RoundedRectangle(cornerRadius: AgentWorkspacePalette.surfaceRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AgentWorkspacePalette.surfaceRadius)
                .stroke(
                    isPromptFocused
                        ? AgentWorkspacePalette.cyan.opacity(0.42)
                        : AgentWorkspacePalette.inputCardRim,
                    lineWidth: 1
                )
        }
        .overlay { TopHighlight(cornerRadius: AgentWorkspacePalette.surfaceRadius) }
        .shadow(color: .black.opacity(0.26), radius: 14, x: 0, y: 6)
        .frame(maxWidth: AgentWorkspaceLayout.contentColumnWidth)
        // Center the card on the same axis as the conversation column.
        .frame(maxWidth: .infinity)
        .padding(.leading, 18)
        .padding(.trailing, 18 + AgentWorkspaceLayout.bubbleTailInset)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .disabled(!workspace.isComposerInteractionEnabled)
        .animation(.easeOut(duration: 0.15), value: isPromptFocused)
    }

    private func selectorMenu<Option: Identifiable & Equatable, Chip: View>(
        options: [Option],
        selection: Option,
        label: String,
        select: @escaping (Option) -> Void,
        chip: (Option) -> Chip
    ) -> some View where Option: RawRepresentable, Option.RawValue == String {
        Menu {
            ForEach(options) { option in
                Button {
                    select(option)
                } label: {
                    if option == selection {
                        Label(title(for: option), systemImage: "checkmark")
                    } else {
                        Text(title(for: option))
                    }
                }
            }
        } label: {
            chip(selection)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
    }

    private func title(for option: some Any) -> String {
        if let provider = option as? AgentProvider { return provider.title }
        if let approval = option as? AgentApproval { return approval.title }
        return ""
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
    // Sessions sidebar column on the bubble's leading edge; the native traffic
    // lights overlay its top, so its content starts below them.
    static let sidebarWidth: CGFloat = 212
    static let sidebarTopInset: CGFloat = 48
    // Conversation and composer share one centered column.
    static let contentColumnWidth: CGFloat = 720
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
        VStack(spacing: 16) {
            MikuCodeLogo(compact: false)
            VStack(spacing: 8) {
                Text("A local workspace for focused coding sessions.")
                    .font(.system(size: 15, weight: .medium))
                    .tracking(0.1)
                    .foregroundStyle(AgentWorkspacePalette.muted)
                Text("Choose an agent, set its approval mode, then describe the work.")
                    .font(.system(size: 12, weight: .medium))
                    .tracking(0.15)
                    .foregroundStyle(AgentWorkspacePalette.subtle)
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

/// Centered empty state shown when no thread is selected: pick a working
/// folder (or keep the last one) and start a new thread — codex-desktop style.
@MainActor
private struct NewThreadPane: View {
    @ObservedObject var store: WorkspaceSessionStore

    var body: some View {
        VStack(spacing: 22) {
            MikuCodeLogo(compact: false)
            Text("Start a new thread")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AgentWorkspacePalette.muted)

            Button(action: chooseFolder) {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 11, weight: .semibold))
                    Text(folderTitle)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.head)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(AgentWorkspacePalette.subtle)
                }
                .foregroundStyle(AgentWorkspacePalette.muted)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(AgentWorkspacePalette.control)
                .overlay { Capsule().stroke(AgentWorkspacePalette.hairline, lineWidth: 1) }
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose working folder")

            Button(action: createThread) {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                    Text("New thread")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(AgentWorkspacePalette.sendText)
                .padding(.horizontal, 20)
                .frame(height: 38)
                .background(AgentWorkspacePalette.sendGradient)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New thread")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.trailing, AgentWorkspaceLayout.bubbleTailInset)
    }

    private var folderTitle: String {
        guard let directory = store.defaultWorkingDirectory else { return "Choose folder…" }
        return (directory.path as NSString).abbreviatingWithTildeInPath
    }

    private func chooseFolder() {
        guard let picked = WorkspaceFolderPicker.choose() else { return }
        store.setDefaultWorkingDirectory(picked)
    }

    private func createThread() {
        if store.defaultWorkingDirectory == nil,
           let picked = WorkspaceFolderPicker.choose() {
            store.setDefaultWorkingDirectory(picked)
        }
        store.createSession()
    }
}

private struct SessionSidebar: View {
    @ObservedObject var store: WorkspaceSessionStore
    let onCreate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("SESSIONS")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(AgentWorkspacePalette.subtle)
                Spacer()
                HeaderIconButton(
                    symbol: "plus",
                    label: "New session",
                    tint: AgentWorkspacePalette.muted,
                    action: onCreate
                )
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .padding(.top, AgentWorkspaceLayout.sidebarTopInset)
            .padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.sessions) { entry in
                        SessionRow(
                            agent: entry.agent,
                            entry: entry,
                            isSelected: entry.id == store.selectedID
                        ) {
                            store.select(entry.id)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .frame(width: AgentWorkspaceLayout.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(AgentWorkspacePalette.sidebarGradient)
        .overlay(alignment: .trailing) {
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.20)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 10)
            .allowsHitTesting(false)
        }
        .accessibilityLabel("Sessions")
    }
}

private struct SessionRow: View {
    @ObservedObject var agent: AgentWorkspaceModel
    let entry: WorkspaceSessionEntry
    let isSelected: Bool
    let select: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : AgentWorkspacePalette.muted)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(entry.createdAt.formatted(date: .omitted, time: .shortened))
                    if let folder = entry.abbreviatedWorkingDirectory {
                        Text(folder)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(AgentWorkspacePalette.subtle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .background(
            isSelected
                ? AgentWorkspacePalette.controlHover
                : (isHovered ? AgentWorkspacePalette.control : .clear)
        )
        .clipShape(RoundedRectangle(cornerRadius: AgentWorkspacePalette.controlRadius))
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel("Session \(entry.title)")
    }
}

/// Vector provider marks approximating the agents' official logos: Claude is a
/// coral radial starburst, Codex a monochrome pinwheel knot. Drawn in SwiftUI so
/// no bundled bitmap is needed.
struct ProviderMark: View {
    let provider: AgentProvider
    var size: CGFloat = 14

    var body: some View {
        switch provider {
        case .claude:
            RadialBurstMark(rays: 9, size: size)
                .foregroundStyle(provider.tint)
        case .codex:
            PinwheelKnotMark(size: size)
                .foregroundStyle(provider.tint)
        case .pi, .openCode:
            Image(systemName: provider.symbol)
                .font(.system(size: size * 0.72, weight: .bold))
                .foregroundStyle(provider.tint)
        }
    }
}

struct RadialBurstMark: View {
    let rays: Int
    let size: CGFloat

    var body: some View {
        ZStack {
            ForEach(0 ..< rays, id: \.self) { index in
                Capsule()
                    .frame(width: size * 0.14, height: size * 0.46)
                    .offset(y: -size * 0.26)
                    .rotationEffect(.degrees(Double(index) / Double(rays) * 360))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct PinwheelKnotMark: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            ForEach(0 ..< 6, id: \.self) { index in
                RoundedRectangle(cornerRadius: size * 0.09)
                    .frame(width: size * 0.16, height: size * 0.56)
                    .offset(x: size * 0.10, y: -size * 0.18)
                    .rotationEffect(.degrees(Double(index) * 60))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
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

private struct AgentChoicePill<Icon: View>: View {
    let title: String
    let tint: Color
    @ViewBuilder let icon: () -> Icon
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            icon()
            Text(title)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(AgentWorkspacePalette.subtle)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 11)
        .frame(height: 30)
        .background(Color.white.opacity(isHovered ? 0.13 : 0.08))
        .overlay { Capsule().stroke(Color.white.opacity(isHovered ? 0.22 : 0.13), lineWidth: 1) }
        .clipShape(Capsule())
        .contentShape(Capsule())
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

/// Codex-Desktop-style primary action: a circular teal arrow-up living inside
/// the composer card, with hover/pressed feedback and a dimmed-but-visible
/// disabled state.
private struct WorkspaceSendButton: View {
    let enabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 14, weight: .bold))
                .frame(width: 34, height: 34)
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
            .clipShape(Circle())
            .overlay {
                Circle().stroke(
                    enabled ? Color.white.opacity(isHovered ? 0.32 : 0.16) : AgentWorkspacePalette.hairline,
                    lineWidth: 1
                )
            }
            .shadow(
                color: enabled ? AgentWorkspacePalette.cyan.opacity(isHovered ? 0.30 : 0.16) : .clear,
                radius: isHovered ? 10 : 6,
                x: 0,
                y: 2
            )
            .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.55)
            .scaleEffect(configuration.isPressed ? 0.94 : (isHovered ? 1.04 : 1))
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

    // The composer input card is deliberately the brightest surface in the
    // workspace so the prompt area reads as the primary focus.
    private static let inputCardTop = Color(red: 0.128, green: 0.196, blue: 0.276)
    private static let inputCardBottom = Color(red: 0.088, green: 0.148, blue: 0.218)
    static let inputCardGradient = LinearGradient(colors: [inputCardTop, inputCardBottom], startPoint: .top, endPoint: .bottom)
    static let inputCardRim = Color.white.opacity(0.16)

    private static let sidebarTop = Color(red: 0.030, green: 0.056, blue: 0.088)
    private static let sidebarBottom = Color(red: 0.012, green: 0.026, blue: 0.046)
    static let sidebarGradient = LinearGradient(colors: [sidebarTop, sidebarBottom], startPoint: .top, endPoint: .bottom)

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
