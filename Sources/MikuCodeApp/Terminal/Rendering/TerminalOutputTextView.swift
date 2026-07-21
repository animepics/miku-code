import AppKit
import SwiftUI

enum TerminalFinderShortcut: Equatable {
    enum Action: Equatable {
        case next
        case previous
    }

    private struct Modifiers: OptionSet {
        let rawValue: UInt8

        static let command = Modifiers(rawValue: 1 << 0)
        static let shift = Modifiers(rawValue: 1 << 1)
        static let option = Modifiers(rawValue: 1 << 2)
        static let control = Modifiers(rawValue: 1 << 3)
    }

    static func action(
        character: String?,
        modifiers: NSEvent.ModifierFlags
    ) -> Action? {
        action(character: character, modifiers: normalized(
            command: modifiers.contains(.command),
            shift: modifiers.contains(.shift),
            option: modifiers.contains(.option),
            control: modifiers.contains(.control)
        ))
    }

    static func action(
        character: String?,
        modifiers: EventModifiers
    ) -> Action? {
        action(character: character, modifiers: normalized(
            command: modifiers.contains(.command),
            shift: modifiers.contains(.shift),
            option: modifiers.contains(.option),
            control: modifiers.contains(.control)
        ))
    }

    private static func action(character: String?, modifiers: Modifiers) -> Action? {
        guard character?.lowercased() == "g" else { return nil }
        switch modifiers {
        case .command: return .next
        case [.command, .shift]: return .previous
        default: return nil
        }
    }

    private static func normalized(
        command: Bool,
        shift: Bool,
        option: Bool,
        control: Bool
    ) -> Modifiers {
        var modifiers: Modifiers = []
        if command { modifiers.insert(.command) }
        if shift { modifiers.insert(.shift) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        return modifiers
    }
}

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
    var onTerminalClick: (() -> Void)?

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
        onTerminalClick?()
        window?.makeKeyAndOrderFront(nil)
        _ = window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    private var scrollAccumulator = TerminalScrollAccumulator()

    /// The terminal renders fixed pages, so wheel/trackpad scrolling steps
    /// through history page by page instead of moving the text view.
    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began {
            scrollAccumulator.reset()
        }
        // Legacy line-based wheels report small line deltas; scale them into
        // point space so one physical notch is a meaningful fraction of a step.
        let delta = event.hasPreciseScrollingDeltas
            ? event.scrollingDeltaY
            : event.scrollingDeltaY * 16
        let steps = scrollAccumulator.steps(adding: delta)
        guard steps != 0 else { return }
        for _ in 0 ..< abs(steps) {
            if steps > 0 {
                onPageUp?()
            } else {
                onPageDown?()
            }
        }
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
        if let finderAction = TerminalFinderShortcut.action(
            character: event.charactersIgnoringModifiers,
            modifiers: event.modifierFlags
        ) {
            switch finderAction {
            case .next: onFindNext?()
            case .previous: onFindPrevious?()
            }
            return
        }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": onFind?(); return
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
