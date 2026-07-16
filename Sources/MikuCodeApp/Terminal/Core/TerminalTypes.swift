import Foundation

struct TerminalCursor: Codable, Equatable, Sendable {
    let line: Int
    let column: Int

    static let zero = TerminalCursor(line: 0, column: 0)
}

enum TerminalColor: Codable, Equatable, Sendable {
    case ansi(Int)
    case rgb(UInt8, UInt8, UInt8)
}

struct TerminalStyle: Codable, Equatable, Sendable {
    var foreground: TerminalColor?
    var background: TerminalColor?
    var isBold: Bool
    var isInverse: Bool

    static let `default` = TerminalStyle(
        foreground: nil,
        background: nil,
        isBold: false,
        isInverse: false
    )
}

struct TerminalCell: Codable, Equatable, Sendable {
    var glyph: String
    var style: TerminalStyle
    var isContinuation = false
}

struct TerminalLine: Codable, Equatable, Sendable {
    var cells: [TerminalCell]

    init(cells: [TerminalCell] = []) {
        self.cells = cells
    }

    init(text: String, style: TerminalStyle = .default) {
        cells = []
        for scalar in text.unicodeScalars {
            let glyph = String(scalar)
            let width = TerminalColumnWidth.width(of: scalar)
            if width == 0, let base = cells.lastIndex(where: { !$0.isContinuation }) {
                cells[base].glyph.append(glyph)
            } else if width == 2,
                      let base = cells.lastIndex(where: { !$0.isContinuation }),
                      TerminalColumnWidth.shouldJoin(scalar, to: cells[base].glyph) {
                cells[base].glyph.append(glyph)
            } else {
                cells.append(TerminalCell(glyph: glyph, style: style))
                if width == 2 {
                    cells.append(
                        TerminalCell(glyph: "", style: style, isContinuation: true)
                    )
                }
            }
        }
    }

    var plainText: String {
        cells.lazy.map(\.glyph).joined()
    }
}

struct TerminalSnapshot: Codable, Equatable, Sendable {
    let lines: [TerminalLine]

    var plainText: String {
        lines.lazy.map(\.plainText).joined(separator: "\n")
    }
}
