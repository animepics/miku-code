import Foundation

/// Codable shape of one persisted workspace thread. The terminal's display
/// snapshot is stored separately per session (see `terminalPersistence(for:)`)
/// so the index stays small and cheap to rewrite.
struct PersistedWorkspaceSession: Codable, Equatable {
    let id: UUID
    let createdAt: Date
    let workingDirectory: String?
    /// Optional user-chosen name; decodes as nil from pre-rename index files.
    let customTitle: String?
    let provider: String
    let approval: String
    let prompts: [PersistedWorkspacePrompt]
    /// Full conversation (prompts, assistant messages, tool events); decodes as
    /// nil from pre-transcript index files, which then restore from `prompts`.
    let transcript: [PersistedWorkspaceTranscriptItem]?
}

struct PersistedWorkspacePrompt: Codable, Equatable {
    let provider: String
    let approval: String
    let text: String
}

struct PersistedWorkspaceTranscriptItem: Codable, Equatable {
    let kind: String
    let provider: String?
    let approval: String?
    let text: String?
    let name: String?
    let detail: String?
    let isError: Bool?

    init(
        kind: String,
        provider: String? = nil,
        approval: String? = nil,
        text: String? = nil,
        name: String? = nil,
        detail: String? = nil,
        isError: Bool? = nil
    ) {
        self.kind = kind
        self.provider = provider
        self.approval = approval
        self.text = text
        self.name = name
        self.detail = detail
        self.isError = isError
    }
}

struct PersistedWorkspaceSessionIndex: Codable, Equatable {
    let schemaVersion: Int
    let selectedID: UUID?
    let defaultWorkingDirectory: String?
    let sessions: [PersistedWorkspaceSession]

    init(
        selectedID: UUID?,
        defaultWorkingDirectory: String?,
        sessions: [PersistedWorkspaceSession]
    ) {
        schemaVersion = 1
        self.selectedID = selectedID
        self.defaultWorkingDirectory = defaultWorkingDirectory
        self.sessions = sessions
    }
}

/// Stores workspace threads under Application Support so sessions survive app
/// restarts (codex-desktop style): one `index.json` with thread metadata plus
/// one terminal snapshot file per thread.
struct WorkspaceSessionsRepository: Sendable {
    private static let maximumEncodedIndexSize = 4 * 1024 * 1024

    private let directoryURL: URL?

    init() {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
        directoryURL = base?.appendingPathComponent("MikuCode/sessions", isDirectory: true)
    }

    /// Pass `nil` to disable persistence entirely (tests, previews).
    init(directoryURL: URL?) {
        self.directoryURL = directoryURL
    }

    private var indexURL: URL? {
        directoryURL?.appendingPathComponent("index.json")
    }

    func loadIndex() -> PersistedWorkspaceSessionIndex? {
        guard let indexURL else { return nil }
        guard let data = try? Data(contentsOf: indexURL),
              data.count <= Self.maximumEncodedIndexSize,
              let index = try? Self.decoder.decode(PersistedWorkspaceSessionIndex.self, from: data),
              index.schemaVersion == 1 else {
            return nil
        }
        return index
    }

    func save(_ index: PersistedWorkspaceSessionIndex) throws {
        guard let indexURL, let directoryURL else { return }
        let data = try Self.encoder.encode(index)
        guard data.count <= Self.maximumEncodedIndexSize else {
            throw TerminalSessionPersistenceError.oversizedEncodedSession
        }
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try data.write(to: indexURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: indexURL.path
        )
    }

    /// Per-thread terminal snapshot storage, isolated per session id so threads
    /// restore their own scrollback instead of sharing one global file.
    func terminalPersistence(for id: UUID) -> TerminalSessionPersistence {
        TerminalSessionPersistence(
            url: directoryURL?.appendingPathComponent("\(id.uuidString).terminal.json")
        )
    }

    /// Removes a deleted thread's snapshot so it cannot be resurrected and the
    /// sessions directory does not accumulate orphans.
    func deleteTerminalSnapshot(for id: UUID) {
        guard let url = directoryURL?.appendingPathComponent("\(id.uuidString).terminal.json") else {
            return
        }
        try? FileManager.default.removeItem(at: url)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
