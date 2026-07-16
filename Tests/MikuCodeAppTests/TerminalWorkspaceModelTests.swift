import Foundation
import XCTest
@testable import MikuCodeApp

@MainActor
final class TerminalWorkspaceModelTests: XCTestCase {
    func testRestoresWorkspaceAndUsesSessionIDSpecificPersistence() throws {
        let persistence = TerminalWorkspacePersistence(url: temporaryURL())
        let factory = RecordingSessionFactory()
        let original = TerminalWorkspaceModel(sessionFactory: factory, persistence: persistence)
        let firstTabID = try XCTUnwrap(original.selectedTab?.id)
        _ = original.splitRight()
        let secondTabID = original.createTab()
        let focusedLeafID = original.focusedLeafID
        original.selectTab(firstTabID)
        let firstFocusedLeafID = original.focusedLeafID
        original.focus(firstFocusedLeafID)
        original.selectTab(secondTabID)
        let savedState = original.state
        original.stopAllSessions()

        let restoredFactory = RecordingSessionFactory()
        let restored = TerminalWorkspaceModel(
            sessionFactory: restoredFactory,
            persistence: persistence
        )

        XCTAssertEqual(restored.state, savedState)
        XCTAssertEqual(restoredFactory.persistences.count, savedState.tabs.flatMap { $0.root.leafIDs }.count)
        let sessionURLs = savedState.tabs.flatMap { $0.root.sessionIDs }.map { persistence.sessionURL(for: $0) }
        XCTAssertEqual(Set(sessionURLs).count, sessionURLs.count)
        XCTAssertNotEqual(focusedLeafID, firstFocusedLeafID)
    }

    func testCreatingTabAndSplitStartsSessionsWhenWorkspaceIsRunning() throws {
        let factory = RecordingSessionFactory()
        let workspace = TerminalWorkspaceModel(sessionFactory: factory, persistence: .disabled)

        workspace.startAllSessions()
        let tabID = workspace.createTab()
        let tabSession = try XCTUnwrap(workspace.focusedSession as? RecordingSession)
        let splitLeafID = workspace.splitBottom()
        let splitSession = try XCTUnwrap(workspace.session(for: splitLeafID) as? RecordingSession)

        XCTAssertEqual(workspace.selectedTab?.id, tabID)
        XCTAssertEqual(tabSession.events, [.start])
        XCTAssertEqual(splitSession.events, [.start])
    }

    func testStoppingWorkspacePersistsCurrentLayout() throws {
        let persistence = TerminalWorkspacePersistence(url: temporaryURL())
        let workspace = TerminalWorkspaceModel(
            sessionFactory: RecordingSessionFactory(),
            persistence: persistence
        )
        _ = workspace.createTab()
        let expected = workspace.state

        workspace.stopAllSessions()

        XCTAssertEqual(try persistence.load(), expected)
    }

    func testMalformedWorkspaceIsPreservedWhileStartupFallsBackToInitialState() throws {
        let url = temporaryURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let malformed = Data("not a workspace".utf8)
        try malformed.write(to: url)

        let workspace = TerminalWorkspaceModel(
            sessionFactory: RecordingSessionFactory(),
            persistence: TerminalWorkspacePersistence(url: url)
        )

        XCTAssertEqual(workspace.state, .initial)
        XCTAssertEqual(try Data(contentsOf: url), malformed)
    }

    func testCreatingTabAndSplittingCreatesDistinctSessions() throws {
        let factory = RecordingSessionFactory()
        let workspace = TerminalWorkspaceModel(sessionFactory: factory, persistence: .disabled)
        let initialLeafID = workspace.focusedLeafID

        let tabID = workspace.createTab()
        let tabLeafID = workspace.focusedLeafID
        let rightLeafID = workspace.splitRight()
        let bottomLeafID = workspace.splitBottom()

        XCTAssertEqual(workspace.selectedTab?.id, tabID)
        XCTAssertNotEqual(initialLeafID, tabLeafID)
        XCTAssertNotEqual(tabLeafID, rightLeafID)
        XCTAssertNotEqual(rightLeafID, bottomLeafID)
        XCTAssertEqual(factory.sessions.count, 4)
        XCTAssertEqual(Set(factory.sessions.map { ObjectIdentifier($0) }).count, 4)
        XCTAssertNotNil(workspace.session(for: initialLeafID))
        XCTAssertNotNil(workspace.session(for: tabLeafID))
        XCTAssertNotNil(workspace.session(for: rightLeafID))
        XCTAssertNotNil(workspace.session(for: bottomLeafID))
    }

    func testSelectingTabExposesItsFocusedSession() throws {
        let factory = RecordingSessionFactory()
        let workspace = TerminalWorkspaceModel(sessionFactory: factory, persistence: .disabled)
        let initialTabID = try XCTUnwrap(workspace.selectedTab?.id)
        let initialLeafID = workspace.focusedLeafID
        let secondTabID = workspace.createTab()
        let secondLeafID = workspace.focusedLeafID

        workspace.selectTab(initialTabID)

        XCTAssertEqual(workspace.selectedTab?.id, initialTabID)
        XCTAssertEqual(workspace.focusedLeafID, initialLeafID)
        let focusedSession = try XCTUnwrap(workspace.focusedSession as? RecordingSession)
        let initialSession = try XCTUnwrap(workspace.session(for: initialLeafID) as? RecordingSession)
        let secondSession = try XCTUnwrap(workspace.session(for: secondLeafID) as? RecordingSession)
        XCTAssertEqual(ObjectIdentifier(focusedSession), ObjectIdentifier(initialSession))
        XCTAssertNotEqual(ObjectIdentifier(focusedSession), ObjectIdentifier(secondSession))
        XCTAssertNotEqual(initialTabID, secondTabID)
    }

    func testLifecycleAndInputAreRoutedToEveryTargetedSessionOnly() throws {
        let factory = RecordingSessionFactory()
        let workspace = TerminalWorkspaceModel(sessionFactory: factory, persistence: .disabled)
        let firstLeafID = workspace.focusedLeafID
        let secondLeafID = workspace.splitBottom()
        let firstSession = try XCTUnwrap(workspace.session(for: firstLeafID) as? RecordingSession)
        let secondSession = try XCTUnwrap(workspace.session(for: secondLeafID) as? RecordingSession)

        workspace.startAllSessions()
        workspace.sendRawInput(Data("first".utf8), to: firstLeafID)
        workspace.stopAllSessions()

        XCTAssertEqual(firstSession.events, [.start, .input(Data("first".utf8)), .stop])
        XCTAssertEqual(secondSession.events, [.start, .stop])
    }

    func testRealWorkspaceLeavesKeepPTYOutputAndWorkingDirectoriesIndependent() async throws {
        let workspace = TerminalWorkspaceModel(persistence: .disabled)
        let firstLeafID = workspace.focusedLeafID
        let secondLeafID = workspace.splitRight()
        let first = try XCTUnwrap(workspace.session(for: firstLeafID) as? TerminalSessionModel)
        let second = try XCTUnwrap(workspace.session(for: secondLeafID) as? TerminalSessionModel)
        let firstMarker = "__MIKU_FIRST_WORKSPACE_CWD__"
        let secondMarker = "__MIKU_SECOND_WORKSPACE_CWD__"

        workspace.startAllSessions()
        defer { workspace.stopAllSessions() }
        first.submit("cd /; printf '\(firstMarker)%s__\\n' \"$PWD\"")
        second.submit("printf '\(secondMarker)%s__\\n' \"$PWD\"")

        try await waitUntil {
            occurrenceCount(of: firstMarker, in: first.snapshot.plainText) >= 2
                && occurrenceCount(of: secondMarker, in: second.snapshot.plainText) >= 2
        }

        XCTAssertTrue(
            first.snapshot.plainText.contains("\(firstMarker)/__"),
            "first transcript=\(first.snapshot.plainText.debugDescription)"
        )
        XCTAssertFalse(first.snapshot.plainText.contains(secondMarker))
        XCTAssertFalse(second.snapshot.plainText.contains(firstMarker))
    }

    private func occurrenceCount(of marker: String, in text: String) -> Int {
        text.components(separatedBy: marker).count - 1
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition())
    }
}

@MainActor
private final class RecordingSessionFactory: TerminalWorkspaceSessionFactory {
    private(set) var sessions: [RecordingSession] = []
    private(set) var persistences: [TerminalSessionPersistence] = []

    func makeSession() -> any TerminalWorkspaceSession {
        let session = RecordingSession()
        sessions.append(session)
        return session
    }

    func makeSession(persistence: TerminalSessionPersistence) -> any TerminalWorkspaceSession {
        persistences.append(persistence)
        return makeSession()
    }
}

private func temporaryURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
        .appendingPathComponent("workspace.json")
}

@MainActor
private final class RecordingSession: TerminalWorkspaceSession {
    enum Event: Equatable {
        case start
        case input(Data)
        case stop
    }

    private(set) var events: [Event] = []

    func start() {
        events.append(.start)
    }

    func stop() {
        events.append(.stop)
    }

    func sendRawInput(_ data: Data) {
        events.append(.input(data))
    }
}
