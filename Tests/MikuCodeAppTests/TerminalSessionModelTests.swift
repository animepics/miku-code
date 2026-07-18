import Foundation
import XCTest
@testable import MikuCodeApp

@MainActor
final class TerminalSessionModelTests: XCTestCase {
    func testFirstSessionStartsWithMikuCodeWelcomeBanner() {
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )

        session.start()
        defer { session.stop() }

        XCTAssertTrue(session.snapshot.plainText.contains("███╗   ███╗"))
        XCTAssertTrue(session.snapshot.plainText.contains("██████╗ ██████╗"))
    }

    func testSessionForwardsNonEmptyRawInputToPTY() async throws {
        let marker = "__MIKU_RAW_INPUT_OK__"
        let session = TerminalSessionModel()
        session.start()
        defer { session.stop() }
        XCTAssertTrue(session.isRunning)

        var input = Data("printf '\(marker)\\n'".utf8)
        let returnKey = try XCTUnwrap(
            TerminalKeyEncoder.encode(TerminalKeyEvent(key: .returnKey))
        )
        input.append(returnKey)
        session.sendRawInput(input)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !session.snapshot.plainText.contains(marker), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertTrue(
            session.snapshot.plainText.contains(marker),
            "status=\(session.statusText) snapshot=\(session.snapshot.plainText.debugDescription)"
        )
        XCTAssertNotEqual(session.statusText, "INPUT ERROR")
    }

    func testSubmitReportsFailureWhenSessionIsNotRunning() {
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )

        XCTAssertFalse(session.submit("echo unavailable"))
        XCTAssertEqual(session.statusText, "INPUT ERROR")
    }

    func testNewSessionStartsInDesktopDirectory() async throws {
        let desktopPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
            .path
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        session.start()
        defer { session.stop() }

        session.submit("pwd")
        try await waitUntil {
            session.snapshot.plainText.contains(desktopPath)
        }
    }

    func testWorkingDirectoryCanBeChangedBeforeStartingASession() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("miku-code-directory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )

        XCTAssertTrue(session.setWorkingDirectory(directory))
        XCTAssertEqual(session.workingDirectoryPath, directory.standardizedFileURL.path)
    }

    func testWorkingDirectoryCannotChangeWhileSessionIsRunning() {
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        let originalPath = session.workingDirectoryPath
        session.start()
        defer { session.stop() }

        let alternateDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("miku-code-directory-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: alternateDirectory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: alternateDirectory) }

        XCTAssertFalse(session.setWorkingDirectory(alternateDirectory))
        XCTAssertEqual(session.workingDirectoryPath, originalPath)
        XCTAssertEqual(session.statusText, "DIRECTORY LOCKED")
    }

    func testExplicitWorkingDirectoryWinsOverPersistedDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("miku-code-directory-\(UUID().uuidString)", isDirectory: true)
        let persistedDirectory = root.appendingPathComponent("persisted", isDirectory: true)
        let selectedDirectory = root.appendingPathComponent("selected", isDirectory: true)
        try FileManager.default.createDirectory(at: persistedDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: selectedDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let persistenceURL = root.appendingPathComponent("session.json")
        let persistence = TerminalSessionPersistence(url: persistenceURL)
        try persistence.save(PersistedTerminalSession(
            shell: "/bin/sh",
            columns: 80,
            rows: 24,
            snapshot: TerminalSnapshot(lines: [TerminalLine()]),
            workingDirectory: persistedDirectory.path
        ))

        let session = TerminalSessionModel(persistence: persistence, shell: "/bin/sh")
        XCTAssertTrue(session.setWorkingDirectory(selectedDirectory))
        session.start()
        defer { session.stop() }

        XCTAssertEqual(session.workingDirectoryPath, selectedDirectory.standardizedFileURL.path)
    }

    func testPersistedWorkingDirectoryIsPublishedBeforeSessionStarts() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("miku-code-directory-(UUID().uuidString)", isDirectory: true)
        let persistedDirectory = root.appendingPathComponent("persisted", isDirectory: true)
        try FileManager.default.createDirectory(at: persistedDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let persistence = TerminalSessionPersistence(url: root.appendingPathComponent("session.json"))
        try persistence.save(PersistedTerminalSession(
            shell: "/bin/sh",
            columns: 80,
            rows: 24,
            snapshot: TerminalSnapshot(lines: [TerminalLine()]),
            workingDirectory: persistedDirectory.path
        ))

        let session = TerminalSessionModel(persistence: persistence, shell: "/bin/sh")
        XCTAssertEqual(session.workingDirectoryPath, persistedDirectory.standardizedFileURL.path)
    }

    func testInteractiveCdUpdatesPublishedWorkingDirectory() async throws {
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        session.start()
        defer { session.stop() }

        session.sendRawInput(Data("cd /tmp\n".utf8))
        try await waitUntil {
            session.workingDirectoryPath == "/private/tmp" || session.workingDirectoryPath == "/tmp"
        }
    }

    func testBracketedPasteCdUpdatesPublishedWorkingDirectory() async throws {
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        session.start()
        defer { session.stop() }

        session.submit("printf '\\033[?2004h'")
        try await waitUntil { session.isBracketedPasteEnabled }
        session.sendPaste(Data("cd /tmp\n".utf8))

        try await waitUntil {
            session.workingDirectoryPath == "/private/tmp" || session.workingDirectoryPath == "/tmp"
        }
    }

    func testNaturalExitPersistsAllOutputBeforeExitStatus() async throws {
        let marker = "__MIKU_NATURAL_EXIT_PERSISTED__"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("terminal-session.json")
        let persistence = TerminalSessionPersistence(url: url)
        let session = TerminalSessionModel(persistence: persistence, shell: "/bin/sh")
        session.start()
        XCTAssertTrue(session.isRunning)

        session.submit("printf '\(marker)\\n'; exit")
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while session.statusText != "EXITED", clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(session.statusText, "EXITED")
        let saved = try XCTUnwrap(persistence.load(shell: "/bin/sh"))
        XCTAssertTrue(
            saved.snapshot.plainText.contains(marker),
            "snapshot=\(saved.snapshot.plainText.debugDescription)"
        )
    }

    func testSessionTracksBracketedPasteModeFromTerminalOutput() async throws {
        let session = TerminalSessionModel(shell: "/bin/sh")
        session.start()
        defer { session.stop() }
        XCTAssertTrue(session.isRunning)

        session.submit("printf '\\033[?2004h'")
        try await waitUntil { session.isBracketedPasteEnabled }

        session.submit("printf '\\033[?2004l'")
        try await waitUntil { !session.isBracketedPasteEnabled }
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
