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
        // ESC (used by terminal escape sequences) must still be rejected even
        // though newline and tab are now allowed.
        XCTAssertNil(AgentRunRequest(provider: .codex, approval: .accept, prompt: "esc\u{001B}[2J"))
    }

    func testAllowsMultiLinePromptAndQuotesNewlinesLiterally() throws {
        let request = try XCTUnwrap(AgentRunRequest(
            provider: .codex,
            approval: .accept,
            prompt: "first line\nsecond line\twith tab"
        ))

        // POSIX single quotes keep newline and tab literal, so the two-line prompt
        // survives the shell wrapping intact as a single argument.
        XCTAssertEqual(
            request.shellCommand,
            "codex exec --sandbox workspace-write 'first line\nsecond line\twith tab'"
        )
    }

    func testRunGateBlocksSecondSubmissionWhileAgentRuns() {
        let probe = ForegroundStateProbe()
        let workspace = AgentWorkspaceModel(
            startRequest: { _, _ in
                TerminalAgentInputSubmission(delivery: .delivered, deliveryToken: UUID())
            },
            isForegroundCommandRunning: { _ in probe.isRunning }
        )
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "run A"

        workspace.submit(to: terminal)

        XCTAssertEqual(workspace.runLifecycle, .running)
        XCTAssertFalse(workspace.isRunGateOpen)
        XCTAssertEqual(workspace.submittedPrompts.map(\.text), ["run A"])

        workspace.prompt = "run B"
        workspace.submit(to: terminal)

        XCTAssertEqual(workspace.submittedPrompts.map(\.text), ["run A"])
        XCTAssertEqual(workspace.submissionError, "An agent run is already in progress.")
    }

    func testRunReturnsToIdleWhenForegroundReturnsToShell() {
        let probe = ForegroundStateProbe()
        let workspace = AgentWorkspaceModel(
            startRequest: { _, _ in
                TerminalAgentInputSubmission(delivery: .delivered, deliveryToken: UUID())
            },
            isForegroundCommandRunning: { _ in probe.isRunning }
        )
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "run A"
        workspace.submit(to: terminal)

        // Startup race: the shell echoes the command line before it forks the
        // agent, so foreground is still the shell — this must NOT end the run.
        probe.isRunning = false
        terminal.onOutputFlush?()
        XCTAssertEqual(workspace.runLifecycle, .running)

        // Agent takes the PTY foreground.
        probe.isRunning = true
        terminal.onOutputFlush?()
        XCTAssertEqual(workspace.runLifecycle, .running)

        // Agent exits, the shell reclaims the foreground and redraws its prompt.
        probe.isRunning = false
        terminal.onOutputFlush?()
        XCTAssertEqual(workspace.runLifecycle, .idle)
        XCTAssertTrue(workspace.isRunGateOpen)
    }

    func testRunResolvesAfterStartupGraceWhenAgentNeverTakesForeground() {
        let probe = ForegroundStateProbe()
        probe.isRunning = false
        let workspace = AgentWorkspaceModel(
            startRequest: { _, _ in
                TerminalAgentInputSubmission(delivery: .delivered, deliveryToken: UUID())
            },
            isForegroundCommandRunning: { _ in probe.isRunning },
            runStartupGrace: .zero
        )
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "run missing-binary"
        workspace.submit(to: terminal)
        XCTAssertEqual(workspace.runLifecycle, .running)

        // The binary never launches ("command not found"): foreground stays the
        // shell on every flush. Past the startup grace the run must resolve
        // instead of locking the composer forever.
        terminal.onOutputFlush?()
        XCTAssertEqual(workspace.runLifecycle, .idle)
        XCTAssertTrue(workspace.isRunGateOpen)
    }

    func testRunStaysRunningWithinStartupGraceWhileForegroundIsStillShell() {
        let probe = ForegroundStateProbe()
        probe.isRunning = false
        let workspace = AgentWorkspaceModel(
            startRequest: { _, _ in
                TerminalAgentInputSubmission(delivery: .delivered, deliveryToken: UUID())
            },
            isForegroundCommandRunning: { _ in probe.isRunning },
            runStartupGrace: .seconds(60)
        )
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "run A"
        workspace.submit(to: terminal)

        // Within the grace window a shell-foreground flush is still the startup
        // race, not a completion.
        terminal.onOutputFlush?()
        XCTAssertEqual(workspace.runLifecycle, .running)
        XCTAssertFalse(workspace.isRunGateOpen)
    }

    func testQueuedPromptStartsRunOnlyAfterDelivery() throws {
        let probe = ForegroundStateProbe()
        let workspace = AgentWorkspaceModel(
            startRequest: { _, _ in
                TerminalAgentInputSubmission(delivery: .queued, deliveryToken: UUID())
            },
            isForegroundCommandRunning: { _ in probe.isRunning }
        )
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "queued run"
        workspace.submit(to: terminal)

        XCTAssertEqual(workspace.runLifecycle, .idle)
        XCTAssertFalse(workspace.isRunGateOpen)

        let token = try XCTUnwrap(workspace.pendingPromptDeliveryToken)
        terminal.onInputDeliveryUpdate?(.delivered(token))

        XCTAssertEqual(workspace.runLifecycle, .running)
        XCTAssertFalse(workspace.isRunGateOpen)
    }

    func testSessionEndResetsRunToIdle() {
        let probe = ForegroundStateProbe()
        probe.isRunning = true
        let workspace = AgentWorkspaceModel(
            startRequest: { _, _ in
                TerminalAgentInputSubmission(delivery: .delivered, deliveryToken: UUID())
            },
            isForegroundCommandRunning: { _ in probe.isRunning }
        )
        let terminal = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        workspace.prompt = "run A"
        workspace.submit(to: terminal)
        XCTAssertEqual(workspace.runLifecycle, .running)

        terminal.onInputDeliveryUpdate?(.sessionEnded)

        XCTAssertEqual(workspace.runLifecycle, .idle)
        XCTAssertTrue(workspace.isRunGateOpen)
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
}

@MainActor
private final class ForegroundStateProbe {
    var isRunning = false
}
