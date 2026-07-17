import XCTest
@testable import MikuCodeApp

final class AgentRunRequestTests: XCTestCase {
    func testCodexCommandUsesApprovalSandbox() {
        let plan = AgentRunRequest(provider: .codex, approval: .plan, prompt: "inspect")
        let accept = AgentRunRequest(provider: .codex, approval: .accept, prompt: "edit")
        let auto = AgentRunRequest(provider: .codex, approval: .auto, prompt: "ship")

        XCTAssertEqual(plan.shellCommand, "codex exec --sandbox read-only 'inspect'")
        XCTAssertEqual(accept.shellCommand, "codex exec --sandbox workspace-write 'edit'")
        XCTAssertEqual(auto.shellCommand, "codex exec --sandbox danger-full-access 'ship'")
    }

    func testClaudeCommandUsesMatchingPermissionMode() {
        let request = AgentRunRequest(
            provider: .claude,
            approval: .accept,
            prompt: "make the change"
        )

        XCTAssertEqual(
            request.shellCommand,
            "claude --permission-mode acceptEdits 'make the change'"
        )
    }

    func testCommandQuotesSingleQuotesInPrompt() {
        let request = AgentRunRequest(
            provider: .openCode,
            approval: .plan,
            prompt: "fix user's command"
        )

        XCTAssertEqual(request.shellCommand, "opencode run 'fix user'\"'\"'s command'")
    }
}
