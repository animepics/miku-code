import XCTest
@testable import MikuCodeApp

final class TerminalBufferTests: XCTestCase {
    func testTracksCursorPositionAfterInputAndNewline() {
        var buffer = TerminalBuffer()

        buffer.ingest("miku\n>")

        XCTAssertEqual(buffer.cursorPosition, TerminalCursor(line: 1, column: 1))
    }

    func testReportsASCIICombiningEmojiAndCJKDisplayWidths() {
        XCTAssertEqual(TerminalColumnWidth.width(of: "A"), 1)
        XCTAssertEqual(TerminalColumnWidth.width(of: "\u{0301}"), 0)
        XCTAssertEqual(TerminalColumnWidth.width(of: "🎵"), 2)
        XCTAssertEqual(TerminalColumnWidth.width(of: "한"), 2)
    }

    func testNormalizesANSIColorsAndOSCMetadata() {
        var buffer = TerminalBuffer()

        buffer.ingest("\u{1B}]0;private title\u{7}\u{1B}[31;1mred\u{1B}[0m plain")

        XCTAssertEqual(buffer.snapshot.plainText, "red plain")
        XCTAssertEqual(buffer.snapshot.lines[0].cells[0].style.foreground, .ansi(1))
        XCTAssertTrue(buffer.snapshot.lines[0].cells[0].style.isBold)
        XCTAssertEqual(buffer.snapshot.lines[0].cells[3].style, .default)
    }

    func testParsesExtendedColorAndInverseRendition() {
        var buffer = TerminalBuffer()
        buffer.ingest("\u{1B}[38;5;202;7mX\u{1B}[27mY")

        XCTAssertEqual(buffer.snapshot.lines[0].cells[0].style.foreground, .ansi(202))
        XCTAssertTrue(buffer.snapshot.lines[0].cells[0].style.isInverse)
        XCTAssertFalse(buffer.snapshot.lines[0].cells[1].style.isInverse)
    }

    func testStripsDeviceControlStrings() {
        var buffer = TerminalBuffer()
        buffer.ingest("before\u{1B}Pprivate payload\u{1B}\\after")

        XCTAssertEqual(buffer.snapshot.plainText, "beforeafter")
    }

    func testHandlesCarriageReturnBackspaceAndClearLine() {
        var progress = TerminalBuffer()
        progress.ingest("progress 1%\rprogress 2%\n")
        XCTAssertEqual(progress.snapshot.lines[0].plainText, "progress 2%")

        var backspace = TerminalBuffer()
        backspace.ingest("abc\u{8}Z")
        XCTAssertEqual(backspace.snapshot.plainText, "abZ")

        var cleared = TerminalBuffer()
        cleared.ingest("discard me\r\u{1B}[2Kkept")
        XCTAssertEqual(cleared.snapshot.plainText, "kept")
    }

    func testHandlesCursorMovementAndClearScreen() {
        var buffer = TerminalBuffer()
        buffer.ingest("abc\u{1B}[2DZ")
        XCTAssertEqual(buffer.snapshot.plainText, "aZc")

        buffer.ingest("\none\ntwo\u{1B}[2Jthree")
        XCTAssertEqual(buffer.snapshot.plainText, "three")
    }

    func testClampsLargeCursorForwardWithinCellLimit() {
        let maxCells = 32
        var buffer = TerminalBuffer(maxCells: maxCells)

        buffer.ingest("\u{1B}[1000000000CX")

        XCTAssertLessThanOrEqual(buffer.storedCellCount, maxCells)
        XCTAssertEqual(
            buffer.snapshot.plainText,
            String(repeating: " ", count: maxCells - 1) + "X"
        )
    }

    func testDecodesUTF8SplitAcrossChunks() {
        var buffer = TerminalBuffer()
        let bytes = Array("미쿠".utf8)

        buffer.ingest(Data(bytes[0 ..< 2]))
        buffer.ingest(Data(bytes[2 ..< 4]))
        buffer.ingest(Data(bytes[4...]))

        XCTAssertEqual(buffer.snapshot.plainText, "미쿠")
    }

    func testTracksWideCharactersInTerminalColumns() {
        var buffer = TerminalBuffer()
        buffer.ingest("한\r\u{1B}[2CZ")

        XCTAssertEqual(buffer.snapshot.plainText, "한Z")
        XCTAssertEqual(buffer.storedCellCount, 3)
    }

    func testErasingFromWideCharacterContinuationRemovesWholeGlyph() {
        var buffer = TerminalBuffer()
        buffer.ingest("界\r\u{1B}[1C\u{1B}[K")

        XCTAssertEqual(buffer.snapshot.plainText, "")
        XCTAssertTrue(buffer.snapshot.lines[0].cells.allSatisfy { !$0.isContinuation })
    }

    func testRecognizesDECBracketedPasteModeAcrossChunks() {
        var buffer = TerminalBuffer()
        buffer.ingest(Data([0x1B, 0x5B, 0x3F, 0x32]))
        XCTAssertFalse(buffer.isBracketedPasteEnabled)

        buffer.ingest("004h")
        XCTAssertTrue(buffer.isBracketedPasteEnabled)
        XCTAssertEqual(buffer.snapshot.plainText, "")

        buffer.ingest("\u{1B}[?2004l")
        XCTAssertFalse(buffer.isBracketedPasteEnabled)
    }

    func testRecoversVisualParserAfterDroppedUTF8AndANSIPrefixes() {
        let queue = PendingTerminalOutputQueue(maximumByteCount: 8)
        let oversized = Data("drop".utf8)
            + Data([0xEB, 0xB0, 0x1B, 0x5B, 0xB8])
            + Data("31mkept".utf8)
        XCTAssertTrue(queue.append(oversized))

        let batch = queue.takeAll()
        XCTAssertTrue(batch.hasDiscontinuity)

        var buffer = TerminalBuffer()
        buffer.recoverFromInputDiscontinuity()
        for chunk in batch.chunks {
            buffer.ingest(chunk)
        }

        XCTAssertEqual(buffer.snapshot.plainText, "�31mkept")
        XCTAssertEqual(buffer.snapshot.lines[0].cells.last?.style, .default)
    }

    func testProtocolModeSurvivesDisplayDropAndTracksLaterDisable() {
        let queue = PendingTerminalOutputQueue(maximumByteCount: 8)
        var buffer = TerminalBuffer()

        XCTAssertTrue(queue.append(Data("prefix\u{1B}[?2004h".utf8)))
        XCTAssertFalse(queue.append(Data("oversized".utf8)))

        let droppedBatch = queue.takeAll()
        XCTAssertTrue(droppedBatch.hasDiscontinuity)
        XCTAssertTrue(droppedBatch.isBracketedPasteEnabled)

        buffer.recoverFromInputDiscontinuity()
        for chunk in droppedBatch.chunks {
            buffer.ingest(chunk)
        }

        XCTAssertTrue(queue.append(Data("\u{1B}[?2004l".utf8)))
        let disabledBatch = queue.takeAll()
        XCTAssertFalse(disabledBatch.isBracketedPasteEnabled)
        for chunk in disabledBatch.chunks {
            buffer.ingest(chunk)
        }
        XCTAssertFalse(buffer.isBracketedPasteEnabled)
    }

    func testProtocolModeFailsClosedOnOversizedCSI() {
        var state = TerminalProtocolState()
        state.consume(Data("\u{1B}[?2004h".utf8))
        XCTAssertTrue(state.isBracketedPasteEnabled)

        state.consume(Data([0x1B, 0x5B] + Array(repeating: 0x31, count: 65)))

        XCTAssertFalse(state.isBracketedPasteEnabled)
    }

    func testCapsCombiningScalarsWithoutGrowingStoredCells() {
        let maximumScalarsPerCell = 32
        var buffer = TerminalBuffer(maxLines: 1, maxCells: 1)

        buffer.ingest("a" + String(repeating: "\u{0301}", count: 100_000))

        let glyph = buffer.snapshot.lines[0].cells[0].glyph
        XCTAssertEqual(glyph.unicodeScalars.first, "a".unicodeScalars.first)
        XCTAssertEqual(glyph.unicodeScalars.count, maximumScalarsPerCell)
        XCTAssertEqual(buffer.storedCellCount, 1)
    }

    func testBoundsScrollbackByLinesAndCells() {
        var lineBounded = TerminalBuffer(maxLines: 3, maxCells: 100)
        lineBounded.ingest("1\n2\n3\n4\n5\n")
        XCTAssertEqual(lineBounded.snapshot.plainText, "4\n5\n")
        XCTAssertLessThanOrEqual(lineBounded.snapshot.lines.count, 3)

        var cellBounded = TerminalBuffer(maxLines: 10, maxCells: 5)
        cellBounded.ingest("123456789")
        XCTAssertEqual(cellBounded.snapshot.plainText, "56789")
        XCTAssertLessThanOrEqual(cellBounded.storedCellCount, 5)
    }

    func testIngestsLongUnbrokenLineWithinBoundsAndBudget() {
        let maxCells = 32_768
        let expectedSuffix = String(repeating: "z", count: maxCells)
        let payload = String(repeating: "x", count: maxCells * 8) + expectedSuffix
        var buffer = TerminalBuffer(maxLines: 1, maxCells: maxCells)

        let clock = ContinuousClock()
        let start = clock.now
        buffer.ingest(Data(payload.utf8))
        let elapsed = start.duration(to: clock.now)

        XCTAssertLessThanOrEqual(buffer.storedCellCount, maxCells)
        XCTAssertEqual(buffer.snapshot.plainText, expectedSuffix)
        XCTAssertLessThan(
            elapsed,
            .seconds(5),
            "Long unbroken-line ingestion exceeded the generous wall-clock budget: \(elapsed)"
        )
    }

    func testIngestsLargeColoredScrollbackWithinBoundsAndBudget() {
        let maxLines = 256
        let maxCells = 8_192
        var burst = ""
        burst.reserveCapacity(1_000_000)
        for lineNumber in 0 ..< 20_000 {
            burst += "\u{1B}[38;5;202mline-\(lineNumber) colored payload\u{1B}[0m\n"
        }
        let data = Data(burst.utf8)
        var buffer = TerminalBuffer(maxLines: maxLines, maxCells: maxCells)

        let clock = ContinuousClock()
        let start = clock.now
        buffer.ingest(data)
        let elapsed = start.duration(to: clock.now)

        let snapshot = buffer.snapshot
        XCTAssertLessThanOrEqual(snapshot.lines.count, maxLines)
        XCTAssertLessThanOrEqual(buffer.storedCellCount, maxCells)
        XCTAssertTrue(snapshot.plainText.contains("line-19999 colored payload"))
        XCTAssertEqual(snapshot.lines.dropLast().last?.cells.first?.style.foreground, .ansi(202))
        XCTAssertLessThan(
            elapsed,
            .seconds(5),
            "ANSI scrollback ingestion exceeded the generous wall-clock budget: \(elapsed)"
        )
    }
}
