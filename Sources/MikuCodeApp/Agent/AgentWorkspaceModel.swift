import Foundation
import SwiftUI

enum AgentProvider: String, CaseIterable, Identifiable {
    case codex
    case claude
    case pi
    case openCode

    var id: Self { self }

    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .pi: "Pi"
        case .openCode: "OpenCode"
        }
    }

    var tint: Color {
        switch self {
        case .codex: Color(red: 0.880, green: 0.905, blue: 0.930)
        case .claude: Color(red: 0.851, green: 0.467, blue: 0.341)
        case .pi: Color(red: 0.740, green: 0.520, blue: 1.000)
        case .openCode: Color(red: 0.400, green: 0.880, blue: 0.650)
        }
    }

    var symbol: String {
        switch self {
        case .codex: "circle.hexagongrid.fill"
        case .claude: "sun.max.fill"
        case .pi: "circle.grid.cross.fill"
        case .openCode: "chevron.left.forwardslash.chevron.right"
        }
    }

    var supportsApproval: Bool {
        self == .codex || self == .claude
    }
}

enum AgentApproval: String, CaseIterable, Identifiable {
    case plan
    case accept
    case auto

    var id: Self { self }

    var title: String {
        switch self {
        case .plan: "Plan"
        case .accept: "Accept"
        case .auto: "Auto"
        }
    }

    var tint: Color {
        switch self {
        case .plan: Color(red: 0.640, green: 0.610, blue: 1.000)
        case .accept: Color(red: 0.310, green: 0.820, blue: 1.000)
        case .auto: Color(red: 1.000, green: 0.690, blue: 0.300)
        }
    }

    var symbol: String {
        switch self {
        case .plan: "map.fill"
        case .accept: "checkmark.shield.fill"
        case .auto: "bolt.fill"
        }
    }
}

struct AgentRunRequest: Equatable {
    let provider: AgentProvider
    let approval: AgentApproval
    let prompt: String

    init?(provider: AgentProvider, approval: AgentApproval, prompt: String) {
        guard provider.supportsApproval else { return nil }
        guard !prompt.isEmpty else { return nil }
        // Allow multi-line prompts: newline (0x0A) and tab (0x09) are the only
        // control characters the multi-line composer can produce and both stay
        // literal inside POSIX single-quote wrapping. Every other control/escape
        // byte (e.g. Ctrl-C, ESC) remains rejected so it cannot reach the shell.
        guard prompt.unicodeScalars.allSatisfy({ scalar in
            (scalar.value >= 0x20 && scalar.value != 0x7F)
                || scalar.value == 0x0A
                || scalar.value == 0x09
        }) else {
            return nil
        }
        self.provider = provider
        self.approval = approval
        self.prompt = prompt
    }

    /// The non-interactive structured-output invocation for one agent turn.
    /// Both CLIs stream JSONL on stdout, which the app renders as the main
    /// conversation transcript; the integrated terminal is not involved.
    var headlessCommand: String {
        switch provider {
        case .codex:
            let sandbox = switch approval {
            case .plan: "read-only"
            case .accept: "workspace-write"
            case .auto: "danger-full-access"
            }
            // --skip-git-repo-check: threads may run in non-git folders; the
            // sandbox still bounds what the run can touch.
            return "codex exec --json --skip-git-repo-check --sandbox \(sandbox) \(Self.quote(prompt))"
        case .claude:
            let permissionMode = switch approval {
            case .plan: "plan"
            case .accept: "acceptEdits"
            case .auto: "bypassPermissions"
            }
            return "claude -p --verbose --output-format stream-json"
                + " --permission-mode \(permissionMode) \(Self.quote(prompt))"
        case .pi, .openCode:
            preconditionFailure("Unsupported provider cannot create a run request.")
        }
    }

    private static func quote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

@MainActor
final class AgentWorkspaceModel: ObservableObject {
    typealias RunnerFactory = @MainActor (AgentRunRequest, URL?) -> AgentRunProcess

    enum RunLifecycle: Equatable {
        case idle
        case running
    }

    @Published var provider = AgentProvider.codex
    @Published var approval = AgentApproval.accept
    @Published var prompt = ""
    /// The conversation rendered in the main agent view: prompts, streamed
    /// assistant messages, tool/code-change events, and run notices.
    @Published private(set) var transcript: [AgentTranscriptItem] = []
    /// The auxiliary terminal panel. Only the user opens or closes it; agent
    /// runs never force it open.
    @Published var isTerminalPresented = false
    @Published private(set) var submissionError: String?
    @Published private(set) var runLifecycle: RunLifecycle = .idle
    /// Fires after the transcript changes so the session store can persist
    /// thread titles/history.
    var onTranscriptChanged: (() -> Void)?
    private let makeRunner: RunnerFactory
    private var activeRun: AgentRunProcess?

    init(
        makeRunner: @escaping RunnerFactory = { request, workingDirectory in
            HeadlessAgentRunner(request: request, workingDirectory: workingDirectory)
        }
    ) {
        self.makeRunner = makeRunner
    }

    /// Prompts recorded in transcript order; the first one titles the thread.
    var submittedPrompts: [AgentPrompt] {
        transcript.compactMap {
            if case let .prompt(prompt) = $0 { return prompt }
            return nil
        }
    }

    /// True when a new prompt may be submitted: no agent run is in flight.
    var isRunGateOpen: Bool {
        runLifecycle == .idle
    }

    func submit(workingDirectory: URL?) {
        guard runLifecycle == .idle else {
            submissionError = "An agent run is already in progress."
            return
        }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let request = AgentRunRequest(provider: provider, approval: approval, prompt: text) else {
            submissionError = provider.supportsApproval
                ? "Prompt contains unsupported control characters."
                : "This provider is not available in the current workspace."
            return
        }
        let runner = makeRunner(request, workingDirectory)
        runner.onEvent = { [weak self] event in
            self?.receive(event)
        }
        runner.onCompletion = { [weak self] outcome in
            self?.finishRun(with: outcome)
        }
        guard runner.launch() else {
            submissionError = "The \(provider.title) CLI could not be launched."
            return
        }
        activeRun = runner
        runLifecycle = .running
        transcript.append(.prompt(AgentPrompt(provider: provider, approval: approval, text: text)))
        prompt = ""
        submissionError = nil
        onTranscriptChanged?()
    }

    func cancelRun() {
        activeRun?.cancel()
    }

    /// Rebuilds the transcript from persisted thread state. Only meaningful on a
    /// freshly created model (restore happens before any live submission).
    func restoreTranscript(
        items: [AgentTranscriptItem],
        provider: AgentProvider,
        approval: AgentApproval
    ) {
        guard transcript.isEmpty else { return }
        transcript = items
        self.provider = provider
        self.approval = approval
    }

    private func receive(_ event: AgentStreamEvent) {
        switch event {
        case let .assistantText(text):
            // Consecutive text blocks of one turn read as a single message.
            if case let .assistant(message) = transcript.last {
                transcript[transcript.count - 1] = .assistant(
                    AgentAssistantMessage(
                        id: message.id,
                        provider: message.provider,
                        text: message.text + "\n\n" + text
                    )
                )
            } else {
                transcript.append(.assistant(AgentAssistantMessage(provider: provider, text: text)))
            }
        case let .toolUse(name, detail):
            transcript.append(.tool(AgentToolEvent(name: name, detail: detail)))
        case let .completed(isError, summary):
            if isError {
                let text = summary?.isEmpty == false ? summary! : "The agent reported an error."
                transcript.append(.notice(AgentRunNotice(text: text, isError: true)))
            }
        }
        // Deliberately no onTranscriptChanged here: persisting on every stream
        // event rewrites the whole session index per token/tool call. The run's
        // transcript is durably saved once, when the run finishes.
    }

    private func finishRun(with outcome: AgentRunOutcome) {
        guard runLifecycle == .running else { return }
        runLifecycle = .idle
        activeRun = nil
        switch outcome {
        case .exited(0):
            break
        case let .exited(status):
            appendFailureNoticeIfMissing("The agent exited with status \(status).")
        case .terminated:
            appendFailureNoticeIfMissing("The agent run was stopped.")
        }
        onTranscriptChanged?()
    }

    /// A stream-level error event may already describe the failure; only add
    /// the generic exit notice when the transcript ends without one.
    private func appendFailureNoticeIfMissing(_ text: String) {
        if case let .notice(notice) = transcript.last, notice.isError {
            return
        }
        transcript.append(.notice(AgentRunNotice(text: text, isError: true)))
    }
}

struct AgentPrompt: Identifiable {
    let id = UUID()
    let provider: AgentProvider
    let approval: AgentApproval
    let text: String
}
