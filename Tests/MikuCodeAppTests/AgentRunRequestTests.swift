import XCTest
@testable import MikuCodeApp

@MainActor
final class AgentRunRequestTests: XCTestCase {
    func testCodexCommandUsesApprovalSandbox() throws {
        let plan = try XCTUnwrap(AgentRunRequest(provider: .codex, approval: .plan, prompt: "inspect"))
        let accept = try XCTUnwrap(AgentRunRequest(provider: .codex, approval: .accept, prompt: "edit"))
        let auto = try XCTUnwrap(AgentRunRequest(provider: .codex, approval: .auto, prompt: "ship"))

        XCTAssertEqual(plan.shellCommand, "codex exec --sandbox read-only -- 'inspect'")
        XCTAssertEqual(accept.shellCommand, "codex exec --sandbox workspace-write -- 'edit'")
        XCTAssertEqual(auto.shellCommand, "codex exec --sandbox danger-full-access -- 'ship'")
    }

    func testClaudeCommandUsesMatchingPermissionMode() throws {
        let request = try XCTUnwrap(AgentRunRequest(
            provider: .claude,
            approval: .accept,
            prompt: "make the change"
        ))

        XCTAssertEqual(
            request.shellCommand,
            "claude --permission-mode acceptEdits -- 'make the change'"
        )
    }

    func testCommandQuotesSingleQuotesInPrompt() throws {
        let request = try XCTUnwrap(AgentRunRequest(
            provider: .codex,
            approval: .plan,
            prompt: "fix user's command"
        ))

        XCTAssertEqual(request.shellCommand, "codex exec --sandbox read-only -- 'fix user'\"'\"'s command'")
    }

    func testFlagLikePromptCannotOverrideAgentApprovalOptions() throws {
        let codex = try XCTUnwrap(AgentRunRequest(
            provider: .codex,
            approval: .plan,
            prompt: "--dangerously-bypass-approvals-and-sandbox"
        ))
        let claude = try XCTUnwrap(AgentRunRequest(
            provider: .claude,
            approval: .accept,
            prompt: "--dangerously-skip-permissions"
        ))

        XCTAssertTrue(codex.shellCommand.contains("-- '--dangerously-bypass-approvals-and-sandbox'"))
        XCTAssertTrue(claude.shellCommand.contains("-- '--dangerously-skip-permissions'"))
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

    func testQueuedPromptIsRecordedOnlyAfterTerminalDelivery() throws {
        let workspace = AgentWorkspaceModel(startRequest: { _, _ in
            TerminalAgentInputSubmission(delivery: .queued, deliveryToken: UUID())
        })
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "wait for capacity"

        workspace.submit(to: terminal)

        XCTAssertTrue(workspace.submittedPrompts.isEmpty)
        XCTAssertEqual(workspace.pendingPrompt?.text, "wait for capacity")
        XCTAssertTrue(workspace.isAwaitingPromptDelivery)
        XCTAssertFalse(workspace.isComposerInteractionEnabled)

        let token = try XCTUnwrap(workspace.pendingPromptDeliveryToken)
        terminal.onInputDeliveryUpdate?(.delivered(token))

        XCTAssertEqual(workspace.submittedPrompts.map(\.text), ["wait for capacity"])
        XCTAssertNil(workspace.pendingPrompt)
        XCTAssertFalse(workspace.isAwaitingPromptDelivery)
        XCTAssertTrue(workspace.isComposerInteractionEnabled)
    }

    func testQueuedPromptIsRestoredWhenTerminalRejectsItLater() throws {
        let workspace = AgentWorkspaceModel(startRequest: { _, _ in
            TerminalAgentInputSubmission(delivery: .queued, deliveryToken: UUID())
        })
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "retry after failure"

        workspace.submit(to: terminal)
        let token = try XCTUnwrap(workspace.pendingPromptDeliveryToken)
        workspace.provider = .claude
        workspace.approval = .auto
        workspace.prompt = "new draft"
        terminal.onInputDeliveryUpdate?(.failed(token, .systemCall("write", EIO)))

        XCTAssertTrue(workspace.submittedPrompts.isEmpty)
        XCTAssertNil(workspace.pendingPrompt)
        XCTAssertEqual(workspace.prompt, "retry after failure")
        XCTAssertEqual(workspace.provider, .codex)
        XCTAssertEqual(workspace.approval, .accept)
        XCTAssertTrue(workspace.isComposerInteractionEnabled)
        XCTAssertEqual(workspace.submissionError, "The queued prompt was not delivered.")
    }

    func testThreadNavigationCannotOrphanAQueuedPrompt() throws {
        let workspace = AgentWorkspaceModel(startRequest: { _, _ in
            TerminalAgentInputSubmission(delivery: .queued, deliveryToken: UUID())
        })
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        let originalThreadID = workspace.selectedThreadID
        workspace.prompt = "keep this prompt with its thread"
        workspace.submit(to: terminal)

        workspace.newThread()
        workspace.selectThread(UUID())

        XCTAssertEqual(workspace.selectedThreadID, originalThreadID)
        XCTAssertEqual(workspace.pendingPrompt?.text, "keep this prompt with its thread")
    }

    func testStaleDeliveryCannotConfirmNewPendingPrompt() throws {
        let workspace = AgentWorkspaceModel(startRequest: { _, _ in
            TerminalAgentInputSubmission(delivery: .queued, deliveryToken: UUID())
        })
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "only the matching write may confirm this"

        workspace.submit(to: terminal)
        terminal.onInputDeliveryUpdate?(.delivered(UUID()))

        XCTAssertTrue(workspace.submittedPrompts.isEmpty)
        XCTAssertNotNil(workspace.pendingPrompt)
    }

    func testNewThreadCreatesAndSelectsAnEmptyThread() {
        let workspace = AgentWorkspaceModel()
        let originalThreadID = workspace.selectedThreadID

        workspace.newThread()

        XCTAssertEqual(workspace.selectedSection, .threads)
        XCTAssertNotEqual(workspace.selectedThreadID, originalThreadID)
        XCTAssertEqual(workspace.threads.count, 2)
        XCTAssertEqual(workspace.threads.first?.title, "New thread")
        XCTAssertTrue(workspace.submittedPrompts.isEmpty)
        XCTAssertNil(workspace.pendingPrompt)
        XCTAssertTrue(workspace.prompt.isEmpty)
    }

    func testHidingTerminalClearsEmbeddedPresentationState() {
        let workspace = AgentWorkspaceModel()

        workspace.isTerminalPresented = true
        workspace.hideTerminal()

        XCTAssertFalse(workspace.isTerminalPresented)
    }

    func testThreadSelectionRestoresItsPromptHistory() throws {
        let workspace = AgentWorkspaceModel(startRequest: { _, _ in
            TerminalAgentInputSubmission(delivery: .delivered, deliveryToken: UUID())
        })
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "first thread work"
        workspace.submit(to: terminal)
        let firstThreadID = workspace.selectedThreadID

        workspace.newThread()
        let secondThreadID = workspace.selectedThreadID
        workspace.selectThread(firstThreadID)

        XCTAssertEqual(workspace.selectedThreadID, firstThreadID)
        XCTAssertEqual(workspace.submittedPrompts.map { $0.text }, ["first thread work"])

        workspace.selectThread(secondThreadID)
        XCTAssertTrue(workspace.submittedPrompts.isEmpty)
    }

    func testNavigationSectionsAreSelectable() {
        let workspace = AgentWorkspaceModel()

        workspace.selectSection(.automations)
        XCTAssertEqual(workspace.selectedSection, .automations)

        workspace.selectSection(.skills)
        XCTAssertEqual(workspace.selectedSection, .skills)

        workspace.newThread()
        XCTAssertEqual(workspace.selectedSection, .threads)
    }
}
