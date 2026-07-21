import AppKit
import XCTest
@testable import MikuCodeApp

@MainActor
final class TerminalPagingTests: XCTestCase {
    private let lines = (0 ..< 7).map { TerminalLine(text: "line \($0)") }

    func testScrollAccumulatorTurnsDeltasIntoPageSteps() {
        var accumulator = TerminalScrollAccumulator(stepThreshold: 48)

        // Small deltas carry over until they add up to one step.
        XCTAssertEqual(accumulator.steps(adding: 20), 0)
        XCTAssertEqual(accumulator.steps(adding: 20), 0)
        XCTAssertEqual(accumulator.steps(adding: 20), 1)

        // A large flick produces multiple steps at once, keeping the remainder.
        XCTAssertEqual(accumulator.steps(adding: 110), 2)
        XCTAssertEqual(accumulator.steps(adding: 22), 1)

        // Scrolling down yields negative steps.
        XCTAssertEqual(accumulator.steps(adding: -96), -2)
    }

    func testScrollAccumulatorDropsOppositeRemainderOnDirectionChange() {
        var accumulator = TerminalScrollAccumulator(stepThreshold: 48)

        XCTAssertEqual(accumulator.steps(adding: 40), 0)
        // Reversing direction must not be dampened by the leftover +40.
        XCTAssertEqual(accumulator.steps(adding: -48), -1)

        accumulator.reset()
        XCTAssertEqual(accumulator.steps(adding: 47), 0)
        accumulator.reset()
        XCTAssertEqual(accumulator.steps(adding: 1), 0)
    }

    func testPageSlicesClampAndReportIndices() {
        let first = TerminalPager.page(lines: lines, requestedPage: -2, pageSize: 3)
        XCTAssertEqual(first.pageIndex, 0)
        XCTAssertEqual(first.pageCount, 3)
        XCTAssertEqual(first.lines.map(\.plainText), ["line 0", "line 1", "line 2"])

        let last = TerminalPager.page(lines: lines, requestedPage: 99, pageSize: 3)
        XCTAssertEqual(last.pageIndex, 2)
        XCTAssertEqual(last.lines.map(\.plainText), ["line 6"])
    }

    func testSearchFindsCaseInsensitiveMatchesAndWrapsNavigation() {
        let searchable = [
            TerminalLine(text: "Alpha beta"),
            TerminalLine(text: "nothing"),
            TerminalLine(text: "BETA beta")
        ]
        let results = TerminalSearchResults(lines: searchable, query: "beta")

        XCTAssertEqual(results.matches.map(\.lineIndex), [0, 2, 2])
        XCTAssertEqual(results.next(after: nil, direction: .forward), 0)
        XCTAssertEqual(results.next(after: 2, direction: .forward), 0)
        XCTAssertEqual(results.next(after: 0, direction: .backward), 2)
        XCTAssertEqual(results.pageIndex(forMatch: 1, pageSize: 2), 1)
    }

    func testEmptySearchHasNoJumpTarget() {
        let results = TerminalSearchResults(lines: lines, query: "")
        XCTAssertTrue(results.matches.isEmpty)
        XCTAssertNil(results.next(after: nil, direction: .forward))
        XCTAssertNil(results.pageIndex(forMatch: 0, pageSize: 3))
    }

    func testVisiblePageHighlightsItsActiveSearchMatch() throws {
        let searchable = [
            TerminalLine(text: "one"),
            TerminalLine(text: "beta beta"),
            TerminalLine(text: "three")
        ]
        let page = TerminalPager.page(lines: searchable, requestedPage: 0, pageSize: 3)
        let results = TerminalSearchResults(lines: searchable, query: "beta")
        let attributed = TerminalAttributedText.make(
            page: page,
            searchResults: results,
            activeMatchIndex: 1
        )

        let firstBackground = try XCTUnwrap(
            attributed.attribute(.backgroundColor, at: 4, effectiveRange: nil) as? NSColor
        )
        let activeBackground = try XCTUnwrap(
            attributed.attribute(.backgroundColor, at: 9, effectiveRange: nil) as? NSColor
        )

        XCTAssertEqual(firstBackground, NSColor.systemYellow.withAlphaComponent(0.28))
        XCTAssertEqual(activeBackground, NSColor.systemOrange.withAlphaComponent(0.58))
    }

    func testActiveMatchAnchorMovesWithPageSizeAndRemainsVisibleAfterOutput() throws {
        let searchable = (0 ..< 8).map { TerminalLine(text: "line \($0) needle") }
        let results = TerminalSearchResults(lines: searchable, query: "needle")
        let identity = try XCTUnwrap(
            TerminalFinderPageAnchor.identity(
                forMatch: 3,
                results: results,
                lines: searchable
            )
        )

        XCTAssertEqual(
            try XCTUnwrap(TerminalFinderPageAnchor.anchor(
                for: identity,
                results: results,
                lines: searchable,
                pageSize: 3
            )).pageIndex,
            1
        )
        XCTAssertEqual(
            try XCTUnwrap(TerminalFinderPageAnchor.anchor(
                for: identity,
                results: results,
                lines: searchable,
                pageSize: 4
            )).pageIndex,
            0
        )

        let appended = searchable + [TerminalLine(text: "new output")]
        XCTAssertEqual(
            try XCTUnwrap(TerminalFinderPageAnchor.anchor(
                for: identity,
                results: TerminalSearchResults(lines: appended, query: "needle"),
                lines: appended,
                pageSize: 3
            )).pageIndex,
            1
        )
        XCTAssertEqual(
            TerminalPager.page(lines: appended, requestedPage: 99, pageSize: 3).pageIndex,
            2
        )
    }

    func testActiveMatchAnchorClearsWhenOutputInvalidatesSelection() throws {
        let originalLines = [TerminalLine(text: "needle")]
        let results = TerminalSearchResults(
            lines: originalLines,
            query: "needle"
        )

        let identity = try XCTUnwrap(
            TerminalFinderPageAnchor.identity(
                forMatch: 0,
                results: results,
                lines: originalLines
            )
        )
        let remainingLines: [TerminalLine] = []
        XCTAssertNil(TerminalFinderPageAnchor.anchor(
            for: identity,
            results: TerminalSearchResults(lines: remainingLines, query: "needle"),
            lines: remainingLines,
            pageSize: 3
        ))
    }

    func testActiveMatchRemapsAfterPrepend() throws {
        let original = [
            TerminalLine(text: "target needle"),
            TerminalLine(text: "after")
        ]
        let originalResults = TerminalSearchResults(lines: original, query: "needle")
        let identity = try XCTUnwrap(
            TerminalFinderPageAnchor.identity(
                forMatch: 0,
                results: originalResults,
                lines: original
            )
        )

        let changed = [
            TerminalLine(text: "prefix needle"),
            TerminalLine(text: "target needle"),
            TerminalLine(text: "after")
        ]
        let changedResults = TerminalSearchResults(lines: changed, query: "needle")

        let anchor = try XCTUnwrap(
            TerminalFinderPageAnchor.anchor(
                for: identity,
                results: changedResults,
                lines: changed,
                pageSize: 2
            )
        )
        XCTAssertEqual(anchor.matchIndex, 1)
        XCTAssertEqual(anchor.pageIndex, 0)
    }

    func testActiveMatchRemapsWhenPrecedingLineGainsAMatch() throws {
        let original = [
            TerminalLine(text: "before"),
            TerminalLine(text: "target needle")
        ]
        let originalResults = TerminalSearchResults(lines: original, query: "needle")
        let identity = try XCTUnwrap(
            TerminalFinderPageAnchor.identity(
                forMatch: 0,
                results: originalResults,
                lines: original
            )
        )
        let changed = [
            TerminalLine(text: "before needle"),
            TerminalLine(text: "target needle")
        ]
        let changedResults = TerminalSearchResults(lines: changed, query: "needle")

        let anchor = try XCTUnwrap(
            TerminalFinderPageAnchor.anchor(
                for: identity,
                results: changedResults,
                lines: changed,
                pageSize: 2
            )
        )
        XCTAssertEqual(anchor.matchIndex, 1)
        XCTAssertEqual(anchor.pageIndex, 0)
    }

    func testActiveMatchClearsAfterItsLineIsEvictedInsteadOfRetargeting() throws {
        let original = [
            TerminalLine(text: "evicted needle"),
            TerminalLine(text: "survivor needle")
        ]
        let originalResults = TerminalSearchResults(lines: original, query: "needle")
        let identity = try XCTUnwrap(
            TerminalFinderPageAnchor.identity(
                forMatch: 0,
                results: originalResults,
                lines: original
            )
        )
        let remaining = [TerminalLine(text: "survivor needle")]
        let remainingResults = TerminalSearchResults(lines: remaining, query: "needle")

        XCTAssertNil(
            TerminalFinderPageAnchor.anchor(
                for: identity,
                results: remainingResults,
                lines: remaining,
                pageSize: 2
            )
        )
    }

    func testFinderShortcutClassifierAcceptsOnlyExactCommandGVariants() {
        XCTAssertEqual(
            TerminalFinderShortcut.action(
                character: "g",
                modifiers: NSEvent.ModifierFlags.command
            ),
            .next
        )
        XCTAssertEqual(
            TerminalFinderShortcut.action(
                character: "G",
                modifiers: NSEvent.ModifierFlags([.command, .shift])
            ),
            .previous
        )
        XCTAssertNil(
            TerminalFinderShortcut.action(
                character: "g",
                modifiers: NSEvent.ModifierFlags([.command, .option])
            )
        )
        XCTAssertNil(
            TerminalFinderShortcut.action(
                character: "g",
                modifiers: NSEvent.ModifierFlags([.command, .shift, .control])
            )
        )
    }
}
