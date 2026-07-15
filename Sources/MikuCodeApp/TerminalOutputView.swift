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
    let onPaste: (Data) -> Void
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
        host.onPaste = onPaste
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

@MainActor
final class TerminalOutputHostView: NSView {
    private let textView = TerminalOutputTextView()
    private let scrollView = NSScrollView()
    private var renderer: (any TerminalOutputRendering)?
    private var lastAttributedText: NSAttributedString?

    private(set) var renderingBackend: TerminalRenderingBackend
    var onPageUp: (() -> Void)? { didSet { textView.onPageUp = onPageUp } }
    var onPageDown: (() -> Void)? { didSet { textView.onPageDown = onPageDown } }
    var onFind: (() -> Void)? { didSet { textView.onFind = onFind } }
    var onNextMatch: (() -> Void)? { didSet { textView.onNextMatch = onNextMatch } }
    var onPreviousMatch: (() -> Void)? { didSet { textView.onPreviousMatch = onPreviousMatch } }
    var onClear: (() -> Void)? { didSet { textView.onClear = onClear } }
    var onRawInput: ((Data) -> Void)? { didSet { textView.onRawInput = onRawInput } }
    var onPaste: ((Data) -> Void)? { didSet { textView.onPaste = onPaste } }
    var onResize: ((Int, Int) -> Void)?

    override init(frame frameRect: NSRect) {
        let renderer = TerminalMetalRenderer.makeDefault()
        self.renderer = renderer
        renderingBackend = renderer?.backend ?? .appKitFallback
        super.init(frame: frameRect)
        configureSubviews()
    }

    init(frame frameRect: NSRect, renderer: (any TerminalOutputRendering)?) {
        self.renderer = renderer
        renderingBackend = renderer?.backend ?? .appKitFallback
        super.init(frame: frameRect)
        configureSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func layout() {
        super.layout()
        renderer?.view.frame = bounds
        scrollView.frame = bounds
        textView.frame = bounds
        renderCurrentText()

        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let columns = max(20, Int((bounds.width - 16) / max(1, font.maximumAdvancement.width)))
        let rows = max(5, Int((bounds.height - 14) / max(1, font.boundingRectForFont.height)))
        onResize?(columns, rows)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderCurrentText()
    }

    func update(attributedText: NSAttributedString) {
        guard !(lastAttributedText?.isEqual(to: attributedText) ?? false) else { return }
        let storedText = NSAttributedString(attributedString: attributedText)
        lastAttributedText = storedText
        let selection = textView.selectedRange()

        if render(storedText) {
            textView.setTransparentAttributedString(storedText)
        } else {
            activateAppKitFallback()
            textView.textStorage?.setAttributedString(storedText)
        }
        textView.restoreSelection(selection, textLength: storedText.length)
        scrollView.contentView.scroll(to: .zero)
    }

    private func configureSubviews() {
        if let renderer {
            renderer.view.setAccessibilityElement(false)
            renderer.view.setAccessibilityHidden(true)
            renderer.onPermanentFailure = { [weak self] in
                self?.activateAppKitFallback()
            }
            addSubview(renderer.view)
        }

        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = textView
        addSubview(scrollView)
        textView.configureForTerminalOutput()
    }

    private func renderCurrentText() {
        guard let lastAttributedText, renderer != nil else { return }
        if !render(lastAttributedText) {
            activateAppKitFallback()
        }
    }

    private func render(_ attributedText: NSAttributedString) -> Bool {
        guard let renderer else { return false }
        return renderer.render(
            attributedText: attributedText,
            viewportSize: bounds.size,
            backingScale: window?.backingScaleFactor ?? 1
        )
    }

    private func activateAppKitFallback() {
        guard let renderer else { return }
        renderer.onPermanentFailure = nil
        renderer.view.removeFromSuperview()
        self.renderer = nil
        renderingBackend = .appKitFallback

        guard let lastAttributedText else { return }
        let selection = textView.selectedRange()
        textView.textStorage?.setAttributedString(lastAttributedText)
        textView.restoreSelection(selection, textLength: lastAttributedText.length)
    }
}
