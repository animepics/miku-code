import Foundation

/// One rendered row of a thread's conversation: the user's prompt, a streamed
/// assistant message, a tool/code-change event, or a run-level notice.
enum AgentTranscriptItem: Identifiable {
    case prompt(AgentPrompt)
    case assistant(AgentAssistantMessage)
    case tool(AgentToolEvent)
    case notice(AgentRunNotice)

    var id: UUID {
        switch self {
        case let .prompt(prompt): prompt.id
        case let .assistant(message): message.id
        case let .tool(event): event.id
        case let .notice(notice): notice.id
        }
    }
}

struct AgentAssistantMessage: Identifiable {
    let id: UUID
    let provider: AgentProvider
    var text: String

    init(id: UUID = UUID(), provider: AgentProvider, text: String) {
        self.id = id
        self.provider = provider
        self.text = text
    }
}

struct AgentToolEvent: Identifiable {
    let id: UUID
    let name: String
    let detail: String?

    init(id: UUID = UUID(), name: String, detail: String?) {
        self.id = id
        self.name = name
        self.detail = detail
    }

    /// Tools that modify files render as code-change rows in the transcript.
    var isCodeChange: Bool {
        ["edit", "write", "multiedit", "notebookedit", "apply_patch"]
            .contains(name.lowercased())
    }
}

struct AgentRunNotice: Identifiable {
    let id: UUID
    let text: String
    let isError: Bool

    init(id: UUID = UUID(), text: String, isError: Bool) {
        self.id = id
        self.text = text
        self.isError = isError
    }
}
