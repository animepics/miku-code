import AppKit
import XCTest
@testable import MikuCodeApp

@MainActor
final class TerminalAttributedTextTests: XCTestCase {
    // Locks the invariant that coalescing consecutive same-style cells produces
    // glyph content and character offsets byte-identical to a per-cell build, so
    // search-highlight ranges and lineStarts stay correct.
    func testCoalescingPreservesGlyphContentAndOffsets() {
        let defaultStyle = TerminalStyle.default
        let boldStyle = TerminalStyle(foreground: nil, background: nil, isBold: true, isInverse: false)
        let rgbStyle = TerminalStyle(
            foreground: .rgb(10, 20, 30),
            background: nil,
            isBold: false,
            isInverse: false
        )

        let line0 = TerminalLine(cells: [
            TerminalCell(glyph: "H", style: defaultStyle),
            TerminalCell(glyph: "i", style: defaultStyle),
            TerminalCell(glyph: "!", style: boldStyle)
        ])
        let line1 = TerminalLine(cells: [
            TerminalCell(glyph: "R", style: rgbStyle),
            TerminalCell(glyph: "G", style: rgbStyle),
            TerminalCell(glyph: "B", style: rgbStyle),
            TerminalCell(glyph: "x", style: defaultStyle)
        ])
        let lines = [line0, line1]
        let page = TerminalPageSlice(
            lines: lines,
            pageIndex: 0,
            pageCount: 1,
            sourceRange: 0 ..< 2
        )
        let searchResults = TerminalSearchResults(lines: lines, query: "GB")
        let attributed = TerminalAttributedText.make(
            page: page,
            searchResults: searchResults,
            activeMatchIndex: nil
        )

        // Byte-identical glyph content, including the inter-line newline.
        XCTAssertEqual(attributed.string, "Hi!\nRGBx")

        // The "GB" match sits on line 1, column 1. line1 starts at offset 4
        // (len("Hi!") == 3 + newline). A shifted offset from bad coalescing would
        // land the highlight in the wrong place.
        var highlightRange = NSRange(location: 0, length: 0)
        let highlight = attributed.attribute(
            .backgroundColor,
            at: 5,
            longestEffectiveRange: &highlightRange,
            in: NSRange(location: 0, length: attributed.length)
        )
        XCTAssertNotNil(highlight)
        XCTAssertEqual(highlightRange, NSRange(location: 5, length: 2))

        // No highlight bleeds onto line 0.
        XCTAssertNil(attributed.attribute(.backgroundColor, at: 0, effectiveRange: nil))

        // Coalescing must not merge across style boundaries: "!" stays bold while
        // "H" stays regular.
        let regularFont = attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let boldFont = attributed.attribute(.font, at: 2, effectiveRange: nil) as? NSFont
        XCTAssertEqual(regularFont?.pointSize, MikuVisualTokens.terminalFontSize)
        XCTAssertFalse(
            regularFont?.fontDescriptor.symbolicTraits.contains(.bold) ?? true
        )
        XCTAssertTrue(
            boldFont?.fontDescriptor.symbolicTraits.contains(.bold) ?? false
        )
    }

    // Offsets/lineStarts must remain correct even when the page is a mid-buffer
    // slice (sourceRange not starting at 0), which is how search matches key in.
    func testHighlightOffsetsRespectSourceRange() {
        let style = TerminalStyle.default
        func line(_ text: String) -> TerminalLine {
            TerminalLine(cells: text.map { TerminalCell(glyph: String($0), style: style) })
        }
        // Full buffer: "needle" lands on absolute line index 6.
        let allLines = [
            line("zero"), line("one"), line("two"), line("three"),
            line("four"), line("abc"), line("needle")
        ]
        // Slice represents source lines 5 and 6.
        let page = TerminalPageSlice(
            lines: Array(allLines[5 ..< 7]),
            pageIndex: 1,
            pageCount: 2,
            sourceRange: 5 ..< 7
        )
        let searchResults = TerminalSearchResults(lines: allLines, query: "needle")
        XCTAssertEqual(searchResults.matches, [TerminalSearchMatch(lineIndex: 6, column: 0, length: 6)])

        let attributed = TerminalAttributedText.make(
            page: page,
            searchResults: searchResults,
            activeMatchIndex: 0
        )

        XCTAssertEqual(attributed.string, "abc\nneedle")
        // line index 6 → offset 1 in slice → starts at len("abc")+1 == 4.
        var highlightRange = NSRange(location: 0, length: 0)
        _ = attributed.attribute(
            .backgroundColor,
            at: 4,
            longestEffectiveRange: &highlightRange,
            in: NSRange(location: 0, length: attributed.length)
        )
        XCTAssertEqual(highlightRange, NSRange(location: 4, length: 6))
    }
}
