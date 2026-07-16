import Foundation

struct TerminalWorkspacePersistence: Sendable {
    private static let maximumEncodedWorkspaceSize = 1024 * 1024

    static let disabled = TerminalWorkspacePersistence(url: nil)

    private let url: URL?

    init(url: URL? = Self.defaultURL) {
        self.url = url
    }

    func load() throws -> TerminalWorkspaceState? {
        guard let url else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        guard data.count <= Self.maximumEncodedWorkspaceSize else {
            throw TerminalWorkspacePersistenceError.oversizedEncodedWorkspace
        }
        guard let state = try? JSONDecoder().decode(TerminalWorkspaceState.self, from: data),
              state.isValid else {
            throw TerminalWorkspacePersistenceError.invalidEncodedWorkspace
        }
        return state
    }

    func save(_ state: TerminalWorkspaceState) throws {
        guard let url else { return }
        guard state.isValid else { throw TerminalWorkspacePersistenceError.invalidState }
        let data = try JSONEncoder().encode(state)
        guard data.count <= Self.maximumEncodedWorkspaceSize else {
            throw TerminalWorkspacePersistenceError.oversizedEncodedWorkspace
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func sessionPersistence(for sessionID: TerminalSessionID) -> TerminalSessionPersistence {
        TerminalSessionPersistence(url: sessionURL(for: sessionID))
    }

    func sessionURL(for sessionID: TerminalSessionID) -> URL? {
        guard let url else { return nil }
        return url.deletingLastPathComponent()
            .appendingPathComponent("terminal-sessions", isDirectory: true)
            .appendingPathComponent("\(sessionID.rawValue.uuidString).json")
    }

    private static var defaultURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MikuCode/terminal-workspace.json")
    }
}

enum TerminalWorkspacePersistenceError: Error {
    case invalidState
    case invalidEncodedWorkspace
    case oversizedEncodedWorkspace
}
