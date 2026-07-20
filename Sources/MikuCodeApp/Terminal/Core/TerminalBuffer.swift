import Foundation

struct TerminalBuffer: Sendable {
    private static let maximumScalarsPerCell = 32

    private let maxLines: Int
    private let maxCells: Int
    private let fixedScreen: Bool
    private var columns: Int
    private var rows: Int
    private var primaryLines: [TerminalLine]
    private var alternateLines: [TerminalLine] = []
    private var isAlternateScreen = false
    private var cursorRow = 0
    private var cursorColumn = 0
    private var savedCursor = TerminalCursor.zero
    private var alternateSavedCursor = TerminalCursor.zero
    private var endedWithLineFeed = false
    private var style = TerminalStyle.default
    private var parser = TerminalANSIParser()
    private var utf8Decoder = TerminalUTF8Decoder()
    private(set) var isBracketedPasteEnabled = false

    // Per-line memoization of `presentationLine` for the primary screen so that a
    // per-flush `snapshot` only re-materializes lines that actually changed instead
    // of every line in scrollback. `scrollbackEvicted` counts primary lines removed
    // from the front; combined with `cacheBase` it keeps the cache aligned across
    // trims so unchanged scrollback lines stay cache hits. Correctness never depends
    // on the alignment: each reuse is guarded by an equality check against the cached
    // input, so a stale/misaligned entry simply recomputes.
    private var scrollbackEvicted = 0
    private var cacheColumns = -1
    private var cacheBase = 0
    private var cachedInputs: [TerminalLine] = []
    private var cachedOutputs: [TerminalLine] = []

    init(
        columns: Int = 0,
        rows: Int = 0,
        maxLines: Int = 2_000,
        maxCells: Int = 200_000
    ) {
        self.maxLines = max(1, maxLines)
        self.maxCells = max(1, maxCells)
        self.fixedScreen = columns > 0 || rows > 0
        self.columns = max(1, columns == 0 ? maxCells : columns)
        self.rows = max(1, rows == 0 ? maxLines : rows)
        primaryLines = [TerminalLine()]
        normalizeScreen()
    }

    var snapshot: TerminalSnapshot {
        mutating get {
            var lines = isAlternateScreen
                ? alternateLines.map { Self.presentationLine($0, columns: columns) }
                : primaryPresentationLines()
            if !fixedScreen {
                while lines.count > 1, lines.last?.cells.isEmpty == true, !endedWithLineFeed { lines.removeLast() }
            }
            return TerminalSnapshot(lines: lines)
        }
    }

    // Materializes presentation lines for the primary screen, reusing cached output
    // for lines whose raw content is unchanged since the previous call. The equality
    // guard makes reuse always safe; `scrollbackEvicted`/`cacheBase` only bias which
    // cached slot each line probes so that front-trims don't force a full recompute.
    private mutating func primaryPresentationLines() -> [TerminalLine] {
        let lines = primaryLines
        if cacheColumns != columns {
            cacheColumns = columns
            cachedInputs.removeAll(keepingCapacity: true)
            cachedOutputs.removeAll(keepingCapacity: true)
        }
        var outputs = [TerminalLine]()
        outputs.reserveCapacity(lines.count)
        for index in lines.indices {
            let raw = lines[index]
            let cacheIndex = (scrollbackEvicted + index) - cacheBase
            if cacheIndex >= 0,
               cacheIndex < cachedInputs.count,
               cachedInputs[cacheIndex] == raw {
                outputs.append(cachedOutputs[cacheIndex])
            } else {
                outputs.append(Self.presentationLine(raw, columns: columns))
            }
        }
        cacheBase = scrollbackEvicted
        cachedInputs = lines
        cachedOutputs = outputs
        return outputs
    }

    private mutating func invalidatePresentationCache() {
        cacheColumns = -1
        cachedInputs.removeAll(keepingCapacity: true)
        cachedOutputs.removeAll(keepingCapacity: true)
    }

    var visibleSnapshot: TerminalSnapshot {
        TerminalSnapshot(lines: currentLines.suffix(rows).map { Self.presentationLine($0, columns: columns) })
    }

    var persistenceSnapshot: TerminalSnapshot {
        TerminalSnapshot(lines: primaryLines)
    }

    var persistenceCursorPosition: TerminalCursor {
        isAlternateScreen ? alternateSavedCursor : cursorPosition
    }

    var storedCellCount: Int {
        currentLines.reduce(0) { $0 + $1.cells.count }
    }

    var cursorPosition: TerminalCursor {
        TerminalCursor(line: cursorRow, column: cursorColumn)
    }

    mutating func resize(columns: Int, rows: Int) {
        self.columns = max(1, columns)
        self.rows = max(1, rows)
        normalizeScreen()
    }

    mutating func restore(snapshot: TerminalSnapshot, cursorPosition: TerminalCursor? = nil) {
        let lines = snapshot.lines.isEmpty ? [TerminalLine()] : snapshot.lines
        primaryLines = lines
        isAlternateScreen = false
        alternateLines.removeAll(keepingCapacity: true)
        cursorRow = primaryLines.count - 1
        self.cursorColumn = primaryLines[cursorRow].cells.count
        savedCursor = TerminalCursor(line: cursorRow, column: self.cursorColumn)
        endedWithLineFeed = false
        style = .default
        parser.reset()
        utf8Decoder.reset()
        normalizeScreen()
        enforceBounds()
        if let cursorPosition {
            setCursor(row: cursorPosition.line, column: cursorPosition.column)
            savedCursor = self.cursorPosition
        }
        invalidatePresentationCache()
    }

    mutating func reset() {
        primaryLines = [TerminalLine()]
        alternateLines.removeAll(keepingCapacity: true)
        isAlternateScreen = false
        cursorRow = 0
        cursorColumn = 0
        savedCursor = .zero
        alternateSavedCursor = .zero
        endedWithLineFeed = false
        style = .default
        parser.reset()
        utf8Decoder.reset()
        normalizeScreen()
        isBracketedPasteEnabled = false
        invalidatePresentationCache()
    }

    mutating func ingest(_ string: String) { ingest(Data(string.utf8)) }

    mutating func ingest(_ data: Data) {
        if !fixedScreen,
           !isAlternateScreen,
           style == .default,
           parser.isGround,
           cursorRow == primaryLines.count - 1,
           cursorColumn == primaryLines[cursorRow].cells.count,
           data.allSatisfy({ (0x20 ... 0x7E).contains($0) }) {
            let line = TerminalLine(text: String(decoding: data, as: UTF8.self))
            primaryLines[cursorRow].cells.append(contentsOf: line.cells)
            cursorColumn += line.cells.count
            endedWithLineFeed = false
            enforceBounds()
            return
        }
        for byte in data { consume(byte) }
        enforceBounds()
    }

    mutating func clear() {
        primaryLines = [TerminalLine()]
        alternateLines.removeAll(keepingCapacity: true)
        isAlternateScreen = false
        cursorRow = 0
        cursorColumn = 0
        savedCursor = .zero
        alternateSavedCursor = .zero
        style = .default
        parser.reset()
        utf8Decoder.reset()
        normalizeScreen()
        invalidatePresentationCache()
    }

    mutating func recoverFromInputDiscontinuity() {
        parser.reset()
        utf8Decoder.reset()
    }

    private var currentLines: [TerminalLine] {
        isAlternateScreen ? alternateLines : primaryLines
    }

    private var currentLine: TerminalLine {
        get { currentLines.indices.contains(cursorRow) ? currentLines[cursorRow] : TerminalLine() }
        set {
            guard currentLines.indices.contains(cursorRow) else { return }
            if isAlternateScreen { alternateLines[cursorRow] = newValue }
            else { primaryLines[cursorRow] = newValue }
        }
    }

    private mutating func consume(_ byte: UInt8) {
        guard let event = parser.consume(byte) else { return }
        switch event {
        case let .ground(byte): consumeGround(byte)
        case .clear: reset()
        case .saveCursor: savedCursor = cursorPosition
        case .restoreCursor: setCursor(row: savedCursor.line, column: savedCursor.column)
        case let .bracketedPaste(enabled): isBracketedPasteEnabled = enabled
        case .malformed: break
        case let .csi(parameters, final, isPrivate):
            handleCSI(parameters: parameters, final: final, isPrivate: isPrivate)
        }
    }

    private mutating func consumeGround(_ byte: UInt8) {
        switch byte {
        case 0x1B: appendPendingReplacementIfNeeded()
        case 0x0A, 0x0B, 0x0C:
            appendPendingReplacementIfNeeded(); lineFeed()
        case 0x0D:
            appendPendingReplacementIfNeeded(); cursorColumn = 0
        case 0x08:
            appendPendingReplacementIfNeeded(); cursorColumn = max(0, cursorColumn - 1)
        case 0x09:
            appendPendingReplacementIfNeeded()
            for _ in 0 ..< (8 - cursorColumn % 8) { write(" ") }
        case 0x00 ... 0x1F, 0x7F: appendPendingReplacementIfNeeded()
        default:
            for scalar in utf8Decoder.consume(byte) { write(String(scalar)) }
        }
    }

    private mutating func appendPendingReplacementIfNeeded() {
        if utf8Decoder.flushIncomplete() { write("�") }
    }

    private mutating func write(_ glyph: String) {
        guard let scalar = glyph.unicodeScalars.first else { return }
        let width = TerminalColumnWidth.width(of: scalar)
        if !fixedScreen {
            writeLegacy(glyph, width: width)
            endedWithLineFeed = false
            return
        }
        if width == 0 {
            if let base = baseCellIndexBeforeCursor(), currentLine.cells[base].glyph.unicodeScalars.count < Self.maximumScalarsPerCell {
                currentLine.cells[base].glyph.append(glyph)
            }
            return
        }
        if width == 2, let base = baseCellIndexBeforeCursor(), TerminalColumnWidth.shouldJoin(scalar, to: currentLine.cells[base].glyph) {
            if currentLine.cells[base].glyph.unicodeScalars.count < Self.maximumScalarsPerCell { currentLine.cells[base].glyph.append(glyph) }
            return
        }
        if cursorColumn + width > columns { lineFeed() }
        guard cursorColumn + width <= columns else { return }
        var line = currentLine
        while line.cells.count < cursorColumn + width { line.cells.append(TerminalCell(glyph: " ", style: .default)) }
        if fixedScreen { while line.cells.count < columns { line.cells.append(TerminalCell(glyph: " ", style: .default)) } }
        for index in cursorColumn ..< min(columns, cursorColumn + width) { clearWideGlyph(in: &line, at: index) }
        line.cells[cursorColumn] = TerminalCell(glyph: glyph, style: style)
        if width == 2 { line.cells[cursorColumn + 1] = TerminalCell(glyph: "", style: style, isContinuation: true) }
        currentLine = line
        cursorColumn += width
    }

    private mutating func writeLegacy(_ glyph: String, width: Int) {
        if isAlternateScreen {
            var line = alternateLines[cursorRow]
            if width == 0 {
                if let base = baseCellIndexBeforeCursor(), line.cells[base].glyph.unicodeScalars.count < Self.maximumScalarsPerCell {
                    line.cells[base].glyph.append(glyph)
                }
                alternateLines[cursorRow] = line
                return
            }
            while line.cells.count < cursorColumn + width {
                line.cells.append(TerminalCell(glyph: " ", style: .default))
            }
            for index in cursorColumn ..< cursorColumn + width { clearWideGlyph(in: &line, at: index) }
            line.cells[cursorColumn] = TerminalCell(glyph: glyph, style: style)
            if width == 2 { line.cells[cursorColumn + 1] = TerminalCell(glyph: "", style: style, isContinuation: true) }
            alternateLines[cursorRow] = line
            cursorColumn += width
            return
        }
        if width == 0 {
            if let base = baseCellIndexBeforeCursor(), primaryLines[cursorRow].cells[base].glyph.unicodeScalars.count < Self.maximumScalarsPerCell {
                primaryLines[cursorRow].cells[base].glyph.append(glyph)
            }
            return
        }
        while primaryLines[cursorRow].cells.count < cursorColumn + width {
            primaryLines[cursorRow].cells.append(TerminalCell(glyph: " ", style: .default))
        }
        for index in cursorColumn ..< cursorColumn + width { clearWideGlyph(in: &primaryLines[cursorRow], at: index) }
        primaryLines[cursorRow].cells[cursorColumn] = TerminalCell(glyph: glyph, style: style)
        if width == 2 { primaryLines[cursorRow].cells[cursorColumn + 1] = TerminalCell(glyph: "", style: style, isContinuation: true) }
        cursorColumn += width
    }

    private func baseCellIndexBeforeCursor() -> Int? {
        var index = min(cursorColumn, currentLine.cells.count) - 1
        while index >= 0, currentLine.cells[index].isContinuation { index -= 1 }
        return index >= 0 ? index : nil
    }

    private func clearWideGlyph(in line: inout TerminalLine, at column: Int) {
        guard line.cells.indices.contains(column) else { return }
        let start = line.cells[column].isContinuation ? max(0, column - 1) : column
        line.cells[start] = TerminalCell(glyph: " ", style: .default)
        if line.cells.indices.contains(start + 1), line.cells[start + 1].isContinuation {
            line.cells[start + 1] = TerminalCell(glyph: " ", style: .default)
        }
    }

    private mutating func lineFeed() {
        cursorColumn = 0
        endedWithLineFeed = true
        if cursorRow + 1 < currentLines.count { cursorRow += 1; return }
        if isAlternateScreen {
            alternateLines.removeFirst()
            alternateLines.append(TerminalLine())
        } else {
            primaryLines.append(TerminalLine())
            if primaryLines.count > maxLines { primaryLines.removeFirst(); scrollbackEvicted += 1 }
        }
        cursorRow = currentLines.count - 1
    }

    private mutating func setCursor(row: Int, column: Int) {
        cursorRow = min(max(0, row), currentLines.count - 1)
        let maximum = fixedScreen ? columns : max(0, columns - 1)
        cursorColumn = min(max(0, column), maximum)
    }

    private mutating func setViewportCursor(row: Int, column: Int) {
        let viewportStart = max(0, currentLines.count - rows)
        setCursor(row: viewportStart + max(0, row), column: column)
    }

    private mutating func moveCursorVertically(_ distance: Int) {
        let viewportStart = (fixedScreen || isAlternateScreen) ? max(0, currentLines.count - rows) : 0
        let viewportEnd = (fixedScreen || isAlternateScreen)
            ? min(currentLines.count - 1, viewportStart + rows - 1)
            : currentLines.count - 1
        let column = min(cursorColumn, max(0, columns - 1))
        setCursor(row: min(viewportEnd, max(viewportStart, cursorRow + distance)), column: column)
    }

    private mutating func handleCSI(parameters values: [Int], final: UInt8, isPrivate: Bool) {
        let first = values.first ?? 0
        if isPrivate, values.contains(1049), final == 0x68 { enterAlternateScreen(); return }
        if isPrivate, values.contains(1049), final == 0x6C { leaveAlternateScreen(); return }
        switch final {
        case 0x6D: style = TerminalGraphicRendition.applying(values, to: style)
        case 0x41: moveCursorVertically(-max(1, first))
        case 0x42, 0x65: moveCursorVertically(max(1, first))
        case 0x43: setCursor(row: cursorRow, column: cursorColumn + max(1, first))
        case 0x44: setCursor(row: cursorRow, column: cursorColumn - max(1, first))
        case 0x47: setCursor(row: cursorRow, column: max(1, first) - 1)
        case 0x48, 0x66:
            let column = values.count > 1 ? max(1, values[1]) : 1
            setViewportCursor(row: max(1, first) - 1, column: column - 1)
        case 0x64: setViewportCursor(row: max(1, first) - 1, column: cursorColumn)
        case 0x4B: eraseLine(mode: first)
        case 0x4A: eraseDisplay(mode: first)
        case 0x40: insertCharacters(count: max(1, first))
        case 0x50: deleteCharacters(count: max(1, first))
        case 0x58: eraseCharacters(count: max(1, first))
        case 0x73: savedCursor = cursorPosition
        case 0x75: setCursor(row: savedCursor.line, column: savedCursor.column)
        default: break
        }
    }

    private mutating func enterAlternateScreen() {
        guard !isAlternateScreen else { return }
        alternateSavedCursor = cursorPosition
        alternateLines = Array(repeating: TerminalLine(), count: rows)
        isAlternateScreen = true
        cursorRow = 0; cursorColumn = 0
    }

    private mutating func leaveAlternateScreen() {
        guard isAlternateScreen else { return }
        isAlternateScreen = false
        setCursor(row: alternateSavedCursor.line, column: alternateSavedCursor.column)
        alternateLines.removeAll(keepingCapacity: true)
    }

    private mutating func eraseLine(mode: Int) {
        var line = currentLine
        let range: Range<Int>
        switch mode {
        case 1: range = 0 ..< min(columns, cursorColumn + 1)
        case 2: range = 0 ..< columns
        default: range = min(cursorColumn, columns) ..< columns
        }
        for index in range { clearWideGlyph(in: &line, at: index) }
        currentLine = line
    }

    private mutating func eraseDisplay(mode: Int) {
        let viewportStart = fixedScreen ? max(0, currentLines.count - rows) : 0
        switch mode {
        case 1:
            if cursorRow > viewportStart {
                for index in viewportStart ..< cursorRow { replaceLine(index, with: TerminalLine()) }
            }
            eraseLine(mode: 1)
        case 2, 3:
            if fixedScreen {
                for index in viewportStart ..< currentLines.count { replaceLine(index, with: TerminalLine()) }
            } else {
                primaryLines = [TerminalLine()]
                cursorRow = 0
                cursorColumn = 0
            }
        default:
            eraseLine(mode: 0)
            if cursorRow + 1 < currentLines.count { for index in (cursorRow + 1) ..< currentLines.count { replaceLine(index, with: TerminalLine()) } }
        }
    }

    private mutating func insertCharacters(count: Int) {
        var line = currentLine
        let start = min(cursorColumn, columns)
        line.cells.insert(contentsOf: repeatElement(TerminalCell(glyph: " ", style: .default), count: min(count, columns - start)), at: start)
        line.cells = Array(line.cells.prefix(columns))
        Self.repairWideBoundaries(&line)
        currentLine = line
    }

    private mutating func deleteCharacters(count: Int) {
        var line = currentLine
        let start = min(cursorColumn, columns)
        let amount = min(count, columns - start)
        if amount > 0 { line.cells.removeSubrange(start ..< start + amount) }
        while line.cells.count < columns { line.cells.append(TerminalCell(glyph: " ", style: .default)) }
        Self.repairWideBoundaries(&line)
        currentLine = line
    }

    private mutating func eraseCharacters(count: Int) {
        var line = currentLine
        for index in min(cursorColumn, columns) ..< min(columns, cursorColumn + count) { clearWideGlyph(in: &line, at: index) }
        currentLine = line
    }

    private mutating func replaceLine(_ index: Int, with line: TerminalLine) {
        if isAlternateScreen { alternateLines[index] = line } else { primaryLines[index] = line }
    }

    private mutating func normalizeScreen() {
        if isAlternateScreen { Self.normalize(&alternateLines, maxCount: rows, minCount: rows, columns: columns, pad: true) }
        Self.normalize(&primaryLines, maxCount: maxLines, minCount: fixedScreen ? min(rows, maxLines) : 1, columns: columns, pad: fixedScreen, viewportOnly: fixedScreen)
        if isAlternateScreen, alternateLines.isEmpty { alternateLines = Array(repeating: TerminalLine(), count: rows) }
        let lines = currentLines
        if cursorRow >= lines.count { cursorRow = lines.count - 1 }
        if cursorColumn > columns { cursorColumn = 0; if cursorRow + 1 < lines.count { cursorRow += 1 } }
    }

    private static func normalize(
        _ lines: inout [TerminalLine],
        maxCount: Int,
        minCount: Int,
        columns: Int,
        pad: Bool,
        viewportOnly: Bool = false
    ) {
        if lines.isEmpty { lines = [TerminalLine()] }
        if lines.count > maxCount { lines.removeFirst(lines.count - maxCount) }
        while lines.count < minCount { lines.append(TerminalLine()) }
        let screenStart = viewportOnly ? max(0, lines.count - minCount) : 0
        for index in lines.indices {
            if pad, index >= screenStart {
                while lines[index].cells.count < columns { lines[index].cells.append(TerminalCell(glyph: " ", style: .default)) }
            }
            Self.repairWideBoundaries(&lines[index])
        }
    }

    private mutating func enforceBounds() {
        normalizeScreen()
        let excess = storedCellCount - maxCells
        guard excess > 0, !isAlternateScreen else { return }
        var remaining = excess
        while remaining > 0, !primaryLines.isEmpty {
            let firstCount = primaryLines[0].cells.count
            if firstCount == 0 {
                if primaryLines.count == 1 { break }
                primaryLines.removeFirst()
                scrollbackEvicted += 1
                cursorRow = max(0, cursorRow - 1)
                continue
            }
            if primaryLines.count > 1, firstCount <= remaining {
                primaryLines.removeFirst()
                scrollbackEvicted += 1
                remaining -= firstCount
                cursorRow = max(0, cursorRow - 1)
            } else {
                let amount = min(remaining, firstCount)
                primaryLines[0].cells.removeFirst(amount)
                Self.repairWideBoundaries(&primaryLines[0])
                if cursorRow == 0 { cursorColumn = max(0, cursorColumn - amount) }
                remaining -= amount
            }
        }
    }

    private static func repairWideBoundaries(_ line: inout TerminalLine) {
        guard !line.cells.isEmpty else { return }
        if line.cells[0].isContinuation {
            line.cells[0] = TerminalCell(glyph: " ", style: .default)
        }
        for index in line.cells.indices {
            if line.cells[index].isContinuation {
                guard index > 0,
                      !line.cells[index - 1].isContinuation,
                      let scalar = line.cells[index - 1].glyph.unicodeScalars.first,
                      TerminalColumnWidth.width(of: scalar) == 2 else {
                    line.cells[index] = TerminalCell(glyph: " ", style: .default)
                    continue
                }
            } else if let scalar = line.cells[index].glyph.unicodeScalars.first,
                      TerminalColumnWidth.width(of: scalar) == 2,
                      index + 1 >= line.cells.count || !line.cells[index + 1].isContinuation {
                line.cells[index] = TerminalCell(glyph: " ", style: .default)
            }
        }
    }

    private static func presentationLine(_ line: TerminalLine, columns: Int? = nil) -> TerminalLine {
        var result = line
        if let columns {
            result.cells = Array(result.cells.prefix(columns))
            repairWideBoundaries(&result)
        }
        while result.cells.last?.glyph == " " && result.cells.last?.isContinuation == false { result.cells.removeLast() }
        return result
    }
}
