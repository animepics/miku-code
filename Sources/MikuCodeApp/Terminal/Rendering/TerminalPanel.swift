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

    @State private var pageIndex = 0
    @State private var pageSize = 24
    @State private var followsLatestPage = true
    @State private var isSearchPresented = false
    @State private var searchQuery = ""
    @State private var activeSearchMatchIndex: Int?
    @FocusState private var isSearchFieldFocused: Bool

    init(
        session: TerminalSessionModel,
        focusRequestID: Int,
        onFocus: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onResize: @escaping (TerminalBubbleResizeEdge, CGSize) -> Void,
        onResizeEnded: @escaping () -> Void,
        rendererPolicy: TerminalRendererPolicy = .automatic
    ) {
        self.session = session
        self.focusRequestID = focusRequestID
        self.onFocus = onFocus
        self.onClose = onClose
        self.onResize = onResize
        self.onResizeEnded = onResizeEnded
        self.rendererPolicy = rendererPolicy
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
            TerminalHeader(isRunning: session.isRunning, onClose: onClose)
            SelectableTerminalOutput(
                page: page,
                searchResults: searchResults,
                activeSearchMatchIndex: activeSearchMatchIndex,
                cursor: visibleCursor,
                focusRequestID: focusRequestID,
                rendererPolicy: rendererPolicy,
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
        .background {
            SpeechBubbleShape()
                .fill(
                    LinearGradient(
                        colors: [
                            MikuVisualTokens.bubbleTop,
                            MikuVisualTokens.bubbleBottom
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .overlay {
            SpeechBubbleShape()
                .stroke(MikuVisualTokens.bubbleRim, lineWidth: 1)
        }
        .overlay {
            TerminalResizeHandles(onResize: onResize, onResizeEnded: onResizeEnded)
        }
        .shadow(
            color: MikuVisualTokens.mikuTealDeep.opacity(0.24),
            radius: MikuVisualTokens.space6,
            x: 0,
            y: MikuVisualTokens.space2
        )
        .onReceive(session.$snapshot) { snapshot in
            let latest = lastPageIndex(lineCount: snapshot.lines.count)
            pageIndex = followsLatestPage ? latest : min(pageIndex, latest)
        }
        .onChange(of: searchQuery) { _, _ in
            activeSearchMatchIndex = nil
            advanceSearch(.forward)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Local shell terminal")
        .accessibilityHint("Direct keyboard input. Output is selectable.")
        .contentShape(Rectangle())
        .onTapGesture(perform: onFocus)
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
        isSearchFieldFocused = false
        onFocus()
    }

    private func advanceSearch(_ direction: TerminalSearchDirection) {
        let results = searchResults
        guard let next = results.next(after: activeSearchMatchIndex, direction: direction),
              let destination = results.pageIndex(forMatch: next, pageSize: pageSize)
        else {
            activeSearchMatchIndex = nil
            return
        }
        activeSearchMatchIndex = next
        pageIndex = destination
        followsLatestPage = destination == lastPageIndex(lineCount: session.snapshot.lines.count)
    }

    private func resizeTerminal(columns: Int, rows: Int) {
        let nextPageSize = max(5, rows)
        if nextPageSize != pageSize {
            pageSize = nextPageSize
            if followsLatestPage {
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

private struct TerminalResizeHandles: View {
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

private struct TerminalHeader: View {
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
    func path(in rect: CGRect) -> Path {
        let tailWidth = min(40, rect.width * 0.055)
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
