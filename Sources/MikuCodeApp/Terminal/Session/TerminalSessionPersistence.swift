import Foundation

struct PersistedTerminalSession: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let shell: String
    let columns: Int
    let rows: Int
    let snapshot: TerminalSnapshot
    let cursorPosition: TerminalCursor?
    let workingDirectory: String?
    let savedAt: Date

    init(
        shell: String,
        columns: Int,
        rows: Int,
        snapshot: TerminalSnapshot,
        cursorPosition: TerminalCursor? = nil,
        workingDirectory: String? = nil,
        savedAt: Date = Date()
    ) {
        schemaVersion = 1
        self.shell = shell
        self.columns = columns
        self.rows = rows
        self.snapshot = snapshot
        self.cursorPosition = cursorPosition
        self.workingDirectory = workingDirectory
        self.savedAt = savedAt
    }
}

struct TerminalSessionPersistence: Sendable {
    private static let maximumEncodedSessionSize = 8 * 1024 * 1024

    private let url: URL?

    private var welcomeMarkerURL: URL? {
        url?.deletingLastPathComponent().appendingPathComponent("welcome-shown")
    }

    init() {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
        url = base?.appendingPathComponent("MikuCode/terminal-session.json")
    }

    init(url: URL?) {
        self.url = url
    }

    func load(shell: String) throws -> PersistedTerminalSession? {
        guard let url else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        guard data.count <= Self.maximumEncodedSessionSize else {
            try removeIfPresent(at: url)
            return nil
        }
        guard let state = try? JSONDecoder().decode(PersistedTerminalSession.self, from: data),
              state.schemaVersion == 1,
              state.shell == shell,
              state.columns > 0,
              state.rows > 0 else {
            try removeIfPresent(at: url)
            return nil
        }
        return state
    }

    func save(_ state: PersistedTerminalSession) throws {
        guard let url else { return }
        guard state.schemaVersion == 1, state.columns > 0, state.rows > 0 else {
            throw TerminalSessionPersistenceError.invalidState
        }
        let data = try JSONEncoder().encode(state)
        guard data.count <= Self.maximumEncodedSessionSize else {
            throw TerminalSessionPersistenceError.oversizedEncodedSession
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
        } catch {
            Self.report("Unable to set private session permissions: \(error)")
        }
    }

    func clear() throws {
        guard let url else { return }
        try removeIfPresent(at: url)
    }

    func hasShownWelcome() -> Bool {
        guard let welcomeMarkerURL else { return false }
        return FileManager.default.fileExists(atPath: welcomeMarkerURL.path)
    }

    func markWelcomeShown() throws {
        guard let welcomeMarkerURL else { return }
        try FileManager.default.createDirectory(
            at: welcomeMarkerURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("1".utf8).write(to: welcomeMarkerURL, options: .atomic)
    }

    private func removeIfPresent(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }

    private static func report(_ message: String) {
        FileHandle.standardError.write(Data("[miku] \(message)\n".utf8))
    }
}

enum TerminalSessionPersistenceError: Error {
    case invalidState
    case oversizedEncodedSession
}
