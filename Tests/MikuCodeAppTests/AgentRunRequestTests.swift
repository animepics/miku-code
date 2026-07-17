import XCTest
@testable import MikuCodeApp

@MainActor
final class AgentRunRequestTests: XCTestCase {
    func testCodexCommandUsesApprovalSandbox() throws {
        let plan = try XCTUnwrap(AgentRunRequest(provider: .codex, approval: .plan, prompt: "inspect"))
        let accept = try XCTUnwrap(AgentRunRequest(provider: .codex, approval: .accept, prompt: "edit"))
        let auto = try XCTUnwrap(AgentRunRequest(provider: .codex, approval: .auto, prompt: "ship"))

        XCTAssertEqual(plan.shellCommand, "codex exec --sandbox read-only 'inspect'")
        XCTAssertEqual(accept.shellCommand, "codex exec --sandbox workspace-write 'edit'")
        XCTAssertEqual(auto.shellCommand, "codex exec --sandbox danger-full-access 'ship'")
    }

    func testClaudeCommandUsesMatchingPermissionMode() throws {
        let request = try XCTUnwrap(AgentRunRequest(
            provider: .claude,
            approval: .accept,
            prompt: "make the change"
        ))

        XCTAssertEqual(
            request.shellCommand,
            "claude --permission-mode acceptEdits 'make the change'"
        )
    }

    func testCommandQuotesSingleQuotesInPrompt() throws {
        let request = try XCTUnwrap(AgentRunRequest(
            provider: .codex,
            approval: .plan,
            prompt: "fix user's command"
        ))

        XCTAssertEqual(request.shellCommand, "codex exec --sandbox read-only 'fix user'\"'\"'s command'")
    }

    func testRejectsUnsupportedProviderAndTerminalControlCharacters() {
        XCTAssertNil(AgentRunRequest(provider: .pi, approval: .auto, prompt: "inspect"))
        XCTAssertNil(AgentRunRequest(provider: .codex, approval: .accept, prompt: "stop\u{0003}now"))
    }

    func testDoesNotRecordPromptUntilLocalTerminalStarts() {
        let workspace = AgentWorkspaceModel()
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "implement this"

        workspace.submit(to: terminal)

        XCTAssertTrue(workspace.submittedPrompts.isEmpty)
        XCTAssertEqual(workspace.submissionError, "The local terminal is still opening.")
    }
}
