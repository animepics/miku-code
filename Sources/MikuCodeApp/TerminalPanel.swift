import AppKit
import SwiftUI

struct TerminalPanel: View {
    private let pageSize = 10

    @StateObject private var session = TerminalSessionModel()
    @State private var input = ""
    @State private var searchQuery = ""
    @State private var pageIndex = 0
    @State private var activeMatchIndex: Int?
    @State private var followsLatestPage = true
    @FocusState private var inputIsFocused: Bool
    @FocusState private var searchIsFocused: Bool

    private var searchResults: TerminalSearchResults {
        TerminalSearchResults(lines: session.snapshot.lines, query: searchQuery)
    }

    private var page: TerminalPageSlice {
        TerminalPager.page(
            lines: session.snapshot.lines,
            requestedPage: pageIndex,
            pageSize: pageSize
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            Divider().overlay(.white.opacity(0.09))
            searchBar
            output
            pageBar
            inputBar
        }
        .padding(.leading, 18)
        .padding(.trailing, 30)
        .padding(.vertical, 15)
        .background(SpeechBubbleShape().fill(.black.opacity(0.54)))
        .overlay(SpeechBubbleShape().stroke(.white.opacity(0.12), lineWidth: 1))
        .onAppear {
            session.start()
            DispatchQueue.main.async { inputIsFocused = true }
        }
        .onDisappear { session.stop() }
        .onReceive(session.$snapshot) { snapshot in
            let latest = lastPageIndex(lineCount: snapshot.lines.count)
            if followsLatestPage {
                pageIndex = latest
            } else {
                pageIndex = min(pageIndex, latest)
            }
            if let activeMatchIndex,
               !searchResults.matches.indices.contains(activeMatchIndex) {
                self.activeMatchIndex = nil
            }
        }
        .onChange(of: searchQuery) { _, _ in
            activeMatchIndex = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Local shell terminal")
    }

    private var header: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(session.isRunning ? Color.green.opacity(0.8) : Color.orange.opacity(0.8))
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(session.statusText)
                .lineLimit(1)
            Spacer(minLength: 4)
            compactButton("Interrupt", systemImage: "stop.fill") {
                session.interrupt()
                inputIsFocused = true
            }
            .disabled(!session.isRunning)
            .keyboardShortcut(".", modifiers: .command)
            compactButton("Clear", systemImage: "eraser") { clear() }
                .keyboardShortcut("k", modifiers: .command)
        }
        .font(.system(.caption2, design: .monospaced, weight: .bold))
        .foregroundStyle(.white.opacity(0.58))
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.white.opacity(0.4))
                .accessibilityHidden(true)
            TextField("Search output", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .focused($searchIsFocused)
                .onSubmit { jump(.forward) }
                .accessibilityHint("Press Return to jump to the next match")
            Text(matchLabel)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.42))
                .frame(minWidth: 28, alignment: .trailing)
            compactButton("Previous match", systemImage: "chevron.up") {
                jump(.backward)
            }
            .disabled(searchResults.matches.isEmpty)
            .keyboardShortcut("g", modifiers: [.command, .shift])
            compactButton("Next match", systemImage: "chevron.down") {
                jump(.forward)
            }
            .disabled(searchResults.matches.isEmpty)
            .keyboardShortcut("g", modifiers: .command)
            Button(action: { searchIsFocused = true }) { EmptyView() }
                .buttonStyle(.plain)
                .frame(width: 0, height: 0)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
    }

    private var output: some View {
        SelectableTerminalOutput(
            page: page,
            searchResults: searchResults,
            activeMatchIndex: activeMatchIndex,
            onPageUp: { movePage(by: -1) },
            onPageDown: { movePage(by: 1) },
            onFind: { searchIsFocused = true },
            onNextMatch: { jump(.forward) },
            onPreviousMatch: { jump(.backward) },
            onClear: { clear() },
            onRawInput: { session.sendRawInput($0) },
            onPaste: { session.sendPaste($0) },
            onResize: { columns, rows in
                session.resize(columns: columns, rows: rows)
            }
        )
        .frame(minHeight: 176, idealHeight: 190, maxHeight: 210)
        .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(.white.opacity(0.07), lineWidth: 1)
        )
        .accessibilityLabel("Terminal output")
        .accessibilityHint("Selectable output. Page Up and Page Down navigate output pages.")
    }

    private var pageBar: some View {
        HStack(spacing: 8) {
            compactButton("Previous page", systemImage: "arrow.up.to.line") {
                movePage(by: -1)
            }
            .disabled(page.pageIndex == 0)
            .keyboardShortcut(.pageUp, modifiers: [])
            compactButton("Next page", systemImage: "arrow.down.to.line") {
                movePage(by: 1)
            }
            .disabled(page.pageIndex + 1 >= page.pageCount)
            .keyboardShortcut(.pageDown, modifiers: [])
            Text("PAGE \(page.pageIndex + 1)/\(page.pageCount)")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.42))
            Spacer()
            if !followsLatestPage {
                Button("LATEST") {
                    followsLatestPage = true
                    pageIndex = page.pageCount - 1
                }
                .buttonStyle(.plain)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(Color.cyan.opacity(0.74))
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 7) {
            Text("❯")
                .font(.system(.body, design: .monospaced, weight: .bold))
                .foregroundStyle(Color.cyan.opacity(0.8))
                .accessibilityHidden(true)
            TextField("Type a command", text: $input)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .focused($inputIsFocused)
                .disabled(!session.isRunning)
                .onSubmit { submit() }
                .accessibilityHint("Press Return to send this command to the shell")
            compactButton("Send command", systemImage: "return") { submit() }
                .disabled(!session.isRunning)
            Button(action: { inputIsFocused = true }) { EmptyView() }
                .buttonStyle(.plain)
                .frame(width: 0, height: 0)
                .keyboardShortcut("l", modifiers: .command)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
    }

    private var matchLabel: String {
        guard !searchResults.matches.isEmpty else { return "0" }
        return "\((activeMatchIndex ?? -1) + 1)/\(searchResults.matches.count)"
    }

    private func compactButton(
        _ label: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 15, height: 15)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.58))
        .accessibilityLabel(label)
    }

    private func submit() {
        session.submit(input)
        input = ""
        followsLatestPage = true
        pageIndex = page.pageCount - 1
        inputIsFocused = true
    }

    private func clear() {
        session.clear()
        pageIndex = 0
        activeMatchIndex = nil
        followsLatestPage = true
        inputIsFocused = true
    }

    private func movePage(by delta: Int) {
        let destination = min(max(0, page.pageIndex + delta), page.pageCount - 1)
        pageIndex = destination
        followsLatestPage = destination == page.pageCount - 1
    }

    private func jump(_ direction: TerminalSearchDirection) {
        guard let next = searchResults.next(after: activeMatchIndex, direction: direction),
              let destination = searchResults.pageIndex(forMatch: next, pageSize: pageSize)
        else { return }
        activeMatchIndex = next
        pageIndex = destination
        followsLatestPage = false
    }

    private func lastPageIndex(lineCount: Int) -> Int {
        max(0, Int(ceil(Double(lineCount) / Double(pageSize))) - 1)
    }
}
