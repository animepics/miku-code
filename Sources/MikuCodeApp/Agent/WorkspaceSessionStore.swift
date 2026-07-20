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
    private var isStarted = false

    init(
        repository: WorkspaceSessionsRepository = WorkspaceSessionsRepository(),
        initialTerminal: TerminalSessionModel? = nil,
        shell: String? = nil
    ) {
        self.repository = repository
        self.shell = shell
        if let initialTerminal {
            // Injected terminal (tests, previews): single deterministic thread.
            let entry = WorkspaceSessionEntry(terminal: initialTerminal)
            wire(entry)
            sessions = [entry]
            selectedID = entry.id
        } else if let index = repository.loadIndex() {
            restore(from: index)
        }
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
            terminal: terminal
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

    /// Remove a thread: stop its shell, delete its persisted terminal snapshot,
    /// and move the selection to a neighboring thread (or none).
    func deleteSession(_ id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let entry = sessions[index]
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
                    }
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
        sessions = index.sessions.map { persisted in
            let workingDirectory = persisted.workingDirectory.map {
                URL(fileURLWithPath: $0, isDirectory: true)
            }
            let terminal = TerminalSessionModel(
                persistence: repository.terminalPersistence(for: persisted.id),
                shell: shell,
                initialWorkingDirectory: workingDirectory?.path
            )
            let entry = WorkspaceSessionEntry(
                id: persisted.id,
                createdAt: persisted.createdAt,
                workingDirectory: workingDirectory,
                customTitle: persisted.customTitle,
                terminal: terminal
            )
            entry.agent.restoreTranscript(
                prompts: persisted.prompts.map {
                    AgentPrompt(
                        provider: AgentProvider(rawValue: $0.provider) ?? .codex,
                        approval: AgentApproval(rawValue: $0.approval) ?? .accept,
                        text: $0.text
                    )
                },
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
}

extension WorkspaceSessionStore: PresentationTerminalLifecycle {
    /// Lazy start: only the selected thread's shell launches when the workspace
    /// opens; other threads start when the user switches to them.
    func start() {
        isStarted = true
        selected?.terminal.start()
    }

    func stop() {
        isStarted = false
        sessions.forEach { $0.terminal.stop() }
        persist()
    }
}
