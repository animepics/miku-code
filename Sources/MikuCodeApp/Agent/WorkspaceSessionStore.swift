import Foundation

/// One workspace thread: an agent transcript bound to its own local terminal,
/// so switching sessions swaps both together (codex-desktop style threads).
@MainActor
final class WorkspaceSessionEntry: ObservableObject, Identifiable {
    let id = UUID()
    let createdAt: Date
    let terminal: TerminalSessionModel
    let agent: AgentWorkspaceModel

    init(
        terminal: TerminalSessionModel,
        agent: AgentWorkspaceModel = AgentWorkspaceModel(),
        createdAt: Date = Date()
    ) {
        self.terminal = terminal
        self.agent = agent
        self.createdAt = createdAt
    }

    var title: String {
        guard let first = agent.submittedPrompts.first else { return "New session" }
        let line = first.text.split(separator: "\n").first.map(String.init) ?? first.text
        return String(line.prefix(48))
    }
}

/// Owns the workspace's session threads. The presentation state machine drives
/// terminal lifecycles through this store: opening the workspace starts every
/// session's shell, closing stops them, and sessions created while the
/// workspace is presented start immediately.
@MainActor
final class WorkspaceSessionStore: ObservableObject {
    @Published private(set) var sessions: [WorkspaceSessionEntry]
    @Published private(set) var selectedID: UUID
    private var isStarted = false

    init(initialTerminal: TerminalSessionModel) {
        let entry = WorkspaceSessionEntry(terminal: initialTerminal)
        sessions = [entry]
        selectedID = entry.id
    }

    var selected: WorkspaceSessionEntry {
        sessions.first { $0.id == selectedID } ?? sessions[0]
    }

    @discardableResult
    func createSession() -> WorkspaceSessionEntry {
        let entry = WorkspaceSessionEntry(terminal: TerminalSessionModel())
        sessions.append(entry)
        selectedID = entry.id
        if isStarted {
            entry.terminal.start()
        }
        return entry
    }

    func select(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }
}

extension WorkspaceSessionStore: PresentationTerminalLifecycle {
    func start() {
        isStarted = true
        sessions.forEach { $0.terminal.start() }
    }

    func stop() {
        isStarted = false
        sessions.forEach { $0.terminal.stop() }
    }
}
