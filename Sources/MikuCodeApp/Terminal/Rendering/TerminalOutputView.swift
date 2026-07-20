import AppKit
import SwiftUI

struct SelectableTerminalOutput: NSViewRepresentable {
    let page: TerminalPageSlice
    let searchResults: TerminalSearchResults
    let activeSearchMatchIndex: Int?
    let cursor: TerminalCursor?
    let focusRequestID: Int
    let rendererPolicy: TerminalRendererPolicy
    let onFocus: () -> Void
    let onPageUp: () -> Void
    let onPageDown: () -> Void
    let onFind: () -> Void
    let onFindNext: () -> Void
    let onFindPrevious: () -> Void
    let onDismissFind: (() -> Void)?
    let onInterrupt: () -> Void
    let onClear: () -> Void
    let onRawInput: (Data) -> Void
    let onPaste: (Data) -> Void
    let onResize: (Int, Int) -> Void

    func makeNSView(context: Context) -> TerminalOutputHostView {
        switch rendererPolicy {
        case .automatic:
            TerminalOutputHostView()
        case .appKitFallback:
            TerminalOutputHostView(frame: .zero, renderer: nil)
        }
    }

    func updateNSView(_ host: TerminalOutputHostView, context: Context) {
        host.onPageUp = onPageUp
        host.onPageDown = onPageDown
        host.onFind = onFind
        host.onFindNext = onFindNext
        host.onFindPrevious = onFindPrevious
        host.onDismissFind = onDismissFind
        host.onInterrupt = onInterrupt
        host.onClear = onClear
        host.onRawInput = onRawInput
        host.onPaste = onPaste
        host.onResize = onResize
        host.onTerminalClick = onFocus
        host.update(
            attributedText: TerminalAttributedText.make(
                page: page,
                searchResults: searchResults,
                activeMatchIndex: activeSearchMatchIndex
            ),
            cursor: cursor,
            pageIndex: page.pageIndex
        )
        host.requestTerminalFocus(requestID: focusRequestID)
    }
}

enum TerminalRendererPolicy {
    case automatic
    case appKitFallback
}

@MainActor
final class TerminalOutputHostView: NSView {
    private let textView = TerminalOutputTextView()
    private let scrollView = NSScrollView()
    private let cursorView = TerminalCursorView()
    private var renderer: (any TerminalOutputRendering)?
    private var lastAttributedText: NSAttributedString?
    private var pendingFocusRequestID = 0
    private var lastRenderedViewport: (size: CGSize, backingScale: CGFloat)?
    private var lastReportedGridSize: (columns: Int, rows: Int)?
    private var lastDisplayedPageIndex: Int?
    private let lineHeightMeasurer = NSLayoutManager()

    private(set) var renderingBackend: TerminalRenderingBackend
    var onPageUp: (() -> Void)? { didSet { textView.onPageUp = onPageUp } }
    var onPageDown: (() -> Void)? { didSet { textView.onPageDown = onPageDown } }
    var onFind: (() -> Void)? { didSet { textView.onFind = onFind } }
    var onFindNext: (() -> Void)? { didSet { textView.onFindNext = onFindNext } }
    var onFindPrevious: (() -> Void)? { didSet { textView.onFindPrevious = onFindPrevious } }
    var onDismissFind: (() -> Void)? { didSet { textView.onDismissFind = onDismissFind } }
    var onInterrupt: (() -> Void)? { didSet { textView.onInterrupt = onInterrupt } }
    var onClear: (() -> Void)? { didSet { textView.onClear = onClear } }
    var onRawInput: ((Data) -> Void)? { didSet { textView.onRawInput = onRawInput } }
    var onPaste: ((Data) -> Void)? { didSet { textView.onPaste = onPaste } }
    var onResize: ((Int, Int) -> Void)?
    var onTerminalClick: (() -> Void)? { didSet { textView.onTerminalClick = onTerminalClick } }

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
        cursorView.frame = bounds
        renderCurrentTextIfViewportChanged()

        let font = NSFont.monospacedSystemFont(ofSize: MikuVisualTokens.terminalFontSize, weight: .regular)
        // Line pitch derives from the font's natural line height (the same value the
        // Metal/AppKit text paths lay out with) instead of a hardcoded token, so cursor
        // placement and rows math stay consistent if the font size ever changes.
        let lineHeight = lineHeightMeasurer.defaultLineHeight(for: font)
        cursorView.update(
            cellSize: CGSize(width: font.maximumAdvancement.width, height: lineHeight),
            padding: CGSize(width: MikuVisualTokens.terminalPaddingX, height: MikuVisualTokens.terminalPaddingY)
        )
        let columns = max(20, Int((bounds.width - MikuVisualTokens.terminalPaddingX * 2) / max(1, font.maximumAdvancement.width)))
        let rows = max(5, Int((bounds.height - MikuVisualTokens.terminalPaddingY * 2) / lineHeight))
        let gridSize = (columns, rows)
        guard lastReportedGridSize?.columns != columns || lastReportedGridSize?.rows != rows else {
            return
        }
        lastReportedGridSize = gridSize
        onResize?(columns, rows)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        lastRenderedViewport = nil
        renderCurrentTextIfViewportChanged()
        cursorView.updateBackingScale(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if pendingFocusRequestID > 0 {
            _ = focusTerminal()
        }
    }

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(point) else { return nil }
        return textView
    }

    override func mouseDown(with event: NSEvent) {
        _ = focusTerminal()
        super.mouseDown(with: event)
    }

    var hasDirectTerminalFocus: Bool {
        window?.firstResponder === textView
    }

    @discardableResult
    func focusTerminal() -> Bool {
        guard let window else { return false }
        window.makeKeyAndOrderFront(nil)
        return window.makeFirstResponder(textView)
    }

    func requestTerminalFocus(requestID: Int) {
        guard requestID > pendingFocusRequestID else { return }
        pendingFocusRequestID = requestID
        DispatchQueue.main.async { [weak self] in
            _ = self?.focusTerminal()
        }
    }

    func update(attributedText: NSAttributedString, cursor: TerminalCursor? = nil, pageIndex: Int = 0) {
        cursorView.update(cursor: cursor)
        // Only reset scroll when the displayed page actually changes; live streaming
        // output on the same page must not fight the user's manual scroll each tick.
        let pageChanged = lastDisplayedPageIndex != pageIndex
        lastDisplayedPageIndex = pageIndex
        if pageChanged {
            scrollView.contentView.scroll(to: .zero)
        }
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
        addSubview(cursorView)
        textView.configureForTerminalOutput()
    }

    private func renderCurrentText() {
        guard let lastAttributedText, renderer != nil else { return }
        if !render(lastAttributedText) {
            activateAppKitFallback()
        }
    }

    private func renderCurrentTextIfViewportChanged() {
        guard let lastAttributedText, renderer != nil else { return }
        let viewport = currentViewport
        guard lastRenderedViewport?.size != viewport.size
            || lastRenderedViewport?.backingScale != viewport.backingScale
        else { return }
        if !render(lastAttributedText) {
            activateAppKitFallback()
        }
    }

    private func render(_ attributedText: NSAttributedString) -> Bool {
        guard let renderer else { return false }
        let viewport = currentViewport
        let didRender = renderer.render(
            attributedText: attributedText,
            viewportSize: viewport.size,
            backingScale: viewport.backingScale
        )
        if didRender {
            lastRenderedViewport = viewport
        }
        return didRender
    }

    private var currentViewport: (size: CGSize, backingScale: CGFloat) {
        (bounds.size, window?.backingScaleFactor ?? 1)
    }

    private func activateAppKitFallback() {
        guard let renderer else { return }
        renderer.onPermanentFailure = nil
        renderer.view.removeFromSuperview()
        self.renderer = nil
        renderingBackend = .appKitFallback
        lastRenderedViewport = nil

        guard let lastAttributedText else { return }
        let selection = textView.selectedRange()
        textView.textStorage?.setAttributedString(lastAttributedText)
        textView.restoreSelection(selection, textLength: lastAttributedText.length)
    }
}
