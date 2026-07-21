import SwiftUI

@MainActor
struct AgentWorkspaceView: View {
    @ObservedObject var sessionStore: WorkspaceSessionStore
    let selected: WorkspaceSessionEntry?
    let terminalFocusRequestID: Int
    let onTerminalFocus: () -> Void
    let rendererPolicy: TerminalRendererPolicy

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
                        rendererPolicy: rendererPolicy,
                        onNewThread: createThread,
                        onChangeFolder: { changeFolder(for: selected) }
                    )
                    .id(selected.id)
                } else {
                    NewThreadPane(store: sessionStore)
                }
            }
            .background(AgentWorkspacePalette.surfaceGradient)
            .clipShape(SpeechBubbleShape())
            .overlay { SpeechBubbleShape().stroke(AgentWorkspacePalette.rimGradient, lineWidth: 1) }
            .shadow(color: .black.opacity(0.25), radius: 10, x: 0, y: 4)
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

    private func changeFolder(for entry: WorkspaceSessionEntry) {
        guard let picked = WorkspaceFolderPicker.choose() else { return }
        sessionStore.changeWorkingDirectory(picked, for: entry.id)
    }

}

/// The conversation + composer + embedded terminal for one selected thread.
@MainActor
private struct SessionContentView: View {
    @ObservedObject var entry: WorkspaceSessionEntry
    @ObservedObject var terminalSession: TerminalSessionModel
    @ObservedObject var workspace: AgentWorkspaceModel
    let workspaceHeight: CGFloat
    let terminalFocusRequestID: Int
    let onTerminalFocus: () -> Void
    let rendererPolicy: TerminalRendererPolicy
    let onNewThread: () -> Void
    let onChangeFolder: () -> Void
    @FocusState private var isPromptFocused: Bool
    private static let conversationBottomAnchor = "conversation-bottom"
    // User-dragged terminal height; nil falls back to the workspace-derived
    // default. The base height is pinned at drag start so the live resize
    // tracks the cursor instead of compounding per-frame deltas.
    @State private var terminalHeightOverride: CGFloat?
    @State private var terminalDragBaseHeight: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            header
            conversation
            composer
            if workspace.isTerminalPresented {
                embeddedTerminal(
                    height: AgentWorkspaceLayout.clampedTerminalHeight(
                        terminalHeightOverride ?? AgentWorkspaceLayout.terminalHeight(for: workspaceHeight),
                        workspaceHeight: workspaceHeight
                    )
                )
            }
        }
        .onAppear { isPromptFocused = true }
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
        }
        .padding(.leading, 18)
        .padding(.trailing, 18 + AgentWorkspaceLayout.bubbleTailInset)
        .frame(height: AgentWorkspaceLayout.headerHeight)
        .background(AgentWorkspacePalette.headerGradient)
        .overlay(alignment: .bottom) {
            Rectangle().fill(AgentWorkspacePalette.hairline).frame(height: 1)
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                conversationContent
            }
            .frame(maxHeight: .infinity)
            .onChange(of: scrollSignal) { _, _ in
                scrollToBottom(proxy: proxy)
            }
            .onChange(of: workspace.runLifecycle) { _, _ in
                scrollToBottom(proxy: proxy)
            }
            .onAppear {
                scrollToBottom(proxy: proxy, animated: false)
            }
        }
    }

    /// Combines transcript length with the last item's content length so
    /// streaming text growth (which mutates the last element in place rather
    /// than appending) still triggers a scroll.
    private var scrollSignal: Int {
        workspace.transcript.count &* 131_071 &+ lastItemContentLength
    }

    private var lastItemContentLength: Int {
        switch workspace.transcript.last {
        case let .prompt(prompt): prompt.text.count
        case let .assistant(message): message.text.count
        case let .tool(event): event.detail?.count ?? 0
        case let .notice(notice): notice.text.count
        case .none: 0
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool = true) {
        guard animated else {
            proxy.scrollTo(Self.conversationBottomAnchor, anchor: .bottom)
            return
        }
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo(Self.conversationBottomAnchor, anchor: .bottom)
        }
    }

    private var conversationContent: some View {
            VStack(alignment: .leading, spacing: 14) {
                if workspace.transcript.isEmpty {
                    VStack(spacing: 18) {
                        WorkspaceWelcome()
                        Button(action: onNewThread) {
                            Label("New thread", systemImage: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AgentWorkspacePalette.cyan)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(AgentWorkspacePalette.cyan.opacity(0.12))
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(AgentWorkspacePalette.cyan.opacity(0.30), lineWidth: 1)
                        }
                        .accessibilityLabel("Start a new thread")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 96)
                } else {
                    let runningPromptID = workspace.runLifecycle == .running
                        ? workspace.submittedPrompts.last?.id
                        : nil
                    ForEach(workspace.transcript) { item in
                        switch item {
                        case let .prompt(prompt):
                            AgentPromptCard(
                                prompt: prompt,
                                status: prompt.id == runningPromptID ? "running" : "sent"
                            )
                        case let .assistant(message):
                            AssistantMessageCard(message: message)
                        case let .tool(event):
                            ToolEventRow(event: event)
                        case let .notice(notice):
                            RunNoticeRow(notice: notice)
                        }
                    }
                    if workspace.runLifecycle == .running {
                        AgentActivityIndicator(label: runActivityLabel)
                            .padding(.top, 2)
                    }
                }
                if let error = workspace.submissionError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AgentWorkspacePalette.error)
                }
                // Zero-height anchor the auto-scroll targets; keeps the scroll
                // target stable regardless of which transcript row last mutated.
                Color.clear
                    .frame(height: 1)
                    .id(Self.conversationBottomAnchor)
            }
            .frame(maxWidth: AgentWorkspaceLayout.contentColumnWidth, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.bottom, 26)
            // Center the conversation column so it lines up with the composer.
            .frame(maxWidth: .infinity, alignment: .top)
    }

    /// "Thinking" until the current run produces its first visible output
    /// (assistant text or a tool call), then "working" while it continues.
    private var runActivityLabel: String {
        let provider = workspace.submittedPrompts.last?.provider.title ?? "The agent"
        guard let promptIndex = workspace.transcript.lastIndex(where: { item in
            if case .prompt = item { return true }
            return false
        }) else {
            return "\(provider) is thinking…"
        }
        let hasVisibleOutput = workspace.transcript[workspace.transcript.index(after: promptIndex)...]
            .contains { item in
                switch item {
                case .assistant, .tool: true
                case .prompt, .notice: false
                }
            }
        return hasVisibleOutput ? "\(provider) is working…" : "\(provider) is thinking…"
    }

    /// Codex-Desktop-style composer: one elevated bright input card holding the
    /// multi-line prompt on top and, on a single row beneath it, the provider
    /// and approval selectors on the left with a circular send on the right.
    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            contextBar
            composerCard
        }
        .frame(maxWidth: AgentWorkspaceLayout.contentColumnWidth)
        // Center the card on the same axis as the conversation column.
        .frame(maxWidth: .infinity)
        .padding(.leading, 18)
        .padding(.trailing, 18 + AgentWorkspaceLayout.bubbleTailInset)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .animation(.easeOut(duration: 0.15), value: isPromptFocused)
        .task(id: entry.workingDirectory) {
            gitBranch = Self.gitBranch(at: entry.workingDirectory)
        }
    }

    /// Codex-Desktop-style context row above the input: the thread's folder
    /// (click to change), the local environment badge, and the git branch.
    private var contextBar: some View {
        HStack(spacing: 10) {
            Button(action: onChangeFolder) {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 10, weight: .semibold))
                    Text(entry.abbreviatedWorkingDirectory ?? "Choose folder…")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.head)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(AgentWorkspacePalette.subtle)
                }
                .foregroundStyle(AgentWorkspacePalette.muted)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .disabled(workspace.runLifecycle == .running)
            .help("Change this thread's working folder")
            .accessibilityLabel("Change working folder")

            HStack(spacing: 5) {
                Circle()
                    .fill(AgentWorkspacePalette.live)
                    .frame(width: 5, height: 5)
                Text("Local")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(AgentWorkspacePalette.subtle)

            if let gitBranch {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 9, weight: .semibold))
                    Text(gitBranch)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                }
                .foregroundStyle(AgentWorkspacePalette.subtle)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Reads the current git branch from `.git/HEAD` without spawning a process.
    /// Handles worktree-style `.git` files (`gitdir: <path>`); detached HEADs
    /// show the short commit hash.
    static func gitBranch(at directory: URL?) -> String? {
        guard let directory else { return nil }
        var gitDir = directory.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: gitDir.path, isDirectory: &isDirectory) else {
            return nil
        }
        if !isDirectory.boolValue {
            guard let contents = try? String(contentsOf: gitDir, encoding: .utf8),
                  let path = contents.split(separator: "\n").first?
                      .replacingOccurrences(of: "gitdir:", with: "")
                      .trimmingCharacters(in: .whitespaces) else { return nil }
            gitDir = URL(fileURLWithPath: path, relativeTo: directory).standardizedFileURL
        }
        guard let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if head.hasPrefix("ref: refs/heads/") {
            return String(head.dropFirst("ref: refs/heads/".count))
        }
        return String(head.prefix(7))
    }

    private var composerCard: some View {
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
                WorkspaceComposerButton(
                    action: composerAction(for: workspace.runLifecycle, canSubmit: canSubmit),
                    onSend: submit,
                    onStop: workspace.cancelRun
                )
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
                        ? AgentWorkspacePalette.cyan.opacity(0.35)
                        : AgentWorkspacePalette.inputCardRim,
                    lineWidth: 1
                )
        }
        .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)
    }

    @State private var gitBranch: String?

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
        // VS-Code-style bottom panel: the divider is also the resize handle.
        // Drag it vertically to resize; dragging below the close threshold
        // dismisses the panel, and press-and-hold still closes it in place.
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("❯")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(AgentWorkspacePalette.cyan)
                Text("TERMINAL")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(AgentWorkspacePalette.subtle)
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 1)
                Text("DRAG TO RESIZE · HOLD TO CLOSE")
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .tracking(1.0)
                    .foregroundStyle(AgentWorkspacePalette.subtle.opacity(0.7))
            }
            .padding(.leading, 14)
            .padding(.trailing, 14 + AgentWorkspaceLayout.bubbleTailInset)
            .frame(height: 24)
            .background(AgentWorkspacePalette.headerGradient)
            .contentShape(Rectangle())
            .onHover { isHovering in
                if isHovering {
                    NSCursor.resizeUpDown.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
            .gesture(terminalResizeGesture(currentHeight: height))
            .onLongPressGesture(minimumDuration: 0.5) {
                closeTerminal()
            }
            .help("Drag to resize; drag below the panel or press and hold to close")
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
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func terminalResizeGesture(currentHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let base = terminalDragBaseHeight ?? currentHeight
                terminalDragBaseHeight = base
                terminalHeightOverride = AgentWorkspaceLayout.resizedTerminalHeight(
                    base: base,
                    dragTranslation: value.translation.height,
                    workspaceHeight: workspaceHeight
                )
            }
            .onEnded { value in
                let base = terminalDragBaseHeight ?? currentHeight
                terminalDragBaseHeight = nil
                if AgentWorkspaceLayout.terminalDragShouldClose(
                    base: base,
                    dragTranslation: value.translation.height
                ) {
                    closeTerminal()
                }
            }
    }

    private func closeTerminal() {
        withAnimation(.easeOut(duration: 0.18)) {
            workspace.isTerminalPresented = false
        }
        terminalHeightOverride = nil
        terminalDragBaseHeight = nil
        isPromptFocused = true
    }

    private var canSubmit: Bool {
        workspace.provider.supportsApproval
            && workspace.isRunGateOpen
            && !workspace.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        guard canSubmit else { return }
        // The run streams into the main transcript; the composer keeps focus and
        // the auxiliary terminal stays exactly as the user left it.
        workspace.submit(workingDirectory: entry.workingDirectory)
        isPromptFocused = true
    }
}

enum AgentWorkspaceLayout {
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
    // Bounds for the drag-resizable bottom terminal. Dragging the divider so
    // the panel would shrink under the close threshold dismisses it instead of
    // pinning it at the minimum.
    static let terminalMinHeight: CGFloat = 90
    static let terminalCloseThreshold: CGFloat = 56

    static func terminalHeight(for workspaceHeight: CGFloat) -> CGFloat {
        min(280, max(116, workspaceHeight * 0.34))
    }

    static func maximumTerminalHeight(for workspaceHeight: CGFloat) -> CGFloat {
        max(terminalMinHeight, workspaceHeight * 0.6)
    }

    static func clampedTerminalHeight(_ height: CGFloat, workspaceHeight: CGFloat) -> CGFloat {
        min(maximumTerminalHeight(for: workspaceHeight), max(terminalMinHeight, height))
    }

    /// The divider sits above the panel, so dragging down (positive translation)
    /// shrinks it. The live height clamps to the panel bounds; closing is
    /// decided separately from the unclamped value at drag end.
    static func resizedTerminalHeight(
        base: CGFloat,
        dragTranslation: CGFloat,
        workspaceHeight: CGFloat
    ) -> CGFloat {
        clampedTerminalHeight(base - dragTranslation, workspaceHeight: workspaceHeight)
    }

    static func terminalDragShouldClose(base: CGFloat, dragTranslation: CGFloat) -> Bool {
        base - dragTranslation < terminalCloseThreshold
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
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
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
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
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
                            isSelected: entry.id == store.selectedID,
                            select: { store.select(entry.id) },
                            rename: { store.renameSession(entry.id, to: $0) },
                            delete: { store.deleteSession(entry.id) }
                        )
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
            Rectangle()
                .fill(AgentWorkspacePalette.hairline)
                .frame(width: 1)
                .allowsHitTesting(false)
        }
        .accessibilityLabel("Sessions")
    }
}

private struct SessionRow: View {
    @ObservedObject var agent: AgentWorkspaceModel
    @ObservedObject var entry: WorkspaceSessionEntry
    let isSelected: Bool
    let select: () -> Void
    let rename: (String) -> Void
    let delete: () -> Void
    @State private var isHovered = false
    @State private var isRenaming = false
    @State private var draftTitle = ""
    @State private var isConfirmingDelete = false
    @FocusState private var isRenameFieldFocused: Bool

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 3) {
                if isRenaming {
                    TextField("Thread name", text: $draftTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .focused($isRenameFieldFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { isRenaming = false }
                        .onChange(of: isRenameFieldFocused) { _, focused in
                            if !focused, isRenaming { commitRename() }
                        }
                } else {
                    Text(entry.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .white : AgentWorkspacePalette.muted)
                        .lineLimit(1)
                }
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
        .contextMenu {
            Button("Rename…") { beginRename() }
            Divider()
            Button("Delete", role: .destructive) { isConfirmingDelete = true }
        }
        .confirmationDialog(
            "Delete “\(entry.title)”?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Thread", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The thread's transcript and terminal history will be removed.")
        }
        .accessibilityLabel("Session \(entry.title)")
    }

    private func beginRename() {
        draftTitle = entry.title
        isRenaming = true
        isRenameFieldFocused = true
    }

    private func commitRename() {
        isRenaming = false
        rename(draftTitle)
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
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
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
                .textSelection(.enabled)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AgentWorkspacePalette.message)
        .overlay(alignment: .leading) {
            Rectangle().fill(prompt.provider.tint).frame(width: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: AgentWorkspacePalette.cardRadius))
    }
}

/// Live "thinking/working" pulse shown while a run streams: three dots breathe
/// in sequence next to the status label. Falls back to a static indicator when
/// Reduce Motion is on.
private struct AgentActivityIndicator: View {
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(0 ..< 3, id: \.self) { index in
                    Circle()
                        .fill(AgentWorkspacePalette.cyan)
                        .frame(width: 4, height: 4)
                        .opacity(reduceMotion ? 0.85 : (isPulsing ? 1.0 : 0.25))
                        .animation(
                            reduceMotion
                                ? nil
                                : .easeInOut(duration: 0.45)
                                    .repeatForever(autoreverses: true)
                                    .delay(Double(index) * 0.15),
                            value: isPulsing
                        )
                }
            }
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AgentWorkspacePalette.muted)
        }
        .onAppear {
            guard !reduceMotion else { return }
            isPulsing = true
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// A streamed agent reply rendered as conversation text in the main view.
private struct AssistantMessageCard: View {
    let message: AgentAssistantMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                ProviderMark(provider: message.provider, size: 12)
                Text(message.provider.title.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(message.provider.tint)
            }
            assistantText
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(AgentWorkspacePalette.muted)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.035))
        .overlay(alignment: .leading) {
            Rectangle().fill(AgentWorkspacePalette.hairline).frame(width: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: AgentWorkspacePalette.cardRadius))
        .accessibilityLabel("\(message.provider.title) reply")
    }

    /// Raw agent output must not be treated as a localization key: that
    /// mangles multi-paragraph markdown and misinterprets literal `%`/`{`
    /// characters. Render inline markdown and fall back to verbatim text.
    private var assistantText: Text {
        if let attributed = try? AttributedString(
            markdown: message.text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(verbatim: message.text)
    }
}

/// A compact one-line row for a tool call; file-modifying tools read as code
/// changes (pencil icon, cyan tint).
private struct ToolEventRow: View {
    let event: AgentToolEvent

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: event.isCodeChange ? "pencil.line" : "wrench.and.screwdriver.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(event.isCodeChange ? AgentWorkspacePalette.cyan : AgentWorkspacePalette.subtle)
            Text(event.name)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(event.isCodeChange ? AgentWorkspacePalette.cyan : AgentWorkspacePalette.muted)
            if let detail = event.detail {
                Text(detail)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(AgentWorkspacePalette.subtle)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: AgentWorkspacePalette.controlRadius))
        .accessibilityLabel(
            event.isCodeChange ? "Code change: \(event.name)" : "Tool call: \(event.name)"
        )
    }
}

private struct RunNoticeRow: View {
    let notice: AgentRunNotice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: notice.isError ? "exclamationmark.circle" : "info.circle")
                .font(.system(size: 11, weight: .medium))
            // Error notices carry CLI diagnostics the user needs to copy out
            // (version mismatches, denied tools), so the text is selectable.
            Text(notice.text)
                .font(.system(size: 11, weight: .medium))
                .textSelection(.enabled)
        }
        .foregroundStyle(notice.isError ? AgentWorkspacePalette.error : AgentWorkspacePalette.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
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
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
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
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.white.opacity(isHovered ? 0.22 : 0.10), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

/// The composer's primary button: send (idle) or stop (running). Pure so the
/// send-vs-stop decision is unit-testable without instantiating SwiftUI.
enum ComposerAction: Equatable {
    case send(enabled: Bool)
    case stop
}

/// While a run is in flight `canSubmit` is already false (the run gate is
/// closed), so the button must switch to stop independently of it; stop stays
/// enabled for the whole run so the user can always cancel.
func composerAction(for runLifecycle: AgentWorkspaceModel.RunLifecycle, canSubmit: Bool) -> ComposerAction {
    runLifecycle == .running ? .stop : .send(enabled: canSubmit)
}

/// Codex-Desktop-style primary action: a circular teal arrow-up living inside
/// the composer card, with hover/pressed feedback and a dimmed-but-visible
/// disabled state. Switches to a stop button while the agent run is active.
private struct WorkspaceComposerButton: View {
    let action: ComposerAction
    let onSend: () -> Void
    let onStop: () -> Void
    @State private var isHovered = false

    var body: some View {
        switch action {
        case let .send(enabled):
            Button(action: onSend) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(WorkspaceSendButtonStyle(enabled: enabled, isHovered: isHovered))
            .disabled(!enabled)
            .onHover { isHovered = enabled && $0 }
            .accessibilityLabel("Start coding session")
        case .stop:
            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(WorkspaceSendButtonStyle(enabled: true, isHovered: isHovered))
            .onHover { isHovered = $0 }
            .accessibilityLabel("Stop the agent run")
        }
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
                    enabled ? Color.white.opacity(isHovered ? 0.28 : 0.14) : AgentWorkspacePalette.hairline,
                    lineWidth: 1
                )
            }
            .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.55)
            .scaleEffect(configuration.isPressed ? 0.94 : (isHovered ? 1.04 : 1))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.16), value: isHovered)
    }
}

private enum AgentWorkspacePalette {
    // Compact radius family: flat, professional shadcn-dark proportions.
    static let controlRadius: CGFloat = 6
    static let cardRadius: CGFloat = 8
    static let surfaceRadius: CGFloat = 10

    // Flat surfaces in one dark-navy family. The historical *Gradient names are
    // kept so call sites stay stable; each is now a single solid color.
    static let surfaceGradient = Color(red: 0.039, green: 0.067, blue: 0.110)
    static let headerGradient = Color(red: 0.055, green: 0.090, blue: 0.135)
    static let composerGradient = Color(red: 0.055, green: 0.090, blue: 0.135)
    // The composer input card stays the brightest surface in the workspace so
    // the prompt area reads as the primary focus.
    static let inputCardGradient = Color(red: 0.118, green: 0.165, blue: 0.224)
    static let inputCardRim = Color.white.opacity(0.10)
    static let sidebarGradient = Color(red: 0.028, green: 0.048, blue: 0.078)

    static let input = Color(red: 0.018, green: 0.046, blue: 0.080)
    static let terminal = Color(red: 0.012, green: 0.028, blue: 0.050)
    static let message = Color(red: 0.084, green: 0.174, blue: 0.258).opacity(0.20)
    static let control = Color.white.opacity(0.07)
    static let controlHover = Color.white.opacity(0.12)

    // Single subtle bubble outline; no gradient rim.
    static let rimGradient = Color.white.opacity(0.12)

    // Crisp 1px separations share one divider tone; strokes one border tone.
    static let hairline = Color.white.opacity(0.08)
    static let composerRim = Color.white.opacity(0.10)
    static let muted = Color(red: 0.800, green: 0.890, blue: 0.970).opacity(0.86)
    static let subtle = Color(red: 0.620, green: 0.750, blue: 0.860).opacity(0.68)
    static let cyan = Color(red: 0.360, green: 0.820, blue: 1.000)
    static let live = Color(red: 0.390, green: 0.920, blue: 0.740)

    static let sendGradient = Color(red: 0.320, green: 0.760, blue: 0.950)
    static let sendText = Color(red: 0.008, green: 0.048, blue: 0.086)
    static let sendDisabledText = Color.white.opacity(0.38)
    static let logoBackground = Color(red: 0.070, green: 0.180, blue: 0.270)
    static let error = Color(red: 1.000, green: 0.500, blue: 0.500)
}
