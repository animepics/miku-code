import XCTest
@testable import MikuCodeApp

/// Integration coverage for the real subprocess plumbing: pipes, chunked line
/// splitting, the termination flush of a trailing unterminated line, exit
/// status mapping, and cancellation. Fixtures are printed by /bin/zsh instead
/// of a real agent CLI.
@MainActor
final class HeadlessAgentRunnerTests: XCTestCase {
    func testStreamsEventsAndCompletesOnExitZero() async throws {
        // The final result line is printed WITHOUT a trailing newline so the
        // termination flush path is exercised too.
        let command = """
        printf '%s\\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"hello"}]}}'; \
        printf '%s\\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"a.swift"}}]}}'; \
        printf '%s' '{"type":"result","is_error":false,"result":"done"}'
        """
        let runner = HeadlessAgentRunner(command: command, workingDirectory: nil)
        var events: [AgentStreamEvent] = []
        var outcome: AgentRunOutcome?
        let completed = expectation(description: "run completes")
        runner.onEvent = { events.append($0) }
        runner.onCompletion = { outcome = $0; completed.fulfill() }

        XCTAssertTrue(runner.launch())
        await fulfillment(of: [completed], timeout: 10)

        XCTAssertEqual(outcome, .exited(0))
        XCTAssertEqual(events, [
            .assistantText("hello"),
            .toolUse(name: "Edit", detail: "a.swift"),
            .completed(isError: false, summary: "done")
        ])
    }

    func testRunsInTheRequestedWorkingDirectoryAndMapsExitStatus() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("miku-runner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let command = """
        printf '{"id":"0","msg":{"type":"agent_message","message":"cwd: %s"}}\\n' "$PWD"; exit 3
        """
        let runner = HeadlessAgentRunner(command: command, workingDirectory: directory)
        var events: [AgentStreamEvent] = []
        var outcome: AgentRunOutcome?
        let completed = expectation(description: "run completes")
        runner.onEvent = { events.append($0) }
        runner.onCompletion = { outcome = $0; completed.fulfill() }

        XCTAssertTrue(runner.launch())
        await fulfillment(of: [completed], timeout: 10)

        XCTAssertEqual(outcome, .exited(3))
        // The shell reports /private/var/… while the fixture URL may read
        // /var/…; compare symlink-resolved paths instead of raw strings.
        guard case let .assistantText(text)? = events.first,
              text.hasPrefix("cwd: ") else {
            return XCTFail("Expected a cwd assistant message, got \(events)")
        }
        XCTAssertEqual(
            URL(fileURLWithPath: String(text.dropFirst("cwd: ".count)))
                .resolvingSymlinksInPath().path,
            directory.resolvingSymlinksInPath().path
        )
    }

    func testCancelTerminatesTheRun() async throws {
        let runner = HeadlessAgentRunner(command: "sleep 30", workingDirectory: nil)
        var outcome: AgentRunOutcome?
        let completed = expectation(description: "run completes")
        runner.onCompletion = { outcome = $0; completed.fulfill() }

        XCTAssertTrue(runner.launch())
        runner.cancel()
        await fulfillment(of: [completed], timeout: 10)

        XCTAssertEqual(outcome, .terminated)
    }

    func testLaunchFailureReturnsFalse() {
        // An unopenable working directory makes Process.run() throw.
        let runner = HeadlessAgentRunner(
            command: "true",
            workingDirectory: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        )

        XCTAssertFalse(runner.launch())
    }
}
