import AppKit

final class TerminalOutputTextView: NSTextView {
    var onPageUp: (() -> Void)?
    var onPageDown: (() -> Void)?
    var onFind: (() -> Void)?
    var onFindNext: (() -> Void)?
    var onFindPrevious: (() -> Void)?
    var onDismissFind: (() -> Void)?
    var onInterrupt: (() -> Void)?
    var onClear: (() -> Void)?
    var onRawInput: ((Data) -> Void)?
    var onPaste: ((Data) -> Void)?

    override var acceptsFirstResponder: Bool {
        true
    }

    func configureForTerminalOutput() {
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        textContainerInset = NSSize(
            width: MikuVisualTokens.terminalPaddingX,
            height: MikuVisualTokens.terminalPaddingY
        )
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        isVerticallyResizable = true
        isHorizontallyResizable = false
        insertionPointColor = NSColor(
            red: 0.49,
            green: 0.89,
            blue: 0.92,
            alpha: 0.95
        )
        usesFindPanel = false
        usesFindBar = false
        selectedTextAttributes = [
            .backgroundColor: NSColor.selectedTextBackgroundColor.withAlphaComponent(0.35),
            .foregroundColor: NSColor.clear
        ]
        setAccessibilityLabel("Terminal output")
    }

    func setTransparentAttributedString(_ attributedText: NSAttributedString) {
        let transparentText = NSMutableAttributedString(attributedString: attributedText)
        let fullRange = NSRange(location: 0, length: transparentText.length)
        transparentText.addAttributes(
            [.foregroundColor: NSColor.clear, .backgroundColor: NSColor.clear],
            range: fullRange
        )
        textStorage?.setAttributedString(transparentText)
    }

    func restoreSelection(_ selection: NSRange, textLength: Int) {
        let safeLocation = min(selection.location, textLength)
        let safeLength = min(selection.length, textLength - safeLocation)
        setSelectedRange(NSRange(location: safeLocation, length: safeLength))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        _ = window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 116 {
            onPageUp?()
            return
        }
        if event.keyCode == 121 {
            onPageDown?()
            return
        }
        if event.keyCode == 53, let onDismissFind {
            onDismissFind()
            return
        }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": onFind?(); return
            case "g":
                if event.modifierFlags.contains(.shift) {
                    onFindPrevious?()
                } else {
                    onFindNext?()
                }
                return
            case "k": onClear?(); return
            case ".": onInterrupt?(); return
            case "a": selectAll(nil); return
            case "c": copy(nil); return
            case "v": paste(nil); return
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

    override func paste(_ sender: Any?) {
        guard let onPaste,
              let string = NSPasteboard.general.string(forType: .string)
        else {
            super.paste(sender)
            return
        }
        onPaste(Data(string.utf8))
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
