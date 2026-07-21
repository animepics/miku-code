import AppKit
import SwiftUI

struct TerminalPanel: View {
    @ObservedObject var session: TerminalSessionModel
    let focusRequestID: Int
    let onFocus: () -> Void
    let onClose: () -> Void
    let onResize: (TerminalBubbleResizeEdge, CGSize) -> Void
    let onResizeEnded: () -> Void
    let rendererPolicy: TerminalRendererPolicy
    let showsChrome: Bool
    let showsResizeHandles: Bool

    @State private var pageIndex = 0
    @State private var pageSize = 24
    @State private var followsLatestPage = true
    @State private var isSearchPresented = false
    @State private var searchQuery = ""
    @State private var activeSearchMatchIndex: Int?
    @State private var activeSearchMatchIdentity: TerminalFinderMatchIdentity?
    @FocusState private var isSearchFieldFocused: Bool

    init(
        session: TerminalSessionModel,
        focusRequestID: Int,
        onFocus: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onResize: @escaping (TerminalBubbleResizeEdge, CGSize) -> Void,
        onResizeEnded: @escaping () -> Void,
        rendererPolicy: TerminalRendererPolicy = .automatic,
        showsChrome: Bool = true,
        showsResizeHandles: Bool = true
    ) {
        self.session = session
        self.focusRequestID = focusRequestID
        self.onFocus = onFocus
        self.onClose = onClose
        self.onResize = onResize
        self.onResizeEnded = onResizeEnded
        self.rendererPolicy = rendererPolicy
        self.showsChrome = showsChrome
        self.showsResizeHandles = showsResizeHandles
    }

    private var page: TerminalPageSlice {
        TerminalPager.page(
            lines: session.snapshot.lines,
            requestedPage: pageIndex,
            pageSize: pageSize
        )
    }

    private var searchResults: TerminalSearchResults {
        TerminalSearchResults(lines: session.snapshot.lines, query: searchQuery)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsChrome {
                TerminalHeader(isRunning: session.isRunning, onClose: onClose)
            }
            SelectableTerminalOutput(
                page: page,
                searchResults: searchResults,
                activeSearchMatchIndex: activeSearchMatchIndex,
                cursor: visibleCursor,
                focusRequestID: focusRequestID,
                rendererPolicy: rendererPolicy,
                onFocus: onFocus,
                onPageUp: { movePage(by: -1) },
                onPageDown: { movePage(by: 1) },
                onFind: beginSearch,
                onFindNext: { advanceSearch(.forward) },
                onFindPrevious: { advanceSearch(.backward) },
                onDismissFind: isSearchPresented ? { endSearch() } : nil,
                onInterrupt: { session.interrupt() },
                onClear: { clear() },
                onRawInput: { session.sendRawInput($0) },
                onPaste: { session.sendPaste($0) },
                onResize: resizeTerminal
            )
            .padding(.leading, MikuVisualTokens.space6)
            .padding(.trailing, MikuVisualTokens.space8)
            .padding(.bottom, MikuVisualTokens.space6)
        }
        .overlay(alignment: .topTrailing) {
            if isSearchPresented {
                TerminalSearchOverlay(
                    query: $searchQuery,
                    matchCount: searchResults.matches.count,
                    activeMatchIndex: activeSearchMatchIndex,
                    isFocused: $isSearchFieldFocused,
                    onNext: { advanceSearch(.forward) },
                    onPrevious: { advanceSearch(.backward) },
                    onClose: endSearch
                )
                .padding(.top, MikuVisualTokens.space2)
                .padding(.trailing, MikuVisualTokens.space6)
            }
        }
        .modifier(TerminalPanelChrome(
            isEnabled: showsChrome,
            showsResizeHandles: showsResizeHandles,
            onResize: onResize,
            onResizeEnded: onResizeEnded
        ))
        .onReceive(session.$snapshot) { snapshot in
            let latest = lastPageIndex(lineCount: snapshot.lines.count)
            if let activeSearchMatchIdentity {
                let results = TerminalSearchResults(lines: snapshot.lines, query: searchQuery)
                guard let anchor = TerminalFinderPageAnchor.anchor(
                    for: activeSearchMatchIdentity,
                    results: results,
                    lines: snapshot.lines,
                    pageSize: pageSize
                ) else {
                    activeSearchMatchIndex = nil
                    self.activeSearchMatchIdentity = nil
                    pageIndex = followsLatestPage ? latest : min(pageIndex, latest)
                    return
                }
                activeSearchMatchIndex = anchor.matchIndex
                pageIndex = anchor.pageIndex
                followsLatestPage = false
                return
            }
            if activeSearchMatchIndex != nil {
                activeSearchMatchIndex = nil
            }
            pageIndex = followsLatestPage ? latest : min(pageIndex, latest)
        }
        .onChange(of: searchQuery) { _, _ in
            activeSearchMatchIndex = nil
            activeSearchMatchIdentity = nil
            advanceSearch(.forward)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Local shell terminal")
        .accessibilityHint("Direct keyboard input. Output is selectable.")
    }

    private var visibleCursor: TerminalCursor? {
        guard followsLatestPage else { return nil }
        let cursor = session.cursorPosition
        guard page.sourceRange.contains(cursor.line) else { return nil }
        return TerminalCursor(
            line: cursor.line - page.sourceRange.lowerBound,
            column: cursor.column
        )
    }

    private func clear() {
        session.clear()
        pageIndex = 0
        followsLatestPage = true
        activeSearchMatchIndex = nil
        activeSearchMatchIdentity = nil
        // Clearing wipes the whole buffer, including the shell's prompt line —
        // nudge the shell to repaint (zsh/bash clear-screen on Ctrl-L) so the
        // terminal never sits fully blank after ⌘K.
        session.sendRawInput(Data([0x0C]))
    }

    private func movePage(by delta: Int) {
        let destination = min(max(0, page.pageIndex + delta), page.pageCount - 1)
        pageIndex = destination
        followsLatestPage = destination == page.pageCount - 1
    }

    private func beginSearch() {
        isSearchPresented = true
        isSearchFieldFocused = true
    }

    private func endSearch() {
        isSearchPresented = false
        searchQuery = ""
        activeSearchMatchIndex = nil
        activeSearchMatchIdentity = nil
        isSearchFieldFocused = false
        onFocus()
    }

    private func advanceSearch(_ direction: TerminalSearchDirection) {
        let results = searchResults
        guard let next = results.next(after: activeSearchMatchIndex, direction: direction),
              let destination = results.pageIndex(forMatch: next, pageSize: pageSize)
        else {
            activeSearchMatchIndex = nil
            activeSearchMatchIdentity = nil
            return
        }
        activeSearchMatchIndex = next
        activeSearchMatchIdentity = TerminalFinderPageAnchor.identity(
            forMatch: next,
            results: results,
            lines: session.snapshot.lines
        )
        pageIndex = destination
        followsLatestPage = destination == lastPageIndex(lineCount: session.snapshot.lines.count)
    }

    private func resizeTerminal(columns: Int, rows: Int) {
        let nextPageSize = max(5, rows)
        if nextPageSize != pageSize {
            pageSize = nextPageSize
            if let activeSearchMatchIdentity,
               let anchor = TerminalFinderPageAnchor.anchor(
                   for: activeSearchMatchIdentity,
                   results: searchResults,
                   lines: session.snapshot.lines,
                   pageSize: nextPageSize
               ) {
                self.activeSearchMatchIndex = anchor.matchIndex
                pageIndex = anchor.pageIndex
                followsLatestPage = false
            } else if self.activeSearchMatchIdentity != nil {
                self.activeSearchMatchIndex = nil
                self.activeSearchMatchIdentity = nil
                pageIndex = lastPageIndex(
                    lineCount: session.snapshot.lines.count,
                    size: nextPageSize
                )
                followsLatestPage = true
            } else if followsLatestPage {
                pageIndex = lastPageIndex(
                    lineCount: session.snapshot.lines.count,
                    size: nextPageSize
                )
            }
        }
        session.resize(columns: columns, rows: rows)
    }

    private func lastPageIndex(lineCount: Int, size: Int? = nil) -> Int {
        max(0, Int(ceil(Double(lineCount) / Double(size ?? pageSize))) - 1)
    }
}

enum TerminalFinderPageAnchor {
    static func identity(
        forMatch matchIndex: Int,
        results: TerminalSearchResults,
        lines: [TerminalLine]
    ) -> TerminalFinderMatchIdentity? {
        guard results.matches.indices.contains(matchIndex) else { return nil }
        let match = results.matches[matchIndex]
        guard lines.indices.contains(match.lineIndex) else { return nil }
        let occurrence = results.matches[..<matchIndex].reduce(into: 0) { count, prior in
            guard lines.indices.contains(prior.lineIndex),
                  lines[prior.lineIndex].plainText == lines[match.lineIndex].plainText,
                  prior.column == match.column,
                  prior.length == match.length
            else { return }
            count += 1
        }
        return TerminalFinderMatchIdentity(
            lineText: lines[match.lineIndex].plainText,
            column: match.column,
            length: match.length,
            occurrence: occurrence
        )
    }

    static func anchor(
        for identity: TerminalFinderMatchIdentity,
        results: TerminalSearchResults,
        lines: [TerminalLine],
        pageSize: Int
    ) -> TerminalFinderMatchAnchor? {
        var occurrence = 0
        for matchIndex in results.matches.indices {
            let match = results.matches[matchIndex]
            guard lines.indices.contains(match.lineIndex),
                  lines[match.lineIndex].plainText == identity.lineText,
                  match.column == identity.column,
                  match.length == identity.length
            else { continue }
            if occurrence == identity.occurrence,
               let pageIndex = results.pageIndex(forMatch: matchIndex, pageSize: pageSize) {
                return TerminalFinderMatchAnchor(matchIndex: matchIndex, pageIndex: pageIndex)
            }
            occurrence += 1
        }
        return nil
    }
}

struct TerminalFinderMatchIdentity: Equatable {
    let lineText: String
    let column: Int
    let length: Int
    let occurrence: Int
}

struct TerminalFinderMatchAnchor: Equatable {
    let matchIndex: Int
    let pageIndex: Int
}

struct TerminalResizeHandles: View {
    let onResize: (TerminalBubbleResizeEdge, CGSize) -> Void
    let onResizeEnded: () -> Void

    var body: some View {
        ZStack {
            handle(.top)
                .frame(height: MikuVisualTokens.terminalResizeHitSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            handle(.bottom)
                .frame(height: MikuVisualTokens.terminalResizeHitSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            handle(.left)
                .frame(width: MikuVisualTokens.terminalResizeHitSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            handle(.right)
                .frame(width: MikuVisualTokens.terminalResizeHitSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .padding(.trailing, SpeechBubbleShape.maxTailWidth)
            handle(.topLeft)
                .frame(
                    width: MikuVisualTokens.terminalResizeHitSize * 2,
                    height: MikuVisualTokens.terminalResizeHitSize * 2
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            handle(.topRight)
                .frame(
                    width: MikuVisualTokens.terminalResizeHitSize * 2,
                    height: MikuVisualTokens.terminalResizeHitSize * 2
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.trailing, SpeechBubbleShape.maxTailWidth)
            handle(.bottomLeft)
                .frame(
                    width: MikuVisualTokens.terminalResizeHitSize * 2,
                    height: MikuVisualTokens.terminalResizeHitSize * 2
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            handle(.bottomRight)
                .frame(
                    width: MikuVisualTokens.terminalResizeHitSize * 2,
                    height: MikuVisualTokens.terminalResizeHitSize * 2
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, SpeechBubbleShape.maxTailWidth)
        }
        .accessibilityHidden(true)
    }

    private func handle(_ edge: TerminalBubbleResizeEdge) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { onResize(edge, $0.translation) }
                    .onEnded { _ in onResizeEnded() }
            )
            .onHover { isHovering in
                guard isHovering else {
                    NSCursor.arrow.set()
                    return
                }
                cursor(for: edge).set()
            }
    }

    private func cursor(for edge: TerminalBubbleResizeEdge) -> NSCursor {
        switch edge {
        case .left, .right:
            .resizeLeftRight
        case .top, .bottom:
            .resizeUpDown
        case .topLeft, .bottomRight:
            TerminalResizeCursor.northwestSoutheast()
        case .topRight, .bottomLeft:
            TerminalResizeCursor.northeastSouthwest()
        }
    }
}

private enum TerminalResizeCursor {
    static func northwestSoutheast() -> NSCursor {
        make(symbol: "arrow.up.left.and.arrow.down.right")
    }

    static func northeastSouthwest() -> NSCursor {
        make(symbol: "arrow.up.right.and.arrow.down.left")
    }

    private static func make(symbol: String) -> NSCursor {
        let configuration = NSImage.SymbolConfiguration(
            pointSize: 16,
            weight: .semibold
        )
        guard let image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: "Resize terminal"
        )?.withSymbolConfiguration(configuration) else {
            return .arrow
        }
        return NSCursor(
            image: image,
            hotSpot: NSPoint(x: image.size.width / 2, y: image.size.height / 2)
        )
    }
}

struct TerminalHeader: View {
    let isRunning: Bool
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: MikuVisualTokens.space2) {
            VStack(alignment: .leading, spacing: 2) {
                Text("miku-code")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(MikuVisualTokens.terminalText)
                Text("agent terminal")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(MikuVisualTokens.agentMeta)
            }
            Spacer(minLength: 0)
            HStack(spacing: MikuVisualTokens.space1) {
                Circle()
                    .fill(isRunning ? MikuVisualTokens.mikuTeal : MikuVisualTokens.agentMeta)
                    .frame(width: 6, height: 6)
                Text(isRunning ? "LIVE" : "READY")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(MikuVisualTokens.agentMeta)
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(MikuVisualTokens.terminalText)
            .background(Circle().fill(MikuVisualTokens.agentControl))
            .accessibilityLabel("Return Miku to desktop")
        }
        .padding(.leading, MikuVisualTokens.space6)
        .padding(.trailing, MikuVisualTokens.space8 + MikuVisualTokens.space4)
        .frame(height: 46)
        .background(MikuVisualTokens.agentHeader)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MikuVisualTokens.bubbleRim)
                .frame(height: 1)
        }
    }
}

struct SpeechBubbleShape: Shape {
    // Maximum trailing inset the tail carves out of the bubble body; content and
    // trailing-aligned controls must stay clear of this zone.
    static let maxTailWidth: CGFloat = 40

    func path(in rect: CGRect) -> Path {
        let tailWidth = min(Self.maxTailWidth, rect.width * 0.055)
        let tailHalfHeight = min(34, rect.height * 0.055)
        let radius = min(30, rect.height * 0.08)
        let bubbleMaxX = rect.maxX - tailWidth
        var path = Path()

        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addLine(to: CGPoint(x: bubbleMaxX - radius, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: bubbleMaxX, y: rect.minY + radius),
            control: CGPoint(x: bubbleMaxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: bubbleMaxX, y: rect.midY - tailHalfHeight))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: bubbleMaxX, y: rect.midY + tailHalfHeight))
        path.addLine(to: CGPoint(x: bubbleMaxX, y: rect.maxY - radius))
        path.addQuadCurve(
            to: CGPoint(x: bubbleMaxX - radius, y: rect.maxY),
            control: CGPoint(x: bubbleMaxX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - radius),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + radius, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}
