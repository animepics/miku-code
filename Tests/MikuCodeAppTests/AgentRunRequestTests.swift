import XCTest
@testable import MikuCodeApp

@MainActor
final class AgentRunRequestTests: XCTestCase {
    func testCodexCommandUsesApprovalSandboxAndStructuredOutput() throws {
        let plan = try XCTUnwrap(AgentRunRequest(provider: .codex, approval: .plan, prompt: "inspect"))
        let accept = try XCTUnwrap(AgentRunRequest(provider: .codex, approval: .accept, prompt: "edit"))
        let auto = try XCTUnwrap(AgentRunRequest(provider: .codex, approval: .auto, prompt: "ship"))

        XCTAssertEqual(
            plan.headlessCommand,
            "codex exec --json --skip-git-repo-check --sandbox read-only 'inspect'"
        )
        XCTAssertEqual(
            accept.headlessCommand,
            "codex exec --json --skip-git-repo-check --sandbox workspace-write 'edit'"
        )
        XCTAssertEqual(
            auto.headlessCommand,
            "codex exec --json --skip-git-repo-check --sandbox danger-full-access 'ship'"
        )
    }

    func testClaudeCommandStreamsJSONWithMatchingPermissionMode() throws {
        let request = try XCTUnwrap(AgentRunRequest(
            provider: .claude,
            approval: .accept,
            prompt: "make the change"
        ))

        XCTAssertEqual(
            request.headlessCommand,
            "claude -p --verbose --output-format stream-json"
                + " --permission-mode acceptEdits 'make the change'"
        )
    }

    func testCommandQuotesSingleQuotesInPrompt() throws {
        let request = try XCTUnwrap(AgentRunRequest(
            provider: .codex,
            approval: .plan,
            prompt: "fix user's command"
        ))

        XCTAssertEqual(
            request.headlessCommand,
            "codex exec --json --skip-git-repo-check --sandbox read-only 'fix user'\"'\"'s command'"
        )
    }

    func testRejectsUnsupportedProviderAndTerminalControlCharacters() {
        XCTAssertNil(AgentRunRequest(provider: .pi, approval: .auto, prompt: "inspect"))
        XCTAssertNil(AgentRunRequest(provider: .codex, approval: .accept, prompt: "stop\u{0003}now"))
        // ESC (used by terminal escape sequences) must still be rejected even
        // though newline and tab are allowed.
        XCTAssertNil(AgentRunRequest(provider: .codex, approval: .accept, prompt: "esc\u{001B}[2J"))
    }

    func testAllowsMultiLinePromptAndQuotesNewlinesLiterally() throws {
        let request = try XCTUnwrap(AgentRunRequest(
            provider: .codex,
            approval: .accept,
            prompt: "first line\nsecond line\twith tab"
        ))

        XCTAssertEqual(
            request.headlessCommand,
            "codex exec --json --skip-git-repo-check --sandbox workspace-write 'first line\nsecond line\twith tab'"
        )
    }
}

@MainActor
final class AgentWorkspaceModelTests: XCTestCase {
    private func makeWorkspace() -> (AgentWorkspaceModel, RunnerSpy) {
        let spy = RunnerSpy()
        let workspace = AgentWorkspaceModel(makeRunner: { request, workingDirectory in
            spy.record(request: request, workingDirectory: workingDirectory)
        })
        return (workspace, spy)
    }

    func testSubmitRecordsPromptStartsRunAndNeverOpensTerminal() throws {
        let (workspace, spy) = makeWorkspace()
        workspace.prompt = "run A"

        workspace.submit(workingDirectory: URL(fileURLWithPath: "/tmp/project"))

        XCTAssertEqual(workspace.runLifecycle, .running)
        XCTAssertFalse(workspace.isRunGateOpen)
        XCTAssertEqual(workspace.submittedPrompts.map(\.text), ["run A"])
        XCTAssertEqual(workspace.prompt, "")
        // The terminal is auxiliary: submitting must not present it.
        XCTAssertFalse(workspace.isTerminalPresented)
        XCTAssertEqual(try XCTUnwrap(spy.lastRunner).launchCount, 1)
        XCTAssertEqual(spy.lastWorkingDirectory?.path, "/tmp/project")
    }

    func testRunGateBlocksSecondSubmissionWhileAgentRuns() {
        let (workspace, _) = makeWorkspace()
        workspace.prompt = "run A"
        workspace.submit(workingDirectory: nil)

        workspace.prompt = "run B"
        workspace.submit(workingDirectory: nil)

        XCTAssertEqual(workspace.submittedPrompts.map(\.text), ["run A"])
        XCTAssertEqual(workspace.submissionError, "An agent run is already in progress.")
    }

    func testStreamEventsRenderAssistantToolAndErrorItems() throws {
        let (workspace, spy) = makeWorkspace()
        workspace.prompt = "run A"
        workspace.submit(workingDirectory: nil)
        let runner = try XCTUnwrap(spy.lastRunner)

        runner.onEvent?(.assistantText("Looking at the code."))
        runner.onEvent?(.toolUse(name: "Edit", detail: "Sources/App/Main.swift"))
        runner.onEvent?(.assistantText("Done."))
        runner.onCompletion?(.exited(0))

        XCTAssertEqual(workspace.runLifecycle, .idle)
        XCTAssertTrue(workspace.isRunGateOpen)
        XCTAssertEqual(workspace.transcript.count, 4)
        guard case let .prompt(prompt) = workspace.transcript[0],
              case let .assistant(first) = workspace.transcript[1],
              case let .tool(tool) = workspace.transcript[2],
              case let .assistant(second) = workspace.transcript[3] else {
            return XCTFail("Unexpected transcript shape: \(workspace.transcript)")
        }
        XCTAssertEqual(prompt.text, "run A")
        XCTAssertEqual(first.text, "Looking at the code.")
        XCTAssertEqual(tool.name, "Edit")
        XCTAssertEqual(tool.detail, "Sources/App/Main.swift")
        XCTAssertTrue(tool.isCodeChange)
        XCTAssertEqual(second.text, "Done.")
    }

    func testConsecutiveAssistantTextMergesIntoOneMessage() throws {
        let (workspace, spy) = makeWorkspace()
        workspace.prompt = "run A"
        workspace.submit(workingDirectory: nil)
        let runner = try XCTUnwrap(spy.lastRunner)

        runner.onEvent?(.assistantText("First paragraph."))
        runner.onEvent?(.assistantText("Second paragraph."))

        XCTAssertEqual(workspace.transcript.count, 2)
        guard case let .assistant(message) = workspace.transcript[1] else {
            return XCTFail("Expected one merged assistant message")
        }
        XCTAssertEqual(message.text, "First paragraph.\n\nSecond paragraph.")
    }

    func testNonZeroExitAppendsErrorNoticeAndReopensGate() throws {
        let (workspace, spy) = makeWorkspace()
        workspace.prompt = "run A"
        workspace.submit(workingDirectory: nil)

        try XCTUnwrap(spy.lastRunner).onCompletion?(.exited(127))

        XCTAssertEqual(workspace.runLifecycle, .idle)
        guard case let .notice(notice) = try XCTUnwrap(workspace.transcript.last) else {
            return XCTFail("Expected an error notice")
        }
        XCTAssertTrue(notice.isError)
        XCTAssertEqual(notice.text, "The agent exited with status 127.")
    }

    func testStreamErrorEventSuppressesGenericExitNotice() throws {
        let (workspace, spy) = makeWorkspace()
        workspace.prompt = "run A"
        workspace.submit(workingDirectory: nil)
        let runner = try XCTUnwrap(spy.lastRunner)

        runner.onEvent?(.completed(isError: true, summary: "Credit balance too low"))
        runner.onCompletion?(.exited(1))

        let notices = workspace.transcript.compactMap { item -> AgentRunNotice? in
            if case let .notice(notice) = item { return notice }
            return nil
        }
        XCTAssertEqual(notices.map(\.text), ["Credit balance too low"])
    }

    func testLaunchFailureKeepsPromptAndReportsError() {
        let spy = RunnerSpy()
        spy.launchSucceeds = false
        let workspace = AgentWorkspaceModel(makeRunner: { request, workingDirectory in
            spy.record(request: request, workingDirectory: workingDirectory)
        })
        workspace.provider = .claude
        workspace.prompt = "run A"

        workspace.submit(workingDirectory: nil)

        XCTAssertEqual(workspace.runLifecycle, .idle)
        XCTAssertTrue(workspace.transcript.isEmpty)
        XCTAssertEqual(workspace.prompt, "run A")
        XCTAssertEqual(workspace.submissionError, "The Claude CLI could not be launched.")
    }

    func testCancelRunForwardsToActiveRunner() throws {
        let (workspace, spy) = makeWorkspace()
        workspace.prompt = "run A"
        workspace.submit(workingDirectory: nil)

        workspace.cancelRun()

        XCTAssertEqual(try XCTUnwrap(spy.lastRunner).cancelCount, 1)
    }

    /// Cancelling forwards to the runner but does not synchronously reopen the
    /// gate: the runner is the source of truth and reports back via
    /// `onCompletion` once the subprocess actually terminates.
    func testCancelRunKeepsLifecycleRunningUntilRunnerReportsCompletion() throws {
        let (workspace, spy) = makeWorkspace()
        workspace.prompt = "run A"
        workspace.submit(workingDirectory: nil)

        workspace.cancelRun()

        XCTAssertEqual(workspace.runLifecycle, .running)
        XCTAssertFalse(workspace.isRunGateOpen)

        try XCTUnwrap(spy.lastRunner).onCompletion?(.terminated)

        XCTAssertEqual(workspace.runLifecycle, .idle)
        XCTAssertTrue(workspace.isRunGateOpen)
    }

    /// Pins the `.terminated` outcome's notice text and error flag, since the
    /// stop button relies on this to tell the user the run was cancelled.
    func testTerminatedCompletionReopensGateAndAddsStoppedNotice() throws {
        let (workspace, spy) = makeWorkspace()
        workspace.prompt = "run A"
        workspace.submit(workingDirectory: nil)

        try XCTUnwrap(spy.lastRunner).onCompletion?(.terminated)

        XCTAssertEqual(workspace.runLifecycle, .idle)
        XCTAssertTrue(workspace.isRunGateOpen)
        guard case let .notice(notice) = try XCTUnwrap(workspace.transcript.last) else {
            return XCTFail("Expected a stopped notice")
        }
        XCTAssertTrue(notice.isError)
        XCTAssertEqual(notice.text, "The agent run was stopped.")
    }

    func testRestoreTranscriptOnlyAppliesToFreshModel() {
        let (workspace, _) = makeWorkspace()
        let items: [AgentTranscriptItem] = [
            .prompt(AgentPrompt(provider: .claude, approval: .auto, text: "restored")),
            .assistant(AgentAssistantMessage(provider: .claude, text: "reply"))
        ]

        workspace.restoreTranscript(items: items, provider: .claude, approval: .auto)

        XCTAssertEqual(workspace.transcript.count, 2)
        XCTAssertEqual(workspace.provider, .claude)
        XCTAssertEqual(workspace.approval, .auto)

        // A second restore must not clobber the live transcript.
        workspace.restoreTranscript(items: [], provider: .codex, approval: .plan)
        XCTAssertEqual(workspace.transcript.count, 2)
    }
}

final class ComposerActionTests: XCTestCase {
    func testIdleUsesSendModeReflectingCanSubmit() {
        XCTAssertEqual(composerAction(for: .idle, canSubmit: true), .send(enabled: true))
        XCTAssertEqual(composerAction(for: .idle, canSubmit: false), .send(enabled: false))
    }

    func testRunningAlwaysUsesStopModeRegardlessOfCanSubmit() {
        // canSubmit is false in practice once a run starts, but stop mode must
        // not depend on that: it is driven by runLifecycle alone.
        XCTAssertEqual(composerAction(for: .running, canSubmit: false), .stop)
        XCTAssertEqual(composerAction(for: .running, canSubmit: true), .stop)
    }
}

@MainActor
private final class RunnerSpy {
    var launchSucceeds = true
    private(set) var lastRunner: FakeAgentRunProcess?
    private(set) var lastRequest: AgentRunRequest?
    private(set) var lastWorkingDirectory: URL?

    func record(request: AgentRunRequest, workingDirectory: URL?) -> FakeAgentRunProcess {
        let runner = FakeAgentRunProcess(launchSucceeds: launchSucceeds)
        lastRunner = runner
        lastRequest = request
        lastWorkingDirectory = workingDirectory
        return runner
    }
}

@MainActor
private final class FakeAgentRunProcess: AgentRunProcess {
    var onEvent: ((AgentStreamEvent) -> Void)?
    var onCompletion: ((AgentRunOutcome) -> Void)?
    private let launchSucceeds: Bool
    private(set) var launchCount = 0
    private(set) var cancelCount = 0

    init(launchSucceeds: Bool) {
        self.launchSucceeds = launchSucceeds
    }

    func launch() -> Bool {
        launchCount += 1
        return launchSucceeds
    }

    func cancel() {
        cancelCount += 1
    }
}
