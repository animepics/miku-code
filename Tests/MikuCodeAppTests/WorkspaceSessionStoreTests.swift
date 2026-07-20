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

    func testStoreStartsWithOneSelectedSession() {
        let store = WorkspaceSessionStore(initialTerminal: makeTerminal())

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.selectedID, store.sessions[0].id)
        XCTAssertEqual(store.selected.title, "New session")
    }

    func testCreateSessionAppendsAndSelectsTheNewThread() {
        let store = WorkspaceSessionStore(initialTerminal: makeTerminal())
        let first = store.selected

        let second = store.createSession()

        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.selectedID, second.id)
        XCTAssertTrue(store.selected === second)

        store.select(first.id)
        XCTAssertTrue(store.selected === first)
    }

    func testSelectIgnoresUnknownIDs() {
        let store = WorkspaceSessionStore(initialTerminal: makeTerminal())
        let selected = store.selectedID

        store.select(UUID())

        XCTAssertEqual(store.selectedID, selected)
    }

    func testLifecycleStartsExistingAndNewlyCreatedSessions() {
        let store = WorkspaceSessionStore(initialTerminal: makeTerminal())

        store.start()
        XCTAssertTrue(store.selected.terminal.isRunning)

        let second = store.createSession()
        XCTAssertTrue(second.terminal.isRunning)

        store.stop()
        XCTAssertFalse(store.sessions[0].terminal.isRunning)
        XCTAssertFalse(second.terminal.isRunning)

        // Sessions created after stop stay stopped until the next start.
        let third = store.createSession()
        XCTAssertFalse(third.terminal.isRunning)
    }

    func testSessionTitleTracksFirstSubmittedPromptLine() {
        let terminal = makeTerminal()
        terminal.start()
        defer { terminal.stop() }
        let store = WorkspaceSessionStore(initialTerminal: terminal)
        let entry = store.selected

        entry.agent.prompt = "fix the login bug\nthen add tests"
        entry.agent.submit(to: terminal)

        XCTAssertEqual(entry.title, "fix the login bug")
    }
}
