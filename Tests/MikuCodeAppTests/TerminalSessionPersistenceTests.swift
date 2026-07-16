import Foundation
import XCTest
@testable import MikuCodeApp

final class TerminalSessionPersistenceTests: XCTestCase {
    func testRoundTripPreservesStyleDimensionsAndPrivatePermissions() throws {
        let url = temporaryURL()
        let persistence = TerminalSessionPersistence(url: url)
        let style = TerminalStyle(
            foreground: .ansi(202),
            background: .rgb(1, 2, 3),
            isBold: true,
            isInverse: true
        )
        let snapshot = TerminalSnapshot(lines: [TerminalLine(text: "styled", style: style)])
        let savedAt = Date(timeIntervalSince1970: 1_234)
        let state = PersistedTerminalSession(
            shell: "/bin/zsh",
            columns: 132,
            rows: 43,
            snapshot: snapshot,
            cursorPosition: TerminalCursor(line: 7, column: 19),
            workingDirectory: "/tmp/miku-session",
            savedAt: savedAt
        )

        try persistence.save(state)
        let loaded = try XCTUnwrap(persistence.load(shell: "/bin/zsh"))

        XCTAssertEqual(loaded, state)
        XCTAssertEqual(loaded.schemaVersion, 1)
        XCTAssertEqual(loaded.snapshot.lines[0].cells[0].style, style)
        XCTAssertEqual(loaded.cursorPosition, TerminalCursor(line: 7, column: 19))
        XCTAssertEqual(loaded.workingDirectory, "/tmp/miku-session")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    }

    func testInvalidFilesAreDiscarded() throws {
        let url = temporaryURL()
        let persistence = TerminalSessionPersistence(url: url)

        try write(Data("not json".utf8), to: url)
        XCTAssertNil(try persistence.load(shell: "/bin/zsh"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        try persistence.save(state(shell: "/bin/zsh"))
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        object["schemaVersion"] = 2
        try write(JSONSerialization.data(withJSONObject: object), to: url)
        XCTAssertNil(try persistence.load(shell: "/bin/zsh"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        try persistence.save(state(shell: "/bin/fish"))
        XCTAssertNil(try persistence.load(shell: "/bin/zsh"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        object = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(state(shell: "/bin/zsh"))
        ) as? [String: Any] ?? [:]
        object["columns"] = 0
        try write(JSONSerialization.data(withJSONObject: object), to: url)
        XCTAssertNil(try persistence.load(shell: "/bin/zsh"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testOversizedEncodedSessionIsDiscardedBeforeDecoding() throws {
        let url = temporaryURL()
        let persistence = TerminalSessionPersistence(url: url)
        let oversizedGlyph = String(repeating: "x", count: 8 * 1024 * 1024 + 1)
        let snapshot = TerminalSnapshot(lines: [
            TerminalLine(cells: [TerminalCell(glyph: oversizedGlyph, style: .default)])
        ])
        let state = PersistedTerminalSession(
            shell: "/bin/zsh",
            columns: 80,
            rows: 24,
            snapshot: snapshot
        )

        try write(JSONEncoder().encode(state), to: url)

        XCTAssertNil(try persistence.load(shell: "/bin/zsh"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testOversizedEncodedSessionIsRejectedBeforeWriting() {
        let url = temporaryURL()
        let persistence = TerminalSessionPersistence(url: url)
        let oversizedGlyph = String(repeating: "x", count: 8 * 1024 * 1024 + 1)
        let snapshot = TerminalSnapshot(lines: [
            TerminalLine(cells: [TerminalCell(glyph: oversizedGlyph, style: .default)])
        ])
        let state = PersistedTerminalSession(
            shell: "/bin/zsh",
            columns: 80,
            rows: 24,
            snapshot: snapshot
        )

        XCTAssertThrowsError(try persistence.save(state)) { error in
            guard case TerminalSessionPersistenceError.oversizedEncodedSession = error else {
                return XCTFail("Expected oversizedEncodedSession, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testDisabledPersistenceDoesNotReadOrWrite() throws {
        let persistence = TerminalSessionPersistence(url: nil)
        try persistence.save(state(shell: "/bin/zsh"))
        XCTAssertNil(try persistence.load(shell: "/bin/zsh"))
        try persistence.clear()
    }

    func testRestoreEnforcesBoundsAndResetsParserDecoderAndStyle() {
        let styled = TerminalStyle(
            foreground: .ansi(1),
            background: nil,
            isBold: true,
            isInverse: false
        )
        let snapshot = TerminalSnapshot(lines: [
            TerminalLine(text: "1111", style: styled),
            TerminalLine(text: "2222", style: styled),
            TerminalLine(text: "3333", style: styled),
            TerminalLine(text: "4444", style: styled)
        ])
        var buffer = TerminalBuffer(maxLines: 3, maxCells: 7)
        buffer.ingest(Data([0xE1, 0x84]))
        buffer.ingest("\u{1B}[31m\u{1B}[")

        buffer.restore(snapshot: snapshot)
        buffer.ingest("X")

        XCTAssertLessThanOrEqual(buffer.snapshot.lines.count, 3)
        XCTAssertLessThanOrEqual(buffer.storedCellCount, 7)
        XCTAssertEqual(buffer.snapshot.plainText, "33\n4444X")
        XCTAssertEqual(buffer.snapshot.lines.last?.cells.last?.style, .default)
        XCTAssertFalse(buffer.snapshot.plainText.contains("�"))
    }

    @MainActor
    func testModelAppliesPersistedDimensionsBeforeRestoringWideSnapshot() throws {
        let url = temporaryURL()
        let persistence = TerminalSessionPersistence(url: url)
        let wideLine = String(repeating: "a", count: 80) + "界"
        try persistence.save(PersistedTerminalSession(
            shell: "/bin/sh",
            columns: 132,
            rows: 31,
            snapshot: TerminalSnapshot(lines: [TerminalLine(text: wideLine)])
        ))

        let session = TerminalSessionModel(persistence: persistence, shell: "/bin/sh")
        session.start()
        defer { session.stop() }

        XCTAssertTrue(session.snapshot.plainText.contains("界"))
        XCTAssertEqual(session.cursorPosition.column, 82)
    }

    @MainActor
    func testModelStopAndReopenPersistsSnapshotAndDimensions() async throws {
        let url = temporaryURL()
        let persistence = TerminalSessionPersistence(url: url)
        let marker = "__MIKU_PERSISTED__"
        let first = TerminalSessionModel(persistence: persistence, shell: "/bin/sh")
        first.start()
        XCTAssertTrue(first.isRunning)
        first.resize(columns: 97, rows: 31)
        first.submit("printf '__MIKU_%s__\\n' PERSISTED")
        try await waitUntil { first.snapshot.plainText.contains(marker) }
        first.stop()

        let saved = try XCTUnwrap(persistence.load(shell: "/bin/sh"))
        XCTAssertEqual(saved.columns, 97)
        XCTAssertEqual(saved.rows, 31)
        XCTAssertTrue(saved.snapshot.plainText.contains(marker))

        let reopened = TerminalSessionModel(persistence: persistence, shell: "/bin/sh")
        reopened.start()
        defer { reopened.stop() }
        XCTAssertTrue(reopened.snapshot.plainText.contains(marker))
        reopened.submit("stty size")
        try await waitUntil { reopened.snapshot.plainText.contains("31 97") }
    }

    @MainActor
    func testModelReopensShellInPersistedWorkingDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let persistence = TerminalSessionPersistence(url: temporaryURL())
        let session = TerminalSessionModel(persistence: persistence, shell: "/bin/sh")
        session.start()
        for byte in Data("cd \(directory.path)".utf8) {
            session.sendRawInput(Data([byte]))
        }
        session.sendRawInput(Data([0x0D]))
        session.stop()

        let reopened = TerminalSessionModel(persistence: persistence, shell: "/bin/sh")
        reopened.start()
        defer { reopened.stop() }

        reopened.sendRawInput(Data("pwd\n".utf8))
        try await waitUntil {
            reopened.snapshot.plainText.contains(directory.lastPathComponent)
        }
    }

    private func state(shell: String) -> PersistedTerminalSession {
        PersistedTerminalSession(
            shell: shell,
            columns: 80,
            rows: 24,
            snapshot: TerminalSnapshot(lines: [TerminalLine(text: "saved")])
        )
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("terminal-session.json")
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url)
    }

    @MainActor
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
