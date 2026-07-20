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
        // byte (e.g. Ctrl-C, ESC) remains rejected so it cannot reach the PTY.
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

    var shellCommand: String {
        switch provider {
        case .codex:
            let sandbox = switch approval {
            case .plan: "read-only"
            case .accept: "workspace-write"
            case .auto: "danger-full-access"
            }
            return "codex exec --sandbox \(sandbox) \(Self.quote(prompt))"
        case .claude:
            let permissionMode = switch approval {
            case .plan: "plan"
            case .accept: "acceptEdits"
            case .auto: "bypassPermissions"
            }
            return "claude --permission-mode \(permissionMode) \(Self.quote(prompt))"
        case .pi, .openCode:
            preconditionFailure("Unsupported provider cannot create a run request.")
        }
    }

    private static func quote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

@MainActor
struct LocalPTYAgentRunner {
    let terminalSession: TerminalSessionModel

    func start(_ request: AgentRunRequest) -> TerminalAgentInputSubmission? {
        guard terminalSession.isRunning else { return nil }
        return terminalSession.submitAgentCommand(request.shellCommand)
    }
}

@MainActor
final class AgentWorkspaceModel: ObservableObject {
    typealias RequestStarter = (TerminalSessionModel, AgentRunRequest) -> TerminalAgentInputSubmission?

    enum RunLifecycle: Equatable {
        case idle
        case running
    }

    @Published var provider = AgentProvider.codex
    @Published var approval = AgentApproval.accept
    @Published var prompt = ""
    @Published private(set) var submittedPrompts: [AgentPrompt] = []
    @Published private(set) var pendingPrompt: AgentPrompt?
    private(set) var pendingPromptDeliveryToken: UUID?
    @Published var isTerminalPresented = false
    @Published private(set) var submissionError: String?
    @Published private(set) var runLifecycle: RunLifecycle = .idle
    /// Fires after a prompt lands in the transcript so the session store can
    /// persist thread titles/history.
    var onTranscriptChanged: (() -> Void)?
    private let startRequest: RequestStarter
    private let isForegroundCommandRunning: (TerminalSessionModel) -> Bool
    private weak var runTerminalSession: TerminalSessionModel?
    // Guards the run-start race: right after the command is written the shell is
    // still the foreground group (it has not forked the agent yet). We only treat
    // a return-to-shell as completion once we have actually observed the agent
    // take the foreground at least once.
    private var runObservedForegroundCommand = false
    // If the agent never takes the foreground within this grace period (e.g. the
    // binary is missing and the shell printed "command not found"), the run is
    // resolved on the next flush instead of locking the composer forever.
    private let runStartupGrace: Duration
    private var runStartInstant: ContinuousClock.Instant?

    init(
        startRequest: @escaping RequestStarter = { terminalSession, request in
            LocalPTYAgentRunner(terminalSession: terminalSession).start(request)
        },
        isForegroundCommandRunning: @escaping (TerminalSessionModel) -> Bool = { session in
            session.isForegroundCommandRunning()
        },
        runStartupGrace: Duration = .milliseconds(500)
    ) {
        self.startRequest = startRequest
        self.isForegroundCommandRunning = isForegroundCommandRunning
        self.runStartupGrace = runStartupGrace
    }

    func submit(to terminalSession: TerminalSessionModel) {
        // A run must finish (or its queued write must be resolved) before the next
        // prompt may be submitted; otherwise prompt B is written into the busy PTY
        // while agent A still owns it (swallowed by a REPL, or — with codex exec —
        // run as a shell command after codex exits).
        guard runLifecycle == .idle, pendingPrompt == nil else {
            submissionError = "An agent run is already in progress."
            return
        }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let request = AgentRunRequest(provider: provider, approval: approval, prompt: text) else {
            submissionError = provider.supportsApproval
                ? "Prompt contains unsupported terminal control characters."
                : "This provider is not available in the current workspace."
            return
        }
        terminalSession.onInputDeliveryUpdate = { [weak self] update in
            self?.receiveInputDelivery(update)
        }
        terminalSession.onOutputFlush = { [weak self] in
            self?.evaluateRunCompletion()
        }
        runTerminalSession = terminalSession
        let agentPrompt = AgentPrompt(provider: provider, approval: approval, text: text)
        guard let submission = startRequest(terminalSession, request) else {
            submissionError = terminalSession.isRunning
                ? "The local terminal could not accept this prompt."
                : "The local terminal is still opening."
            return
        }
        switch submission.delivery {
        case .delivered:
            submittedPrompts.append(agentPrompt)
            onTranscriptChanged?()
            beginRun(on: terminalSession)
        case .queued:
            pendingPrompt = agentPrompt
            pendingPromptDeliveryToken = submission.deliveryToken
        }
        prompt = ""
        submissionError = nil
        isTerminalPresented = true
    }

    /// Rebuilds the transcript from persisted thread state. Only meaningful on a
    /// freshly created model (restore happens before any live submission).
    func restoreTranscript(
        prompts: [AgentPrompt],
        provider: AgentProvider,
        approval: AgentApproval
    ) {
        guard submittedPrompts.isEmpty, pendingPrompt == nil else { return }
        submittedPrompts = prompts
        self.provider = provider
        self.approval = approval
    }

    var isAwaitingPromptDelivery: Bool {
        pendingPrompt != nil
    }

    var isComposerInteractionEnabled: Bool {
        pendingPrompt == nil
    }

    /// True when a new prompt may be submitted: no queued write in flight and no
    /// agent run currently owning the PTY.
    var isRunGateOpen: Bool {
        pendingPrompt == nil && runLifecycle == .idle
    }

    private func receiveInputDelivery(_ update: TerminalInputDeliveryUpdate) {
        switch update {
        case let .delivered(deliveryToken):
            guard let pendingPrompt, deliveryToken == pendingPromptDeliveryToken else { return }
            submittedPrompts.append(pendingPrompt)
            onTranscriptChanged?()
            self.pendingPrompt = nil
            pendingPromptDeliveryToken = nil
            submissionError = nil
            if let runTerminalSession {
                beginRun(on: runTerminalSession)
            }
        case let .failed(deliveryToken, _):
            guard let pendingPrompt, deliveryToken == pendingPromptDeliveryToken else { return }
            failPendingPrompt(pendingPrompt)
        case .sessionEnded:
            if let pendingPrompt {
                failPendingPrompt(pendingPrompt)
            }
            finishRun()
        }
    }

    private func beginRun(on terminalSession: TerminalSessionModel) {
        runTerminalSession = terminalSession
        runObservedForegroundCommand = false
        runStartInstant = ContinuousClock.now
        runLifecycle = .running
    }

    // Completion detection (single mechanism): the PTY foreground process group.
    // While the agent runs it owns the terminal's foreground group; when it exits
    // the shell reclaims the foreground and redraws its prompt — that prompt is
    // output, so this is re-evaluated on the next flush and the run resolves.
    private func evaluateRunCompletion() {
        guard runLifecycle == .running, let session = runTerminalSession else { return }
        if isForegroundCommandRunning(session) {
            runObservedForegroundCommand = true
            return
        }
        // Foreground is the shell. Only a completion once the agent had actually
        // taken the foreground; before that it simply has not launched yet — unless
        // the startup grace has elapsed, meaning the agent never launched at all
        // (e.g. command not found) and the run must resolve rather than lock the gate.
        guard !runObservedForegroundCommand else {
            finishRun()
            return
        }
        if let runStartInstant, ContinuousClock.now - runStartInstant > runStartupGrace {
            finishRun()
        }
    }

    private func finishRun() {
        guard runLifecycle != .idle else { return }
        runLifecycle = .idle
        runObservedForegroundCommand = false
        runStartInstant = nil
        runTerminalSession = nil
    }

    private func failPendingPrompt(_ pendingPrompt: AgentPrompt) {
        self.pendingPrompt = nil
        pendingPromptDeliveryToken = nil
        provider = pendingPrompt.provider
        approval = pendingPrompt.approval
        prompt = pendingPrompt.text
        submissionError = "The queued prompt was not delivered."
    }
}

struct AgentPrompt: Identifiable {
    let id = UUID()
    let provider: AgentProvider
    let approval: AgentApproval
    let text: String
}
