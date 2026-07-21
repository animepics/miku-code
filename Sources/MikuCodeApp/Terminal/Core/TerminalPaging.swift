import Foundation

struct TerminalPageSlice: Equatable, Sendable {
    let lines: [TerminalLine]
    let pageIndex: Int
    let pageCount: Int
    let sourceRange: Range<Int>
}

enum TerminalPager {
    static func page(
        lines: [TerminalLine],
        requestedPage: Int,
        pageSize: Int
    ) -> TerminalPageSlice {
        let safeSize = max(1, pageSize)
        let pageCount = max(1, Int(ceil(Double(lines.count) / Double(safeSize))))
        let pageIndex = min(max(0, requestedPage), pageCount - 1)
        let lowerBound = min(lines.count, pageIndex * safeSize)
        let upperBound = min(lines.count, lowerBound + safeSize)
        return TerminalPageSlice(
            lines: Array(lines[lowerBound ..< upperBound]),
            pageIndex: pageIndex,
            pageCount: pageCount,
            sourceRange: lowerBound ..< upperBound
        )
    }
}

/// Converts continuous scroll-wheel deltas into discrete page steps for the
/// page-based terminal display. Positive deltas (scrolling up) accumulate into
/// positive steps (earlier history); leftover delta below one step is carried
/// so slow scrolling still eventually turns the page.
struct TerminalScrollAccumulator {
    private(set) var accumulated: CGFloat = 0
    let stepThreshold: CGFloat

    init(stepThreshold: CGFloat = 48) {
        self.stepThreshold = max(1, stepThreshold)
    }

    /// Adds one event's delta and returns how many whole page steps it
    /// produced (positive = toward older history, negative = toward latest).
    mutating func steps(adding delta: CGFloat) -> Int {
        // Direction reversals discard the opposite-direction remainder so a
        // flick back down is never dampened by leftover upward delta.
        if delta > 0, accumulated < 0 { accumulated = 0 }
        if delta < 0, accumulated > 0 { accumulated = 0 }
        accumulated += delta
        let steps = Int(accumulated / stepThreshold)
        accumulated -= CGFloat(steps) * stepThreshold
        return steps
    }

    mutating func reset() {
        accumulated = 0
    }
}

struct TerminalSearchMatch: Equatable, Sendable {
    let lineIndex: Int
    let column: Int
    let length: Int
}

enum TerminalSearchDirection: Sendable {
    case forward
    case backward
}

struct TerminalSearchResults: Equatable, Sendable {
    let query: String
    let matches: [TerminalSearchMatch]

    init(lines: [TerminalLine], query: String) {
        self.query = query
        guard !query.isEmpty else {
            matches = []
            return
        }

        var found: [TerminalSearchMatch] = []
        for (lineIndex, line) in lines.enumerated() {
            let text = line.plainText
            var searchRange = text.startIndex ..< text.endIndex
            while let range = text.range(
                of: query,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: searchRange
            ) {
                found.append(
                    TerminalSearchMatch(
                        lineIndex: lineIndex,
                        column: text.distance(from: text.startIndex, to: range.lowerBound),
                        length: text.distance(from: range.lowerBound, to: range.upperBound)
                    )
                )
                guard range.lowerBound < text.endIndex else { break }
                searchRange = text.index(after: range.lowerBound) ..< text.endIndex
            }
        }
        matches = found
    }

    func next(after current: Int?, direction: TerminalSearchDirection) -> Int? {
        guard !matches.isEmpty else { return nil }
        guard let current, matches.indices.contains(current) else {
            return direction == .forward ? matches.startIndex : matches.index(before: matches.endIndex)
        }
        switch direction {
        case .forward:
            return current == matches.index(before: matches.endIndex)
                ? matches.startIndex
                : matches.index(after: current)
        case .backward:
            return current == matches.startIndex
                ? matches.index(before: matches.endIndex)
                : matches.index(before: current)
        }
    }

    func pageIndex(forMatch index: Int, pageSize: Int) -> Int? {
        guard matches.indices.contains(index) else { return nil }
        return matches[index].lineIndex / max(1, pageSize)
    }
}
