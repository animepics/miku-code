import AppKit
import XCTest
@testable import MikuCodeApp

@MainActor
final class TerminalPagingTests: XCTestCase {
    private let lines = (0 ..< 7).map { TerminalLine(text: "line \($0)") }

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
}
