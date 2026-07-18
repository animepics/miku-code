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
        case .codex: Color(red: 0.720, green: 0.780, blue: 0.860)
        case .claude: Color(red: 1.000, green: 0.590, blue: 0.300)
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

enum AgentWorkspaceSection: String, CaseIterable, Identifiable {
    case threads
    case automations
    case skills

    var id: Self { self }

    var title: String {
        switch self {
        case .threads: "Threads"
        case .automations: "Automations"
        case .skills: "Skills"
        }
    }

    var symbol: String {
        switch self {
        case .threads: "folder"
        case .automations: "clock"
        case .skills: "cube"
        }
    }
}

struct AgentThread: Identifiable, Equatable {
    let id: UUID
    var title: String
    var promptCount: Int
}

struct AgentRunRequest: Equatable {
    let provider: AgentProvider
    let approval: AgentApproval
    let prompt: String

    init?(provider: AgentProvider, approval: AgentApproval, prompt: String) {
        guard provider.supportsApproval else { return nil }
        guard !prompt.isEmpty else { return nil }
        guard prompt.unicodeScalars.allSatisfy({ scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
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
            return "codex exec --sandbox \(sandbox) -- \(Self.quote(prompt))"
        case .claude:
            let permissionMode = switch approval {
            case .plan: "plan"
            case .accept: "acceptEdits"
            case .auto: "bypassPermissions"
            }
            return "claude --permission-mode \(permissionMode) -- \(Self.quote(prompt))"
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

    @Published var provider = AgentProvider.codex
    @Published var approval = AgentApproval.accept
    @Published var prompt = ""
    @Published var selectedSection: AgentWorkspaceSection = .threads
    @Published private(set) var threads: [AgentThread]
    @Published private(set) var selectedThreadID: UUID
    @Published private(set) var submittedPrompts: [AgentPrompt] = []
    @Published private(set) var pendingPrompt: AgentPrompt?
    private(set) var pendingPromptDeliveryToken: UUID?
    @Published var isTerminalPresented = false
    @Published private(set) var submissionError: String?
    private let startRequest: RequestStarter
    private var promptHistory: [UUID: [AgentPrompt]] = [:]

    init(startRequest: @escaping RequestStarter = { terminalSession, request in
        LocalPTYAgentRunner(terminalSession: terminalSession).start(request)
    }) {
        self.startRequest = startRequest
        let firstThread = AgentThread(id: UUID(), title: "New thread", promptCount: 0)
        threads = [firstThread]
        selectedThreadID = firstThread.id
        promptHistory[firstThread.id] = []
    }

    func selectSection(_ section: AgentWorkspaceSection) {
        selectedSection = section
    }

    func hideTerminal() {
        isTerminalPresented = false
    }

    func newThread() {
        guard pendingPrompt == nil else { return }
        let thread = AgentThread(id: UUID(), title: "New thread", promptCount: 0)
        threads.insert(thread, at: 0)
        selectedThreadID = thread.id
        promptHistory[thread.id] = []
        submittedPrompts = []
        pendingPrompt = nil
        pendingPromptDeliveryToken = nil
        prompt = ""
        submissionError = nil
        selectedSection = .threads
    }

    func selectThread(_ threadID: UUID) {
        guard pendingPrompt == nil else { return }
        guard threads.contains(where: { $0.id == threadID }) else { return }
        selectedThreadID = threadID
        submittedPrompts = promptHistory[threadID] ?? []
        pendingPrompt = nil
        pendingPromptDeliveryToken = nil
        prompt = ""
        submissionError = nil
        selectedSection = .threads
    }

    func submit(to terminalSession: TerminalSessionModel) {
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
        let agentPrompt = AgentPrompt(provider: provider, approval: approval, text: text)
        guard let submission = startRequest(terminalSession, request) else {
            submissionError = terminalSession.isRunning
                ? "The local terminal could not accept this prompt."
                : "The local terminal is still opening."
            return
        }
        switch submission.delivery {
        case .delivered:
            recordSubmittedPrompt(agentPrompt)
        case .queued:
            pendingPrompt = agentPrompt
            pendingPromptDeliveryToken = submission.deliveryToken
        }
        prompt = ""
        submissionError = nil
        isTerminalPresented = true
    }

    private func recordSubmittedPrompt(_ agentPrompt: AgentPrompt) {
        submittedPrompts.append(agentPrompt)
        promptHistory[selectedThreadID, default: []].append(agentPrompt)
        guard let index = threads.firstIndex(where: { $0.id == selectedThreadID }) else { return }
        if threads[index].title == "New thread" {
            threads[index].title = String(agentPrompt.text.prefix(32))
        }
        threads[index].promptCount = submittedPrompts.count
    }

    var isAwaitingPromptDelivery: Bool {
        pendingPrompt != nil
    }

    var isComposerInteractionEnabled: Bool {
        pendingPrompt == nil
    }

    private func receiveInputDelivery(_ update: TerminalInputDeliveryUpdate) {
        guard let pendingPrompt else { return }
        switch update {
        case let .delivered(deliveryToken):
            guard deliveryToken == pendingPromptDeliveryToken else { return }
            recordSubmittedPrompt(pendingPrompt)
            self.pendingPrompt = nil
            pendingPromptDeliveryToken = nil
            submissionError = nil
        case let .failed(deliveryToken, _):
            guard deliveryToken == pendingPromptDeliveryToken else { return }
            failPendingPrompt(pendingPrompt)
        case .sessionEnded:
            failPendingPrompt(pendingPrompt)
        }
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
