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
        let store = makeStore(initialTerminal: makeTerminal())
        let entry = try XCTUnwrap(store.selected)

        entry.agent.restoreTranscript(
            items: [.prompt(AgentPrompt(
                provider: .codex,
                approval: .accept,
                text: "fix the login bug\nthen add tests"
            ))],
            provider: .codex,
            approval: .accept
        )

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

    func testRenameSessionOverridesDerivedTitleAndPersists() throws {
        let directory = try makeTemporaryRepositoryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = WorkspaceSessionsRepository(directoryURL: directory)

        let store = makeStore(repository: repository)
        let entry = store.createSession()
        entry.agent.restoreTranscript(
            items: [.prompt(AgentPrompt(provider: .codex, approval: .accept, text: "fix the build"))],
            provider: .codex,
            approval: .accept
        )
        store.renameSession(entry.id, to: "  Release prep  ")
        XCTAssertEqual(entry.title, "Release prep")

        // Blank rename reverts to the prompt-derived title.
        store.renameSession(entry.id, to: "   ")
        XCTAssertEqual(entry.title, "fix the build")

        store.renameSession(entry.id, to: "Ship it")
        let restored = makeStore(repository: repository)
        XCTAssertEqual(restored.sessions.first?.title, "Ship it")
    }

    func testDeleteSessionRemovesThreadSnapshotAndReselectsNeighbor() throws {
        let directory = try makeTemporaryRepositoryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = WorkspaceSessionsRepository(directoryURL: directory)

        let store = makeStore(repository: repository)
        let first = store.createSession()
        let second = store.createSession()
        let third = store.createSession()
        store.select(second.id)

        let snapshotURL = directory.appendingPathComponent("\(second.id.uuidString).terminal.json")
        second.terminal.start()
        second.terminal.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshotURL.path))

        store.deleteSession(second.id)

        XCTAssertEqual(store.sessions.map(\.id), [first.id, third.id])
        // Selection moves to the next thread in the list.
        XCTAssertEqual(store.selectedID, third.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path))

        // Deleting the rest empties the store (new-thread pane state).
        store.deleteSession(third.id)
        store.deleteSession(first.id)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.selectedID)

        // The deletions persist across restarts.
        let restored = makeStore(repository: repository)
        XCTAssertTrue(restored.sessions.isEmpty)
    }

    func testThreadsPersistAcrossStoreInstances() throws {
        let directory = try makeTemporaryRepositoryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = WorkspaceSessionsRepository(directoryURL: directory)
        let workFolder = try makeTemporaryRepositoryDirectory()
        defer { try? FileManager.default.removeItem(at: workFolder) }

        let store = makeStore(repository: repository)
        let first = store.createSession(workingDirectory: workFolder)
        first.agent.restoreTranscript(
            items: [.prompt(AgentPrompt(provider: .codex, approval: .accept, text: "build the sidebar"))],
            provider: .codex,
            approval: .accept
        )
        store.persist()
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

    func testDefaultWorkingDirectoryFallsBackToDesktop() {
        let store = makeStore()

        XCTAssertEqual(store.defaultWorkingDirectory?.lastPathComponent, "Desktop")

        // Threads created without an explicit folder inherit the Desktop
        // default instead of running nowhere.
        let entry = store.createSession()
        XCTAssertEqual(entry.workingDirectory?.lastPathComponent, "Desktop")
    }

    func testDeleteSessionCancelsItsActiveAgentRun() throws {
        let spy = StoreRunnerSpy()
        let store = WorkspaceSessionStore(
            repository: WorkspaceSessionsRepository(directoryURL: nil),
            shell: "/bin/sh",
            makeAgent: { AgentWorkspaceModel(makeRunner: { _, _ in spy.makeRunner() }) }
        )
        let entry = store.createSession()
        entry.agent.prompt = "long run"
        entry.agent.submit(workingDirectory: nil)
        XCTAssertEqual(entry.agent.runLifecycle, .running)

        store.deleteSession(entry.id)

        XCTAssertEqual(spy.cancelCount, 1)
    }

    func testWorkspaceCloseKeepsActiveAgentRunsAlive() throws {
        let spy = StoreRunnerSpy()
        let store = WorkspaceSessionStore(
            repository: WorkspaceSessionsRepository(directoryURL: nil),
            shell: "/bin/sh",
            makeAgent: { AgentWorkspaceModel(makeRunner: { _, _ in spy.makeRunner() }) }
        )
        let entry = store.createSession()
        entry.agent.prompt = "long run"
        entry.agent.submit(workingDirectory: nil)

        // Closing the workspace must not kill the run — it keeps streaming and
        // the transcript is waiting when the workspace reopens.
        store.stop()

        XCTAssertEqual(spy.cancelCount, 0)
        XCTAssertEqual(entry.agent.runLifecycle, .running)
    }

    func testAppTerminationCancelsActiveAgentRunsInAllSessions() throws {
        let spy = StoreRunnerSpy()
        let store = WorkspaceSessionStore(
            repository: WorkspaceSessionsRepository(directoryURL: nil),
            shell: "/bin/sh",
            makeAgent: { AgentWorkspaceModel(makeRunner: { _, _ in spy.makeRunner() }) }
        )
        let entry = store.createSession()
        entry.agent.prompt = "long run"
        entry.agent.submit(workingDirectory: nil)

        store.terminate()

        XCTAssertEqual(spy.cancelCount, 1)
    }

    func testFullTranscriptRoundTripsAcrossStoreInstances() throws {
        let directory = try makeTemporaryRepositoryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = WorkspaceSessionsRepository(directoryURL: directory)

        let store = makeStore(repository: repository)
        let entry = store.createSession()
        entry.agent.restoreTranscript(
            items: [
                .prompt(AgentPrompt(provider: .claude, approval: .auto, text: "add a login page")),
                .assistant(AgentAssistantMessage(provider: .claude, text: "Starting with the form.")),
                .tool(AgentToolEvent(name: "Edit", detail: "Sources/App/Login.swift")),
                .notice(AgentRunNotice(text: "The agent exited with status 1.", isError: true))
            ],
            provider: .claude,
            approval: .auto
        )
        store.persist()

        let restored = makeStore(repository: repository)
        let transcript = try XCTUnwrap(restored.selected?.agent.transcript)
        XCTAssertEqual(transcript.count, 4)
        guard case let .prompt(prompt) = transcript[0],
              case let .assistant(message) = transcript[1],
              case let .tool(tool) = transcript[2],
              case let .notice(notice) = transcript[3] else {
            return XCTFail("Unexpected restored transcript shape")
        }
        XCTAssertEqual(prompt.text, "add a login page")
        XCTAssertEqual(prompt.provider, .claude)
        XCTAssertEqual(prompt.approval, .auto)
        XCTAssertEqual(message.text, "Starting with the form.")
        XCTAssertEqual(message.provider, .claude)
        XCTAssertEqual(tool.name, "Edit")
        XCTAssertEqual(tool.detail, "Sources/App/Login.swift")
        XCTAssertEqual(notice.text, "The agent exited with status 1.")
        XCTAssertTrue(notice.isError)
        XCTAssertEqual(restored.selected?.agent.provider, .claude)
        XCTAssertEqual(restored.selected?.agent.approval, .auto)
    }

    @MainActor
    private final class StoreRunnerSpy {
        private(set) var cancelCount = 0

        func makeRunner() -> AgentRunProcess {
            let runner = HangingRunProcess()
            runner.onCancel = { [weak self] in self?.cancelCount += 1 }
            return runner
        }
    }

    @MainActor
    private final class HangingRunProcess: AgentRunProcess {
        var onEvent: ((AgentStreamEvent) -> Void)?
        var onCompletion: ((AgentRunOutcome) -> Void)?
        var onCancel: (() -> Void)?

        func launch() -> Bool { true }

        func cancel() {
            onCancel?()
        }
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
