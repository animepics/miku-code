import Foundation

/// One workspace thread: an agent transcript bound to its own local terminal,
/// so switching sessions swaps both together (codex-desktop style threads).
@MainActor
final class WorkspaceSessionEntry: ObservableObject, Identifiable {
    let id: UUID
    let createdAt: Date
    /// Thread-specific working directory; nil uses the app default (~/Desktop).
    @Published private(set) var workingDirectory: URL?
    /// User-chosen thread name; nil falls back to the first prompt's first line.
    @Published private(set) var customTitle: String?
    let terminal: TerminalSessionModel
    let agent: AgentWorkspaceModel

    func updateWorkingDirectory(_ url: URL) {
        workingDirectory = url
    }

    func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        customTitle = trimmed.isEmpty ? nil : String(trimmed.prefix(64))
    }

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        workingDirectory: URL? = nil,
        customTitle: String? = nil,
        terminal: TerminalSessionModel,
        agent: AgentWorkspaceModel = AgentWorkspaceModel()
    ) {
        self.id = id
        self.createdAt = createdAt
        self.workingDirectory = workingDirectory
        self.customTitle = customTitle
        self.terminal = terminal
        self.agent = agent
    }

    var title: String {
        if let customTitle { return customTitle }
        guard let first = agent.submittedPrompts.first else { return "New thread" }
        let line = first.text.split(separator: "\n").first.map(String.init) ?? first.text
        return String(line.prefix(48))
    }

    var abbreviatedWorkingDirectory: String? {
        guard let workingDirectory else { return nil }
        return (workingDirectory.path as NSString).abbreviatingWithTildeInPath
    }
}

/// Owns the workspace's session threads and persists them across app restarts.
/// The presentation state machine drives terminal lifecycles through this
/// store: opening the workspace starts the selected thread's shell lazily,
/// switching threads starts the newly selected one, and closing stops them all
/// (saving each terminal's snapshot).
@MainActor
final class WorkspaceSessionStore: ObservableObject {
    @Published private(set) var sessions: [WorkspaceSessionEntry] = []
    @Published private(set) var selectedID: UUID?
    /// Last folder the user picked; preselected for the next thread.
    @Published private(set) var defaultWorkingDirectory: URL?
    private let repository: WorkspaceSessionsRepository
    private let shell: String?
    private let makeAgent: () -> AgentWorkspaceModel
    private var isStarted = false

    init(
        repository: WorkspaceSessionsRepository = WorkspaceSessionsRepository(),
        initialTerminal: TerminalSessionModel? = nil,
        shell: String? = nil,
        makeAgent: @escaping () -> AgentWorkspaceModel = { AgentWorkspaceModel() }
    ) {
        self.repository = repository
        self.shell = shell
        self.makeAgent = makeAgent
        if let initialTerminal {
            // Injected terminal (tests, previews): single deterministic thread.
            let entry = WorkspaceSessionEntry(terminal: initialTerminal, agent: makeAgent())
            wire(entry)
            sessions = [entry]
            selectedID = entry.id
        } else if let index = repository.loadIndex() {
            restore(from: index)
        }
        // New threads should never run "nowhere": until the user picks a folder,
        // ~/Desktop is the working directory, mirroring the terminal's default.
        if defaultWorkingDirectory == nil {
            defaultWorkingDirectory = Self.desktopDirectory
        }
    }

    private static var desktopDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
    }

    var selected: WorkspaceSessionEntry? {
        sessions.first { $0.id == selectedID }
    }

    @discardableResult
    func createSession(workingDirectory: URL? = nil) -> WorkspaceSessionEntry {
        let id = UUID()
        let directory = workingDirectory ?? defaultWorkingDirectory
        let terminal = TerminalSessionModel(
            persistence: repository.terminalPersistence(for: id),
            shell: shell,
            initialWorkingDirectory: directory?.path
        )
        let entry = WorkspaceSessionEntry(
            id: id,
            workingDirectory: directory,
            terminal: terminal,
            agent: makeAgent()
        )
        wire(entry)
        sessions.append(entry)
        selectedID = entry.id
        if let directory {
            defaultWorkingDirectory = directory
        }
        if isStarted {
            entry.terminal.start()
        }
        persist()
        return entry
    }

    func select(_ id: UUID) {
        guard let entry = sessions.first(where: { $0.id == id }) else { return }
        selectedID = id
        if isStarted {
            entry.terminal.start()
        }
        persist()
    }

    func setDefaultWorkingDirectory(_ url: URL) {
        defaultWorkingDirectory = url
        persist()
    }

    /// Change a thread's working directory. The new folder is persisted, becomes
    /// the default for the next thread, and — when the thread's shell is running
    /// and no agent run is in flight — the live shell is moved there with `cd`
    /// so the next run actually executes in the chosen folder.
    func changeWorkingDirectory(_ url: URL, for id: UUID) {
        guard let entry = sessions.first(where: { $0.id == id }) else { return }
        entry.updateWorkingDirectory(url)
        defaultWorkingDirectory = url
        if entry.terminal.isRunning, entry.agent.isRunGateOpen {
            let quoted = "'\(url.path.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
            _ = entry.terminal.submitAgentCommand("cd \(quoted)")
        }
        persist()
    }

    func renameSession(_ id: UUID, to name: String) {
        guard let entry = sessions.first(where: { $0.id == id }) else { return }
        entry.rename(name)
        persist()
    }

    /// Remove a thread: stop its agent run and shell, delete its persisted
    /// terminal snapshot, and move the selection to a neighboring thread (or
    /// none). Cancelling the run matters: a released model cannot kill its
    /// subprocess, so skipping this would leave the agent running invisibly.
    func deleteSession(_ id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let entry = sessions[index]
        entry.agent.cancelRun()
        entry.terminal.stop()
        repository.deleteTerminalSnapshot(for: id)
        sessions.remove(at: index)
        if selectedID == id {
            let neighbor = index < sessions.count ? sessions[index] : sessions.last
            selectedID = neighbor?.id
            if isStarted, let neighbor {
                neighbor.terminal.start()
            }
        }
        persist()
    }

    func persist() {
        let index = PersistedWorkspaceSessionIndex(
            selectedID: selectedID,
            defaultWorkingDirectory: defaultWorkingDirectory?.path,
            sessions: sessions.map { entry in
                PersistedWorkspaceSession(
                    id: entry.id,
                    createdAt: entry.createdAt,
                    workingDirectory: entry.workingDirectory?.path,
                    customTitle: entry.customTitle,
                    provider: entry.agent.provider.rawValue,
                    approval: entry.agent.approval.rawValue,
                    prompts: entry.agent.submittedPrompts.map {
                        PersistedWorkspacePrompt(
                            provider: $0.provider.rawValue,
                            approval: $0.approval.rawValue,
                            text: $0.text
                        )
                    },
                    transcript: entry.agent.transcript.map(Self.persistedItem)
                )
            }
        )
        do {
            try repository.save(index)
        } catch {
            FileHandle.standardError.write(
                Data("[miku] Workspace sessions save failed: \(error)\n".utf8)
            )
        }
    }

    private func restore(from index: PersistedWorkspaceSessionIndex) {
        defaultWorkingDirectory = index.defaultWorkingDirectory.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        let fallbackDirectory = defaultWorkingDirectory ?? Self.desktopDirectory
        sessions = index.sessions.map { persisted in
            // Threads persisted before the Desktop default get it on restore so
            // no thread runs without a working directory.
            let workingDirectory = persisted.workingDirectory.map {
                URL(fileURLWithPath: $0, isDirectory: true)
            } ?? fallbackDirectory
            let terminal = TerminalSessionModel(
                persistence: repository.terminalPersistence(for: persisted.id),
                shell: shell,
                initialWorkingDirectory: workingDirectory.path
            )
            let entry = WorkspaceSessionEntry(
                id: persisted.id,
                createdAt: persisted.createdAt,
                workingDirectory: workingDirectory,
                customTitle: persisted.customTitle,
                terminal: terminal,
                agent: makeAgent()
            )
            let items: [AgentTranscriptItem] = if let transcript = persisted.transcript {
                transcript.compactMap(Self.transcriptItem)
            } else {
                // Pre-transcript index files only recorded the prompts.
                persisted.prompts.map {
                    .prompt(AgentPrompt(
                        provider: AgentProvider(rawValue: $0.provider) ?? .codex,
                        approval: AgentApproval(rawValue: $0.approval) ?? .accept,
                        text: $0.text
                    ))
                }
            }
            entry.agent.restoreTranscript(
                items: items,
                provider: AgentProvider(rawValue: persisted.provider) ?? .codex,
                approval: AgentApproval(rawValue: persisted.approval) ?? .accept
            )
            wire(entry)
            return entry
        }
        if let selected = index.selectedID, sessions.contains(where: { $0.id == selected }) {
            selectedID = selected
        } else {
            selectedID = sessions.first?.id
        }
    }

    private func wire(_ entry: WorkspaceSessionEntry) {
        entry.agent.onTranscriptChanged = { [weak self] in
            self?.persist()
        }
    }

    private static func persistedItem(_ item: AgentTranscriptItem) -> PersistedWorkspaceTranscriptItem {
        switch item {
        case let .prompt(prompt):
            PersistedWorkspaceTranscriptItem(
                kind: "prompt",
                provider: prompt.provider.rawValue,
                approval: prompt.approval.rawValue,
                text: prompt.text
            )
        case let .assistant(message):
            PersistedWorkspaceTranscriptItem(
                kind: "assistant",
                provider: message.provider.rawValue,
                text: message.text
            )
        case let .tool(event):
            PersistedWorkspaceTranscriptItem(kind: "tool", name: event.name, detail: event.detail)
        case let .notice(notice):
            PersistedWorkspaceTranscriptItem(kind: "notice", text: notice.text, isError: notice.isError)
        }
    }

    private static func transcriptItem(_ item: PersistedWorkspaceTranscriptItem) -> AgentTranscriptItem? {
        switch item.kind {
        case "prompt":
            .prompt(AgentPrompt(
                provider: AgentProvider(rawValue: item.provider ?? "") ?? .codex,
                approval: AgentApproval(rawValue: item.approval ?? "") ?? .accept,
                text: item.text ?? ""
            ))
        case "assistant":
            .assistant(AgentAssistantMessage(
                provider: AgentProvider(rawValue: item.provider ?? "") ?? .codex,
                text: item.text ?? ""
            ))
        case "tool":
            .tool(AgentToolEvent(name: item.name ?? "tool", detail: item.detail))
        case "notice":
            .notice(AgentRunNotice(text: item.text ?? "", isError: item.isError ?? false))
        default:
            nil
        }
    }
}

extension WorkspaceSessionStore: PresentationTerminalLifecycle {
    /// Lazy start: only the selected thread's shell launches when the workspace
    /// opens; other threads start when the user switches to them.
    func start() {
        isStarted = true
        selected?.terminal.start()
    }

    /// Closing the workspace stops the shells (saving their snapshots) but
    /// deliberately keeps agent runs alive: the models stay resident, so a run
    /// keeps streaming into its transcript and the result is waiting when the
    /// workspace reopens.
    func stop() {
        isStarted = false
        sessions.forEach { $0.terminal.stop() }
        persist()
    }

    /// App termination: additionally cancel active agent runs — once the app
    /// exits nothing can observe or stop those subprocesses.
    func terminate() {
        sessions.forEach { $0.agent.cancelRun() }
        stop()
    }
}
