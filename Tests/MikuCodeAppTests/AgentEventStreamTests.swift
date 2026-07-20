import XCTest
@testable import MikuCodeApp

final class AgentEventStreamTests: XCTestCase {
    private let parser = AgentEventStreamParser()

    func testClaudeAssistantTextAndToolUseDecodeInBlockOrder() {
        let line = """
        {"type":"assistant","message":{"content":[\
        {"type":"text","text":"I will update the view."},\
        {"type":"tool_use","name":"Edit","input":{"file_path":"Sources/App/Main.swift","old_string":"a"}}]}}
        """

        XCTAssertEqual(parser.events(fromLine: line), [
            .assistantText("I will update the view."),
            .toolUse(name: "Edit", detail: "Sources/App/Main.swift")
        ])
    }

    func testClaudeToolUseWithoutPathFallsBackToCommandThenNil() {
        let bash = """
        {"type":"assistant","message":{"content":[\
        {"type":"tool_use","name":"Bash","input":{"command":"swift test"}}]}}
        """
        let bare = """
        {"type":"assistant","message":{"content":[{"type":"tool_use","name":"TodoWrite","input":{"todos":[]}}]}}
        """

        XCTAssertEqual(parser.events(fromLine: bash), [.toolUse(name: "Bash", detail: "swift test")])
        XCTAssertEqual(parser.events(fromLine: bare), [.toolUse(name: "TodoWrite", detail: nil)])
    }

    func testClaudeResultDecodesSuccessAndError() {
        let success = "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"result\":\"All done\"}"
        let failure = "{\"type\":\"result\",\"subtype\":\"error_during_execution\",\"is_error\":true,\"result\":\"Boom\"}"

        XCTAssertEqual(parser.events(fromLine: success), [.completed(isError: false, summary: "All done")])
        XCTAssertEqual(parser.events(fromLine: failure), [.completed(isError: true, summary: "Boom")])
    }

    func testCodexThreadEventsDecodeItemsTurnsAndErrors() {
        // Fixtures follow codex-cli 0.141 `exec --json` ThreadEvent output
        // captured from a real run (top-level `type`, payload under `item`).
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"thread.started\",\"thread_id\":\"019f7ee6\"}"),
            []
        )
        XCTAssertEqual(parser.events(fromLine: "{\"type\":\"turn.started\"}"), [])
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_1\",\"type\":\"agent_message\",\"text\":\"Working on it.\"}}"),
            [.assistantText("Working on it.")]
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"item.started\",\"item\":{\"id\":\"item_2\",\"type\":\"command_execution\",\"command\":\"git status\"}}"),
            [.toolUse(name: "shell", detail: "git status")]
        )
        // The completed command item must not render a second row.
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_2\",\"type\":\"command_execution\",\"command\":\"git status\",\"exit_code\":0}}"),
            []
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"item.started\",\"item\":{\"id\":\"item_3\",\"type\":\"file_change\"}}"),
            [.toolUse(name: "apply_patch", detail: nil)]
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_0\",\"type\":\"error\",\"message\":\"feature unavailable\"}}"),
            [.completed(isError: true, summary: "feature unavailable")]
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":10}}"),
            [.completed(isError: false, summary: nil)]
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"turn.failed\",\"error\":{\"message\":\"model unavailable\"}}"),
            [.completed(isError: true, summary: "model unavailable")]
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"error\",\"message\":\"stream disconnected\"}"),
            [.completed(isError: true, summary: "stream disconnected")]
        )
    }

    func testLegacyCodexMsgDialectStillDecodes() {
        XCTAssertEqual(
            parser.events(fromLine: "{\"id\":\"0\",\"msg\":{\"type\":\"agent_message\",\"message\":\"Working on it.\"}}"),
            [.assistantText("Working on it.")]
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"id\":\"0\",\"msg\":{\"type\":\"exec_command_begin\",\"command\":[\"git\",\"status\"]}}"),
            [.toolUse(name: "shell", detail: "git status")]
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"id\":\"0\",\"msg\":{\"type\":\"patch_apply_begin\"}}"),
            [.toolUse(name: "apply_patch", detail: nil)]
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"id\":\"0\",\"msg\":{\"type\":\"error\",\"message\":\"rate limited\"}}"),
            [.completed(isError: true, summary: "rate limited")]
        )
        XCTAssertEqual(
            parser.events(fromLine: "{\"id\":\"0\",\"msg\":{\"type\":\"task_complete\",\"last_agent_message\":\"Done\"}}"),
            [.completed(isError: false, summary: "Done")]
        )
    }

    func testUnknownAndMalformedLinesDecodeToNoEvents() {
        XCTAssertEqual(parser.events(fromLine: ""), [])
        XCTAssertEqual(parser.events(fromLine: "warning: something on stderr leaked"), [])
        XCTAssertEqual(parser.events(fromLine: "{\"type\":\"system\",\"subtype\":\"init\"}"), [])
        XCTAssertEqual(parser.events(fromLine: "{\"id\":\"0\",\"msg\":{\"type\":\"token_count\",\"total\":12}}"), [])
        XCTAssertEqual(parser.events(fromLine: "{not json"), [])
        // Empty assistant text renders nothing rather than an empty bubble.
        XCTAssertEqual(
            parser.events(fromLine: "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"\"}]}}"),
            []
        )
    }

    func testLineAccumulatorSplitsChunksAcrossBoundaries() {
        let accumulator = LineAccumulator()

        XCTAssertEqual(accumulator.append(Data("{\"a\":1}\n{\"b\"".utf8)), ["{\"a\":1}"])
        XCTAssertEqual(accumulator.append(Data(":2}\n".utf8)), ["{\"b\":2}"])
        XCTAssertNil(accumulator.flush())

        XCTAssertEqual(accumulator.append(Data("tail".utf8)), [])
        XCTAssertEqual(accumulator.flush(), "tail")
        XCTAssertNil(accumulator.flush())

        // One chunk carrying several complete lines splits them all at once.
        XCTAssertEqual(
            accumulator.append(Data("a\nb\nc\ntrailing".utf8)),
            ["a", "b", "c"]
        )
        XCTAssertEqual(accumulator.flush(), "trailing")
    }
}
