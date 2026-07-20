import AppKit

enum TerminalAttributedText {
    static func make(
        page: TerminalPageSlice,
        searchResults: TerminalSearchResults,
        activeMatchIndex: Int?
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var lineStarts: [Int: Int] = [:]
        var attributeCache: [TerminalStyle: [NSAttributedString.Key: Any]] = [:]

        func cachedAttributes(for style: TerminalStyle) -> [NSAttributedString.Key: Any] {
            if let cached = attributeCache[style] { return cached }
            let computed = attributes(for: style)
            attributeCache[style] = computed
            return computed
        }

        for (offset, line) in page.lines.enumerated() {
            let sourceLine = page.sourceRange.lowerBound + offset
            lineStarts[sourceLine] = result.length
            var runGlyphs = ""
            var runStyle: TerminalStyle?
            for cell in line.cells {
                if let runStyle, runStyle == cell.style {
                    runGlyphs += cell.glyph
                } else {
                    if let runStyle {
                        result.append(
                            NSAttributedString(string: runGlyphs, attributes: cachedAttributes(for: runStyle))
                        )
                    }
                    runGlyphs = cell.glyph
                    runStyle = cell.style
                }
            }
            if let runStyle {
                result.append(
                    NSAttributedString(string: runGlyphs, attributes: cachedAttributes(for: runStyle))
                )
            }
            if offset + 1 < page.lines.count {
                result.append(NSAttributedString(string: "\n", attributes: cachedAttributes(for: .default)))
            }
        }

        for (index, match) in searchResults.matches.enumerated() {
            guard let lineStart = lineStarts[match.lineIndex],
                  page.sourceRange.contains(match.lineIndex)
            else { continue }
            let line = page.lines[match.lineIndex - page.sourceRange.lowerBound].plainText
            guard let localRange = characterRange(
                in: line,
                column: match.column,
                length: match.length
            ) else { continue }
            result.addAttribute(
                .backgroundColor,
                value: index == activeMatchIndex
                    ? NSColor.systemOrange.withAlphaComponent(0.58)
                    : NSColor.systemYellow.withAlphaComponent(0.28),
                range: NSRange(
                    location: lineStart + localRange.location,
                    length: localRange.length
                )
            )
        }
        return result
    }

    private static func characterRange(
        in text: String,
        column: Int,
        length: Int
    ) -> NSRange? {
        guard column >= 0,
              length >= 0,
              let start = text.index(text.startIndex, offsetBy: column, limitedBy: text.endIndex),
              let end = text.index(start, offsetBy: length, limitedBy: text.endIndex)
        else { return nil }
        return NSRange(start ..< end, in: text)
    }

    private static func attributes(for style: TerminalStyle) -> [NSAttributedString.Key: Any] {
        let foreground: NSColor
        let background: NSColor?
        if style.isInverse {
            foreground = color(style.background) ?? .black
            background = color(style.foreground) ?? NSColor.white.withAlphaComponent(0.78)
        } else {
            foreground = color(style.foreground) ?? NSColor.white.withAlphaComponent(0.78)
            background = color(style.background)
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(
                ofSize: MikuVisualTokens.terminalFontSize,
                weight: style.isBold ? .bold : .regular
            ),
            .foregroundColor: foreground
        ]
        if let background {
            attributes[.backgroundColor] = background.withAlphaComponent(0.72)
        }
        return attributes
    }

    private static func color(_ terminalColor: TerminalColor?) -> NSColor? {
        guard let terminalColor else { return nil }
        switch terminalColor {
        case let .rgb(red, green, blue):
            return NSColor(
                red: CGFloat(red) / 255,
                green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255,
                alpha: 1
            )
        case let .ansi(index):
            let palette: [NSColor] = [
                .black, .systemRed, .systemGreen, .systemYellow,
                .systemBlue, .systemPurple, .systemTeal, .lightGray,
                .darkGray, .systemRed, .systemGreen, .systemYellow,
                .systemBlue, .systemPurple, .systemTeal, .white
            ]
            if palette.indices.contains(index) {
                return palette[index]
            }
            if (16 ... 231).contains(index) {
                let cube = index - 16
                let levels: [CGFloat] = [0, 95, 135, 175, 215, 255]
                return NSColor(
                    red: levels[(cube / 36) % 6] / 255,
                    green: levels[(cube / 6) % 6] / 255,
                    blue: levels[cube % 6] / 255,
                    alpha: 1
                )
            }
            if (232 ... 255).contains(index) {
                let level = CGFloat(8 + ((index - 232) * 10)) / 255
                return NSColor(red: level, green: level, blue: level, alpha: 1)
            }
            return .white
        }
    }
}

// Retroactive Hashable conformance so full styles (including rgb colors) can key
// the per-page attribute cache. Declared here rather than synthesized because the
// conformance lives in a different file from the type declarations.
extension TerminalColor: Hashable {
    func hash(into hasher: inout Hasher) {
        switch self {
        case let .ansi(index):
            hasher.combine(0)
            hasher.combine(index)
        case let .rgb(red, green, blue):
            hasher.combine(1)
            hasher.combine(red)
            hasher.combine(green)
            hasher.combine(blue)
        }
    }
}

extension TerminalStyle: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(foreground)
        hasher.combine(background)
        hasher.combine(isBold)
        hasher.combine(isInverse)
    }
}
