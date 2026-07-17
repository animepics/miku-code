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

    func start(_ request: AgentRunRequest) -> Bool {
        guard terminalSession.isRunning else { return false }
        return terminalSession.submit(request.shellCommand)
    }
}

@MainActor
final class AgentWorkspaceModel: ObservableObject {
    @Published var provider = AgentProvider.codex
    @Published var approval = AgentApproval.accept
    @Published var prompt = ""
    @Published private(set) var submittedPrompts: [AgentPrompt] = []
    @Published var isTerminalPresented = false
    @Published private(set) var submissionError: String?

    func submit(to terminalSession: TerminalSessionModel) {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let request = AgentRunRequest(provider: provider, approval: approval, prompt: text) else {
            submissionError = provider.supportsApproval
                ? "Prompt contains unsupported terminal control characters."
                : "This provider is not available in the current workspace."
            return
        }
        guard LocalPTYAgentRunner(terminalSession: terminalSession).start(request) else {
            submissionError = terminalSession.isRunning
                ? "The local terminal could not accept this prompt."
                : "The local terminal is still opening."
            return
        }
        submittedPrompts.append(AgentPrompt(provider: provider, approval: approval, text: text))
        prompt = ""
        submissionError = nil
        isTerminalPresented = true
    }
}

struct AgentPrompt: Identifiable {
    let id = UUID()
    let provider: AgentProvider
    let approval: AgentApproval
    let text: String
}
