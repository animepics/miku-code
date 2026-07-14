import AppKit
import SwiftUI

struct SelectableTerminalOutput: NSViewRepresentable {
    let page: TerminalPageSlice
    let searchResults: TerminalSearchResults
    let activeMatchIndex: Int?
    let onPageUp: () -> Void
    let onPageDown: () -> Void
    let onFind: () -> Void
    let onNextMatch: () -> Void
    let onPreviousMatch: () -> Void
    let onClear: () -> Void
    let onRawInput: (Data) -> Void
    let onResize: (Int, Int) -> Void

    func makeNSView(context: Context) -> TerminalOutputHostView {
        TerminalOutputHostView()
    }

    func updateNSView(_ host: TerminalOutputHostView, context: Context) {
        host.onPageUp = onPageUp
        host.onPageDown = onPageDown
        host.onFind = onFind
        host.onNextMatch = onNextMatch
        host.onPreviousMatch = onPreviousMatch
        host.onClear = onClear
        host.onRawInput = onRawInput
        host.onResize = onResize
        host.update(
            attributedText: TerminalAttributedText.make(
                page: page,
                searchResults: searchResults,
                activeMatchIndex: activeMatchIndex
            )
        )
    }
}

final class TerminalOutputHostView: NSView {
    private let textView = TerminalOutputTextView()
    private let scrollView = NSScrollView()
    var onPageUp: (() -> Void)? { didSet { textView.onPageUp = onPageUp } }
    var onPageDown: (() -> Void)? { didSet { textView.onPageDown = onPageDown } }
    var onFind: (() -> Void)? { didSet { textView.onFind = onFind } }
    var onNextMatch: (() -> Void)? { didSet { textView.onNextMatch = onNextMatch } }
    var onPreviousMatch: (() -> Void)? { didSet { textView.onPreviousMatch = onPreviousMatch } }
    var onClear: (() -> Void)? { didSet { textView.onClear = onClear } }
    var onRawInput: ((Data) -> Void)? { didSet { textView.onRawInput = onRawInput } }
    var onResize: ((Int, Int) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = textView
        addSubview(scrollView)

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 7)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.setAccessibilityLabel("Terminal output")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        textView.frame = bounds
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let columns = max(20, Int((bounds.width - 16) / max(1, font.maximumAdvancement.width)))
        let rows = max(5, Int((bounds.height - 14) / max(1, font.boundingRectForFont.height)))
        onResize?(columns, rows)
    }

    func update(attributedText: NSAttributedString) {
        guard !textView.attributedString().isEqual(to: attributedText) else { return }
        let selection = textView.selectedRange()
        textView.textStorage?.setAttributedString(attributedText)
        let safeLocation = min(selection.location, attributedText.length)
        let safeLength = min(selection.length, attributedText.length - safeLocation)
        textView.setSelectedRange(NSRange(location: safeLocation, length: safeLength))
        scrollView.contentView.scroll(to: .zero)
    }
}

private final class TerminalOutputTextView: NSTextView {
    var onPageUp: (() -> Void)?
    var onPageDown: (() -> Void)?
    var onFind: (() -> Void)?
    var onNextMatch: (() -> Void)?
    var onPreviousMatch: (() -> Void)?
    var onClear: (() -> Void)?
    var onRawInput: ((Data) -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 116 {
            onPageUp?()
            return
        }
        if event.keyCode == 121 {
            onPageDown?()
            return
        }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": onFind?(); return
            case "g":
                event.modifierFlags.contains(.shift) ? onPreviousMatch?() : onNextMatch?()
                return
            case "k": onClear?(); return
            default: break
            }
        }
        if let keyEvent = terminalKeyEvent(for: event),
           let data = TerminalKeyEncoder.encode(keyEvent),
           let onRawInput {
            onRawInput(data)
            return
        }
        super.keyDown(with: event)
    }

    private func terminalKeyEvent(for event: NSEvent) -> TerminalKeyEvent? {
        let key: TerminalKeyEvent.Key
        switch event.keyCode {
        case 36, 76: key = .returnKey
        case 48: key = .tab
        case 53: key = .escape
        case 51: key = .backspace
        case 123: key = .leftArrow
        case 124: key = .rightArrow
        case 125: key = .downArrow
        case 126: key = .upArrow
        case 116: key = .pageUp
        case 121: key = .pageDown
        default:
            let characters = event.modifierFlags.contains(.control)
                ? event.charactersIgnoringModifiers
                : event.characters
            guard let characters else { return nil }
            key = .characters(characters)
        }
        return TerminalKeyEvent(key: key, modifiers: terminalModifiers(for: event))
    }

    private func terminalModifiers(for event: NSEvent) -> TerminalKeyEvent.Modifiers {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: TerminalKeyEvent.Modifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }
}

private enum TerminalAttributedText {
    static func make(
        page: TerminalPageSlice,
        searchResults: TerminalSearchResults,
        activeMatchIndex: Int?
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var lineStarts: [Int: Int] = [:]

        for (offset, line) in page.lines.enumerated() {
            let sourceLine = page.sourceRange.lowerBound + offset
            lineStarts[sourceLine] = result.length
            for cell in line.cells {
                result.append(
                    NSAttributedString(
                        string: cell.glyph,
                        attributes: attributes(for: cell.style)
                    )
                )
            }
            if offset + 1 < page.lines.count {
                result.append(NSAttributedString(string: "\n", attributes: attributes(for: .default)))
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
                ofSize: 12,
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
