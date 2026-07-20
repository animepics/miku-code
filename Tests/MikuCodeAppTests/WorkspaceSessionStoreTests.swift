import XCTest
@testable import MikuCodeApp

@MainActor
final class WorkspaceSessionStoreTests: XCTestCase {
    private func makeTerminal() -> TerminalSessionModel {
        TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
    }

    private func makeStore(
        repository: WorkspaceSessionsRepository = WorkspaceSessionsRepository(directoryURL: nil),
        initialTerminal: TerminalSessionModel? = nil
    ) -> WorkspaceSessionStore {
        WorkspaceSessionStore(
            repository: repository,
            initialTerminal: initialTerminal,
            shell: "/bin/sh"
        )
    }

    private func makeTemporaryRepositoryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("miku-sessions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testStoreWithInjectedTerminalStartsWithOneSelectedSession() {
        let store = makeStore(initialTerminal: makeTerminal())

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.selectedID, store.sessions[0].id)
        XCTAssertEqual(store.selected?.title, "New thread")
    }

    func testStoreStartsEmptyWithoutInjectedTerminalOrPersistedThreads() {
        let store = makeStore()

        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.selectedID)
        XCTAssertNil(store.selected)
    }

    func testCreateSessionAppendsAndSelectsTheNewThread() throws {
        let store = makeStore(initialTerminal: makeTerminal())
        let first = try XCTUnwrap(store.selected)

        let second = store.createSession()

        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.selectedID, second.id)
        XCTAssertTrue(store.selected === second)

        store.select(first.id)
        XCTAssertTrue(store.selected === first)
    }

    func testSelectIgnoresUnknownIDs() {
        let store = makeStore(initialTerminal: makeTerminal())
        let selected = store.selectedID

        store.select(UUID())

        XCTAssertEqual(store.selectedID, selected)
    }

    func testLifecycleStartsOnlySelectedThreadAndStartsOthersOnSwitch() throws {
        let store = makeStore(initialTerminal: makeTerminal())
        let first = try XCTUnwrap(store.selected)
        store.select(first.id)
        let second = store.createSession()
        store.select(first.id)

        // Lazy start: opening the workspace only launches the selected shell.
        store.start()
        XCTAssertTrue(first.terminal.isRunning)
        XCTAssertFalse(second.terminal.isRunning)

        // Switching threads starts the newly selected shell.
        store.select(second.id)
        XCTAssertTrue(second.terminal.isRunning)

        store.stop()
        XCTAssertFalse(first.terminal.isRunning)
        XCTAssertFalse(second.terminal.isRunning)

        // Sessions created after stop stay stopped until the next start.
        let third = store.createSession()
        XCTAssertFalse(third.terminal.isRunning)
    }

    func testSessionTitleTracksFirstSubmittedPromptLine() throws {
        let terminal = makeTerminal()
        terminal.start()
        defer { terminal.stop() }
        let store = makeStore(initialTerminal: terminal)
        let entry = try XCTUnwrap(store.selected)

        entry.agent.prompt = "fix the login bug\nthen add tests"
        entry.agent.submit(to: terminal)

        XCTAssertEqual(entry.title, "fix the login bug")
    }

    func testCreateSessionSpawnsShellInTheThreadWorkingDirectory() async throws {
        let directory = try makeTemporaryRepositoryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()

        let entry = store.createSession(workingDirectory: directory)
        store.start()
        defer { store.stop() }
        XCTAssertTrue(entry.terminal.isRunning)

        entry.terminal.sendRawInput(Data("pwd\n".utf8))
        let resolved = directory.resolvingSymlinksInPath().path
        // The 80-column terminal wraps long paths, so match on the unwrapped text.
        func unwrappedText() -> String {
            entry.terminal.snapshot.plainText.replacingOccurrences(of: "\n", with: "")
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !unwrappedText().contains(resolved), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertTrue(
            unwrappedText().contains(resolved),
            "snapshot=\(entry.terminal.snapshot.plainText.debugDescription)"
        )
    }

    func testThreadsPersistAcrossStoreInstances() throws {
        let directory = try makeTemporaryRepositoryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = WorkspaceSessionsRepository(directoryURL: directory)
        let workFolder = try makeTemporaryRepositoryDirectory()
        defer { try? FileManager.default.removeItem(at: workFolder) }

        let store = makeStore(repository: repository)
        let first = store.createSession(workingDirectory: workFolder)
        first.terminal.start()
        first.agent.prompt = "build the sidebar"
        first.agent.submit(to: first.terminal)
        first.terminal.stop()
        let second = store.createSession()
        store.select(first.id)

        let restored = makeStore(repository: repository)
        XCTAssertEqual(restored.sessions.count, 2)
        XCTAssertEqual(restored.selectedID, first.id)
        XCTAssertEqual(restored.sessions[0].id, first.id)
        XCTAssertEqual(restored.sessions[0].title, "build the sidebar")
        XCTAssertEqual(restored.sessions[0].workingDirectory?.path, workFolder.path)
        XCTAssertEqual(restored.sessions[1].id, second.id)
        XCTAssertEqual(restored.sessions[1].title, "New thread")
        XCTAssertEqual(restored.defaultWorkingDirectory?.path, workFolder.path)
        // Restored threads stay stopped until the workspace opens them.
        XCTAssertFalse(restored.sessions[0].terminal.isRunning)
    }

    func testRestoredThreadKeepsItsTerminalScrollback() async throws {
        let directory = try makeTemporaryRepositoryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = WorkspaceSessionsRepository(directoryURL: directory)

        let store = makeStore(repository: repository)
        let entry = store.createSession()
        store.start()
        entry.terminal.sendRawInput(Data("printf 'PERSIST_ME\\n'\n".utf8))
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !entry.terminal.snapshot.plainText.contains("PERSIST_ME"), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        store.stop()

        let restored = makeStore(repository: repository)
        let restoredEntry = try XCTUnwrap(restored.selected)
        restored.start()
        defer { restored.stop() }
        XCTAssertTrue(restoredEntry.terminal.snapshot.plainText.contains("PERSIST_ME"))
    }
}
