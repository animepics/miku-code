import AppKit

@MainActor
final class TerminalCursorView: NSView {
    private var cursor: TerminalCursor?
    private var cellSize = CGSize(width: 8, height: MikuVisualTokens.terminalCellLineHeight)
    private var padding = CGSize(width: MikuVisualTokens.terminalPaddingX, height: MikuVisualTokens.terminalPaddingY)

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func update(cursor: TerminalCursor?) {
        self.cursor = cursor
        isHidden = cursor == nil
        needsDisplay = true
        if isHidden {
            layer?.removeAnimation(forKey: "terminalCursorBlink")
        } else {
            startBlinking()
        }
    }

    func update(cellSize: CGSize, padding: CGSize) {
        self.cellSize = cellSize
        self.padding = padding
        needsDisplay = true
    }

    func updateBackingScale(_ scale: CGFloat) {
        guard layer?.contentsScale != scale else { return }
        layer?.contentsScale = scale
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cursor else { return }
        let rect = CGRect(
            x: padding.width + CGFloat(cursor.column) * cellSize.width,
            y: padding.height + CGFloat(cursor.line) * cellSize.height,
            width: cellSize.width,
            height: cellSize.height
        ).insetBy(dx: 1, dy: 1)

        NSColor(calibratedRed: 0.49, green: 0.89, blue: 0.92, alpha: 0.24).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
        NSColor(calibratedRed: 0.49, green: 0.89, blue: 0.92, alpha: 0.95).setStroke()
        let outline = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        outline.lineWidth = 1.5
        outline.stroke()
    }

    private func startBlinking() {
        layer?.removeAnimation(forKey: "terminalCursorBlink")
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0.35
        animation.toValue = 1
        animation.duration = 0.85
        animation.autoreverses = true
        animation.repeatCount = .infinity
        layer?.add(animation, forKey: "terminalCursorBlink")
    }
}
