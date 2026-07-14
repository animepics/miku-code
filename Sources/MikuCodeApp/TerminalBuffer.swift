import Foundation
struct TerminalBuffer: Sendable {
    private static let maximumScalarsPerCell = 32

    private let maxLines: Int
    private let maxCells: Int
    private var completedLines: [TerminalLine] = []
    private var completedCellCount = 0
    private var currentLine = TerminalLine()
    private var cursor = 0
    private var savedCursor = 0
    private var style = TerminalStyle.default
    private var parser = TerminalANSIParser()
    private var utf8Decoder = TerminalUTF8Decoder()

    init(maxLines: Int = 2_000, maxCells: Int = 200_000) {
        self.maxLines = max(1, maxLines)
        self.maxCells = max(1, maxCells)
    }
    var snapshot: TerminalSnapshot {
        TerminalSnapshot(lines: completedLines + [currentLine])
    }

    var storedCellCount: Int {
        completedCellCount + currentLine.cells.count
    }

    mutating func restore(snapshot: TerminalSnapshot) {
        clear()
        let lines = snapshot.lines.isEmpty ? [TerminalLine()] : snapshot.lines
        currentLine = lines.last ?? TerminalLine()
        completedLines = Array(lines.dropLast())
        completedCellCount = completedLines.reduce(0) { $0 + $1.cells.count }
        enforceBounds()
        cursor = currentLine.cells.count
        savedCursor = cursor
    }

    mutating func ingest(_ string: String) {
        ingest(Data(string.utf8))
    }
    mutating func ingest(_ data: Data) {
        for byte in data {
            consume(byte)
        }
        enforceBounds()
    }
    mutating func clear() {
        completedLines.removeAll(keepingCapacity: true)
        completedCellCount = 0
        currentLine.cells.removeAll(keepingCapacity: true)
        cursor = 0
        savedCursor = 0
        style = .default
        parser.reset()
        utf8Decoder.reset()
    }
    private mutating func consume(_ byte: UInt8) {
        guard let event = parser.consume(byte) else { return }
        switch event {
        case let .ground(byte):
            consumeGround(byte)
        case .clear:
            clear()
        case .saveCursor:
            savedCursor = cursor
        case .restoreCursor:
            cursor = min(savedCursor, currentLine.cells.count)
        case let .csi(parameters, final):
            handleCSI(parameters: parameters, final: final)
        }
    }
    private mutating func consumeGround(_ byte: UInt8) {
        switch byte {
        case 0x1B:
            appendPendingReplacementIfNeeded()
        case 0x0A, 0x0B, 0x0C:
            appendPendingReplacementIfNeeded()
            lineFeed()
        case 0x0D:
            appendPendingReplacementIfNeeded()
            cursor = 0
        case 0x08:
            appendPendingReplacementIfNeeded()
            cursor = max(0, cursor - 1)
        case 0x09:
            appendPendingReplacementIfNeeded()
            let spaces = 8 - (cursor % 8)
            for _ in 0 ..< spaces { write(" ") }
        case 0x00 ... 0x1F, 0x7F:
            appendPendingReplacementIfNeeded()
        default:
            for scalar in utf8Decoder.consume(byte) {
                write(String(scalar))
            }
        }
    }
    private mutating func appendPendingReplacementIfNeeded() {
        if utf8Decoder.flushIncomplete() {
            write("�")
        }
    }
    private mutating func write(_ glyph: String) {
        guard let scalar = glyph.unicodeScalars.first else { return }
        let width = TerminalColumnWidth.width(of: scalar)
        if width == 0 {
            var base = min(cursor, currentLine.cells.count) - 1
            while base >= 0, currentLine.cells[base].isContinuation { base -= 1 }
            if base >= 0,
               currentLine.cells[base].glyph.unicodeScalars.count < Self.maximumScalarsPerCell {
                currentLine.cells[base].glyph.append(glyph)
            }
            return
        }

        let (nextCursor, overflow) = cursor.addingReportingOverflow(width)
        guard !overflow else { return }
        if cursor < currentLine.cells.count {
            for column in cursor ..< min(nextCursor, currentLine.cells.count) {
                clearWideGlyph(at: column)
            }
        }
        if cursor > currentLine.cells.count {
            currentLine.cells.append(
                contentsOf: repeatElement(
                    TerminalCell(glyph: " ", style: .default),
                    count: cursor - currentLine.cells.count
                )
            )
        }
        while currentLine.cells.count < nextCursor {
            currentLine.cells.append(TerminalCell(glyph: " ", style: .default))
        }
        currentLine.cells[cursor] = TerminalCell(glyph: glyph, style: style)
        if width == 2 {
            currentLine.cells[nextCursor - 1] = TerminalCell(
                glyph: "",
                style: style,
                isContinuation: true
            )
        }
        cursor = nextCursor
    }
    private mutating func clearWideGlyph(at column: Int) {
        guard currentLine.cells.indices.contains(column) else { return }
        if currentLine.cells[column].isContinuation {
            if column > 0 {
                currentLine.cells[column - 1] = TerminalCell(glyph: " ", style: .default)
            }
            currentLine.cells[column] = TerminalCell(glyph: " ", style: .default)
        } else if currentLine.cells.indices.contains(currentLine.cells.index(after: column)),
                  currentLine.cells[currentLine.cells.index(after: column)].isContinuation {
            currentLine.cells[column] = TerminalCell(glyph: " ", style: .default)
            currentLine.cells[currentLine.cells.index(after: column)] = TerminalCell(
                glyph: " ",
                style: .default
            )
        }
    }
    private mutating func lineFeed() {
        completedLines.append(currentLine)
        completedCellCount += currentLine.cells.count
        currentLine = TerminalLine()
        cursor = 0
        enforceBounds()
    }
    private mutating func enforceBounds() {
        let excessLines = completedLines.count + 1 - maxLines
        if excessLines > 0 {
            for line in completedLines.prefix(excessLines) {
                completedCellCount -= line.cells.count
            }
            completedLines.removeFirst(excessLines)
        }

        while storedCellCount > maxCells, let first = completedLines.first {
            let excess = storedCellCount - maxCells
            if first.cells.count <= excess {
                completedCellCount -= first.cells.count
                completedLines.removeFirst()
            } else {
                completedLines[0].cells.removeFirst(excess)
                if completedLines[0].cells.first?.isContinuation == true {
                    completedLines[0].cells[0] = TerminalCell(glyph: " ", style: .default)
                }
                completedCellCount -= excess
            }
        }

        if currentLine.cells.count > maxCells {
            let excess = currentLine.cells.count - maxCells
            currentLine.cells.removeFirst(excess)
            if currentLine.cells.first?.isContinuation == true {
                currentLine.cells[0] = TerminalCell(glyph: " ", style: .default)
            }
            cursor = max(0, cursor - excess)
            savedCursor = max(0, savedCursor - excess)
        }
    }
    private mutating func handleCSI(parameters values: [Int], final: UInt8) {
        let first = values.first ?? 0
        switch final {
        case 0x6D: // SGR
            style = TerminalGraphicRendition.applying(values, to: style)
        case 0x4B: // erase line
            eraseLine(mode: first)
        case 0x4A: // erase display
            eraseDisplay(mode: first)
        case 0x43: // cursor forward
            let (advancedCursor, overflow) = cursor.addingReportingOverflow(max(1, first))
            cursor = overflow ? maxCells : min(advancedCursor, maxCells)
        case 0x44: // cursor backward
            let distance = max(1, first)
            let boundedCursor = min(cursor, maxCells)
            cursor = distance >= boundedCursor ? 0 : boundedCursor - distance
        case 0x47: // horizontal absolute
            cursor = min(max(1, first) - 1, maxCells)
        case 0x48, 0x66: // cursor position; this buffer models the active row
            let column = values.count > 1 ? max(1, values[1]) : 1
            cursor = min(column - 1, maxCells)
        case 0x73:
            savedCursor = cursor
        case 0x75:
            cursor = min(savedCursor, currentLine.cells.count)
        default:
            break
        }
    }

    private mutating func eraseLine(mode: Int) {
        switch mode {
        case 1:
            let end = currentLine.cells.indices.contains(cursor)
                ? currentLine.cells.index(after: cursor)
                : currentLine.cells.endIndex
            for index in 0 ..< end {
                currentLine.cells[index] = TerminalCell(glyph: " ", style: .default)
            }
        case 2:
            currentLine.cells.removeAll(keepingCapacity: true)
            cursor = 0
        default:
            if cursor < currentLine.cells.count {
                currentLine.cells.removeSubrange(cursor...)
            }
        }
    }

    private mutating func eraseDisplay(mode: Int) {
        switch mode {
        case 1:
            completedLines.removeAll(keepingCapacity: true)
            completedCellCount = 0
            eraseLine(mode: 1)
        case 2, 3:
            completedLines.removeAll(keepingCapacity: true)
            completedCellCount = 0
            currentLine.cells.removeAll(keepingCapacity: true)
            cursor = 0
        default:
            eraseLine(mode: 0)
        }
    }
}
