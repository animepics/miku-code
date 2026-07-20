import XCTest
@testable import MikuCodeApp

final class TerminalBufferTests: XCTestCase {
    func testPersistenceSnapshotCarriesPaddedCursorPosition() {
        var buffer = TerminalBuffer(columns: 6, rows: 2)
        buffer.ingest("x\u{1B}[2;5H")

        var restored = TerminalBuffer(columns: 6, rows: 2)
        restored.restore(
            snapshot: buffer.persistenceSnapshot,
            cursorPosition: buffer.persistenceCursorPosition
        )

        XCTAssertEqual(restored.cursorPosition, TerminalCursor(line: 1, column: 4))
        restored.ingest("Y")
        XCTAssertEqual(restored.snapshot.lines[1].plainText, "    Y")
    }

    func testPersistenceSnapshotUsesPrimaryScreenDuringAlternateScreen() {
        var buffer = TerminalBuffer(columns: 8, rows: 2)
        buffer.ingest("primary")
        buffer.ingest("\u{1B}[?1049halternate")

        XCTAssertEqual(buffer.persistenceSnapshot.lines.count, 2)
        XCTAssertEqual(buffer.persistenceSnapshot.lines[0].plainText, "primary ")
        XCTAssertTrue(buffer.persistenceSnapshot.lines[1].cells.allSatisfy { $0.glyph == " " })
        XCTAssertEqual(buffer.persistenceCursorPosition, TerminalCursor(line: 0, column: 7))
    }

    func testColumnResizePreservesHistoricalWideGlyphs() {
        var buffer = TerminalBuffer(columns: 12, rows: 2, maxLines: 32, maxCells: 4_096)
        buffer.ingest("history界\nvisible")

        buffer.resize(columns: 3, rows: 2)
        buffer.resize(columns: 10, rows: 2)

        XCTAssertTrue(buffer.snapshot.plainText.contains("history界"))
        for line in buffer.snapshot.lines {
            for (index, cell) in line.cells.enumerated() where cell.isContinuation {
                XCTAssertGreaterThan(index, 0)
                XCTAssertFalse(line.cells[index - 1].isContinuation)
            }
        }
    }

    func testVerticalCursorMotionClampsToVisibleViewportAfterScrollback() {
        var buffer = TerminalBuffer(columns: 8, rows: 2, maxLines: 64, maxCells: 4_096)
        buffer.ingest((0 ..< 20).map { "row-\($0)" }.joined(separator: "\n"))

        buffer.ingest("\u{1B}[999AX\u{1B}[999BY\u{1B}[999d")

        XCTAssertTrue(buffer.snapshot.plainText.contains("row-0"))
        XCTAssertEqual(buffer.visibleSnapshot.lines.map(\.plainText), ["row-18X", "row-19 Y"])
        XCTAssertEqual(buffer.cursorPosition.line, 19)
    }

    func testCUPAndEraseDisplayUseVisibleViewportAfterScrollback() {
        var buffer = TerminalBuffer(columns: 5, rows: 2, maxLines: 32, maxCells: 1_024)
        buffer.ingest("a\nb\nc")

        buffer.ingest("\u{1B}[H X\u{1B}[2J")

        XCTAssertEqual(buffer.snapshot.lines.map(\.plainText), ["a", "", ""])
        XCTAssertEqual(buffer.cursorPosition.line, 1)
    }

    func testRestorePlacesCursorOnLastRestoredLineNotRowViewportOffset() {
        var buffer = TerminalBuffer(columns: 5, rows: 2, maxLines: 32, maxCells: 1_024)

        buffer.restore(snapshot: TerminalSnapshot(lines: [
            TerminalLine(text: "one"),
            TerminalLine(text: "two"),
            TerminalLine(text: "thr")
        ]))
        buffer.ingest("X")

        XCTAssertEqual(buffer.snapshot.lines.map(\.plainText), ["one", "two", "thrX"])
        XCTAssertEqual(buffer.cursorPosition, TerminalCursor(line: 2, column: 4))
    }

    func testDynamicHistorySurvivesTwentyFourRowViewport() {
        var buffer = TerminalBuffer(columns: 80, rows: 24, maxLines: 128, maxCells: 20_000)

        buffer.ingest((0 ..< 40).map { "line-\($0)" }.joined(separator: "\n"))

        XCTAssertTrue(buffer.snapshot.plainText.contains("line-0"))
        XCTAssertTrue(buffer.snapshot.plainText.contains("line-39"))
        XCTAssertEqual(buffer.visibleSnapshot.lines.count, 24)
    }

    func testShrinkingFixedViewportKeepsHistoryAndExposesExactVisibleRows() {
        var buffer = TerminalBuffer(columns: 8, rows: 4, maxLines: 64, maxCells: 4_096)
        buffer.ingest((0 ..< 10).map { "row-\($0)" }.joined(separator: "\n"))

        buffer.resize(columns: 8, rows: 3)

        XCTAssertTrue(buffer.snapshot.plainText.contains("row-0"))
        XCTAssertEqual(buffer.visibleSnapshot.lines.count, 3)
        XCTAssertEqual(buffer.visibleSnapshot.lines.map(\.plainText), ["row-7", "row-8", "row-9"])
    }

    func testLegacyAlternateScreenNeverWritesIntoPrimaryHistory() {
        var buffer = TerminalBuffer()
        buffer.ingest("primary")

        buffer.ingest("\u{1B}[?1049halternate\u{1B}[?1049l")

        XCTAssertEqual(buffer.snapshot.plainText, "primary")
        XCTAssertFalse(buffer.snapshot.plainText.contains("alternate"))
    }

    func testWideCellBoundariesAreRepairedAfterResizeAndEdits() {
        var resized = TerminalBuffer(columns: 4, rows: 1)
        resized.ingest("界")
        resized.resize(columns: 1, rows: 1)
        XCTAssertTrue(resized.snapshot.lines[0].cells.allSatisfy { !$0.isContinuation })

        var edited = TerminalBuffer(columns: 6, rows: 1)
        edited.ingest("界ab\u{1B}[1;2H\u{1B}[P")
        let cells = edited.snapshot.lines[0].cells
        for (index, cell) in cells.enumerated() where cell.isContinuation {
            XCTAssertGreaterThan(index, 0)
            XCTAssertFalse(cells[index - 1].isContinuation)
        }
        for (index, cell) in cells.enumerated() {
            guard let scalar = cell.glyph.unicodeScalars.first,
                  TerminalColumnWidth.width(of: scalar) == 2,
                  !cell.isContinuation else { continue }
            XCTAssertLessThan(index + 1, cells.count)
            XCTAssertTrue(cells[index + 1].isContinuation)
        }
    }

    func testFixedScreenBoundsLargeOutputWithoutLosingViewport() {
        var buffer = TerminalBuffer(columns: 80, rows: 24, maxLines: 128, maxCells: 10_240)
        buffer.ingest((0 ..< 2_000).map { "output-\($0)" }.joined(separator: "\n"))

        XCTAssertLessThanOrEqual(buffer.snapshot.lines.count, 128)
        XCTAssertEqual(buffer.visibleSnapshot.lines.count, 24)
        XCTAssertTrue(buffer.visibleSnapshot.plainText.contains("output-1999"))
    }

    func testFixedScreenMovesCursorByRowAndErasesRows() {
        var buffer = TerminalBuffer(columns: 5, rows: 3)

        buffer.ingest("one\u{1B}[2;3Htwo\u{1B}[2K\u{1B}[3;1Hthree")

        XCTAssertEqual(buffer.cursorPosition, TerminalCursor(line: 2, column: 5))
        XCTAssertEqual(buffer.snapshot.lines.map(\.plainText), ["one", "", "three"])
    }

    func testResizeChangesScreenDimensionsAndKeepsCursorValid() {
        var buffer = TerminalBuffer(columns: 4, rows: 2)
        buffer.ingest("abcd")

        buffer.resize(columns: 3, rows: 3)

        XCTAssertEqual(buffer.cursorPosition, TerminalCursor(line: 1, column: 0))
        XCTAssertEqual(buffer.snapshot.lines.count, 3)
        XCTAssertLessThan(buffer.cursorPosition.column, 3)
    }

    func testAlternateScreenRestoresPrimaryScreenAndCursor() {
        var buffer = TerminalBuffer(columns: 8, rows: 2)
        buffer.ingest("primary\u{1B}[2;4H")

        buffer.ingest("\u{1B}[?1049halt\u{1B}[?1049l")

        XCTAssertEqual(buffer.snapshot.lines[0].plainText, "primary")
        XCTAssertEqual(buffer.cursorPosition, TerminalCursor(line: 1, column: 3))
    }

    func testESCInsideIncompleteCSIRestartsASecondCSI() {
        var buffer = TerminalBuffer()

        buffer.ingest("before\u{1B}[31\u{1B}[32mred")

        XCTAssertEqual(buffer.snapshot.plainText, "beforered")
        XCTAssertEqual(buffer.snapshot.lines[0].cells[6].style.foreground, .ansi(2))
    }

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

    func testAlternateScreenIsolatedFromPrimaryScrollbackAndSupportsRowAddressing() {
        var buffer = TerminalBuffer(columns: 16, rows: 3)
        buffer.ingest("shell prompt>")

        buffer.ingest("\u{1B}[?1049h\u{1B}[2J\u{1B}[Htop\u{1B}[2;1Hbottom")

        XCTAssertEqual(
            buffer.snapshot.lines.prefix(2).map(\.plainText),
            ["top", "bottom"],
            "A full-screen TUI must draw on an isolated two-dimensional alternate screen."
        )
        XCTAssertEqual(buffer.snapshot.lines.count, 3)

        buffer.ingest("\u{1B}[?1049l")

        XCTAssertEqual(
            buffer.snapshot.lines[0].plainText,
            "shell prompt>",
            "Leaving the alternate screen must restore the shell screen instead of retaining TUI frames."
        )
    }

    func testAlternateScreenVerticalMovementNormalizesPendingFinalColumn() {
        var buffer = TerminalBuffer(columns: 3, rows: 2)

        buffer.ingest("\u{1B}[?1049habc\u{1B}[1BZ")

        XCTAssertEqual(
            buffer.snapshot.lines.prefix(2).map(\.plainText),
            ["abc", "  Z"],
            "Moving vertically from the last column must not trigger a phantom wrap and scroll."
        )
    }

    func testFixedPrimaryVerticalMovementNormalizesPendingFinalColumnAfterScrollback() {
        var buffer = TerminalBuffer(columns: 3, rows: 2, maxLines: 8, maxCells: 256)

        buffer.ingest("one\ntwo\nabc\u{1B}[1AZ")

        XCTAssertEqual(
            buffer.visibleSnapshot.lines.map(\.plainText),
            ["twZ", "abc"],
            "Vertical motion within a scrolled primary viewport must clear pending wrap before the next glyph."
        )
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

    func testOutputQueueRejectsOutputThatExceedsBoundWithoutDroppingExistingBytes() {
        let queue = PendingTerminalOutputQueue(maximumByteCount: 8)
        let retained = Data("a\u{1B}[31mb".utf8)
        XCTAssertTrue(queue.append(retained))
        XCTAssertFalse(queue.append(Data("overflow".utf8)))

        let batch = queue.takeAll()
        XCTAssertFalse(batch.hasDiscontinuity)
        XCTAssertEqual(batch.chunks.reduce(into: Data()) { $0.append($1) }, retained)

        var buffer = TerminalBuffer()
        buffer.recoverFromInputDiscontinuity()
        for chunk in batch.chunks {
            buffer.ingest(chunk)
        }

        XCTAssertEqual(buffer.snapshot.plainText, "ab")
        XCTAssertEqual(buffer.snapshot.lines[0].cells.last?.style.foreground, .ansi(1))
    }

    func testProtocolModeSurvivesDisplayDropAndTracksLaterDisable() {
        let queue = PendingTerminalOutputQueue(maximumByteCount: 8)
        var buffer = TerminalBuffer()

        XCTAssertTrue(queue.append(Data("12345678".utf8)))
        XCTAssertFalse(queue.append(Data("oversized".utf8)))

        let retainedBatch = queue.takeAll()
        XCTAssertFalse(retainedBatch.hasDiscontinuity)
        XCTAssertFalse(retainedBatch.isBracketedPasteEnabled)

        buffer.recoverFromInputDiscontinuity()
        for chunk in retainedBatch.chunks {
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

    func testDroppedChunkFlagsDiscontinuityOnNextRetainedChunk() {
        let queue = PendingTerminalOutputQueue(maximumByteCount: 8)

        XCTAssertTrue(queue.append(Data("1234".utf8)))
        // Oversized chunk is dropped; the retained stream now has a gap.
        XCTAssertFalse(queue.append(Data("oversized!!".utf8)))
        // The next chunk we actually keep must carry the discontinuity so the parser
        // resets across the gap instead of decoding "56" as a continuation of "1234".
        XCTAssertFalse(queue.append(Data("56".utf8)))

        let batch = queue.takeAll()
        XCTAssertTrue(batch.hasDiscontinuity)
        XCTAssertEqual(
            batch.chunks.reduce(into: Data()) { $0.append($1) },
            Data("123456".utf8)
        )
    }

    func testDropWithoutSubsequentRetainedChunkDoesNotFlagDiscontinuity() {
        let queue = PendingTerminalOutputQueue(maximumByteCount: 8)

        XCTAssertTrue(queue.append(Data("1234".utf8)))
        XCTAssertFalse(queue.append(Data("oversized!!".utf8)))

        // A drop at the tail leaves the retained bytes self-consistent, so the first
        // drain stays continuous; the pending gap surfaces on the next kept chunk.
        let first = queue.takeAll()
        XCTAssertFalse(first.hasDiscontinuity)

        XCTAssertTrue(queue.append(Data("56".utf8)))
        let second = queue.takeAll()
        XCTAssertTrue(second.hasDiscontinuity)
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
