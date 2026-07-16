import SwiftUI

struct TerminalSearchOverlay: View {
    @Binding var query: String
    let matchCount: Int
    let activeMatchIndex: Int?
    @FocusState.Binding var isFocused: Bool
    let onNext: () -> Void
    let onPrevious: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: MikuVisualTokens.space2) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MikuVisualTokens.agentMeta)
            searchField
            if !query.isEmpty {
                Text(matchLabel)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(MikuVisualTokens.agentMeta)
                    .accessibilityLabel("\(matchCount) search results")
            }
        }
        .padding(.horizontal, MikuVisualTokens.space3)
        .frame(height: 32)
        .background(MikuVisualTokens.bubbleTop.opacity(0.98), in: Capsule())
        .overlay {
            Capsule().stroke(MikuVisualTokens.mikuTeal.opacity(0.72), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in terminal")
        .accessibilityHint("Enter advances. Up and down change the result. Escape closes search.")
    }

    private var matchLabel: String {
        guard let activeMatchIndex else { return "0/\(matchCount)" }
        return "\(activeMatchIndex + 1)/\(matchCount)"
    }

    private var searchField: some View {
        TextField("Find in terminal", text: $query)
            .textFieldStyle(.plain)
            .font(.system(size: 12, weight: .regular, design: .monospaced))
            .foregroundStyle(MikuVisualTokens.terminalText)
            .frame(width: 170)
            .focused($isFocused)
            .onSubmit(onNext)
            .onExitCommand(perform: onClose)
            .onKeyPress { keyPress in
                let modifiers = keyPress.modifiers.intersection([
                    .command,
                    .shift,
                    .option,
                    .control
                ])
                guard keyPress.characters.lowercased() == "g",
                      modifiers == .command || modifiers == [.command, .shift]
                else {
                    return .ignored
                }
                if modifiers.contains(.shift) {
                    onPrevious()
                } else {
                    onNext()
                }
                return .handled
            }
            .onMoveCommand { direction in
                if direction == .up {
                    onPrevious()
                } else if direction == .down {
                    onNext()
                }
            }
    }
}
