import SwiftUI

struct TerminalPanel: View {
    @ObservedObject var session: TerminalSessionModel
    let focusRequestID: Int
    let rendererPolicy: TerminalRendererPolicy

    @State private var pageIndex = 0
    @State private var pageSize = 24
    @State private var followsLatestPage = true

    init(
        session: TerminalSessionModel,
        focusRequestID: Int,
        rendererPolicy: TerminalRendererPolicy = .automatic
    ) {
        self.session = session
        self.focusRequestID = focusRequestID
        self.rendererPolicy = rendererPolicy
    }

    private var page: TerminalPageSlice {
        TerminalPager.page(
            lines: session.snapshot.lines,
            requestedPage: pageIndex,
            pageSize: pageSize
        )
    }

    var body: some View {
        SelectableTerminalOutput(
            page: page,
            focusRequestID: focusRequestID,
            rendererPolicy: rendererPolicy,
            onPageUp: { movePage(by: -1) },
            onPageDown: { movePage(by: 1) },
            onInterrupt: { session.interrupt() },
            onClear: { clear() },
            onRawInput: { session.sendRawInput($0) },
            onPaste: { session.sendPaste($0) },
            onResize: resizeTerminal
        )
        .padding(.leading, MikuVisualTokens.space6)
        .padding(.trailing, MikuVisualTokens.space8 + MikuVisualTokens.space4)
        .padding(.vertical, MikuVisualTokens.space6)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Local shell terminal")
        .accessibilityHint("Direct keyboard input. Output is selectable.")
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
