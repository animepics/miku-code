import AppKit
import Metal
import MetalKit
import XCTest
@testable import MikuCodeApp

@MainActor
final class TerminalMetalRendererTests: XCTestCase {
    func testTextureLayoutIsBoundedWhilePreservingAspectScale() throws {
        let layout = try XCTUnwrap(
            TerminalMetalCapability.textureLayout(
                for: CGSize(width: 3_000, height: 1_500),
                backingScale: 2,
                maximumDimension: 4_096
            )
        )

        XCTAssertEqual(layout.width, 4_096)
        XCTAssertEqual(layout.height, 2_048)
        XCTAssertEqual(layout.rasterScale, 4_096.0 / 3_000.0, accuracy: 0.000_001)
    }

    func testMetalRendererConstructsPipelineAndRasterTexture() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device is available on this Mac")
        }
        let renderer = try XCTUnwrap(TerminalMetalRenderer(device: device))
        let attributedText = NSAttributedString(
            string: "metal terminal",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.white
            ]
        )

        XCTAssertTrue(
            renderer.render(
                attributedText: attributedText,
                viewportSize: CGSize(width: 120, height: 40),
                backingScale: 2
            )
        )
        XCTAssertEqual(renderer.backend, .metal)
        XCTAssertEqual(renderer.textureLayout?.width, 240)
        XCTAssertEqual(renderer.textureLayout?.height, 80)

        let metalView = try XCTUnwrap(renderer.view as? MTKView)
        XCTAssertTrue(metalView.isPaused)
        XCTAssertTrue(metalView.enableSetNeedsDisplay)
        XCTAssertFalse(metalView.autoResizeDrawable)
    }

    func testHostFallsBackWhenRendererCannotCreateTexture() {
        let renderer = FailingTerminalRenderer()
        let host = TerminalOutputHostView(
            frame: NSRect(x: 0, y: 0, width: 120, height: 40),
            renderer: renderer
        )
        let attributedText = NSAttributedString(
            string: "fallback remains visible",
            attributes: [.foregroundColor: NSColor.white]
        )

        host.update(attributedText: attributedText)

        XCTAssertEqual(renderer.renderAttempts, 1)
        XCTAssertEqual(host.renderingBackend, .appKitFallback)
        let textView = host.terminalTextView
        XCTAssertEqual(textView?.string, attributedText.string)
        XCTAssertEqual(
            textView?.attributedString().attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
            .white
        )
    }

    func testMetalHostKeepsTransparentSelectableCopyLayerAndEqualityGuard() throws {
        let renderer = SucceedingTerminalRenderer()
        let host = TerminalOutputHostView(
            frame: NSRect(x: 0, y: 0, width: 120, height: 40),
            renderer: renderer
        )
        let attributedText = NSAttributedString(
            string: "copy me",
            attributes: [.foregroundColor: NSColor.white]
        )

        host.update(attributedText: attributedText)
        host.update(attributedText: attributedText)

        XCTAssertEqual(renderer.renderAttempts, 1)
        XCTAssertEqual(host.renderingBackend, .metal)
        let textView = try XCTUnwrap(host.terminalTextView)
        XCTAssertEqual(textView.string, attributedText.string)
        XCTAssertEqual(
            textView.attributedString().attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
            .clear
        )
        let selectionBackground = try XCTUnwrap(
            textView.selectedTextAttributes[.backgroundColor] as? NSColor
        )
        XCTAssertLessThan(
            selectionBackground.alphaComponent,
            1,
            "Selection background must remain translucent so Metal glyphs stay visible"
        )
        XCTAssertEqual(textView.accessibilityLabel(), "Terminal output")

        XCTAssertTrue(textView.isSelectable)
        textView.setSelectedRange(NSRange(location: 0, length: 4))
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 4))
        XCTAssertEqual((textView.string as NSString).substring(with: textView.selectedRange()), "copy")
    }

    func testTerminalOutputRoutesFindKeyboardCommandsWithoutSendingPTYInput() throws {
        let textView = TerminalOutputTextView()
        var findCount = 0
        var nextCount = 0
        var previousCount = 0
        var dismissCount = 0
        var rawInputCount = 0
        textView.onFind = { findCount += 1 }
        textView.onFindNext = { nextCount += 1 }
        textView.onFindPrevious = { previousCount += 1 }
        textView.onDismissFind = { dismissCount += 1 }
        textView.onRawInput = { _ in rawInputCount += 1 }

        textView.keyDown(with: try keyEvent(characters: "f", modifiers: .command))
        textView.keyDown(with: try keyEvent(characters: "g", modifiers: .command))
        textView.keyDown(with: try keyEvent(characters: "g", modifiers: [.command, .shift]))
        textView.keyDown(with: try keyEvent(characters: "\u{1B}", modifiers: [], keyCode: 53))

        XCTAssertEqual(findCount, 1)
        XCTAssertEqual(nextCount, 1)
        XCTAssertEqual(previousCount, 1)
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(rawInputCount, 0)
    }

    private func keyEvent(
        characters: String,
        modifiers: NSEvent.ModifierFlags,
        keyCode: UInt16 = 0
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }
}

private extension TerminalOutputHostView {
    var terminalTextView: NSTextView? {
        subviews
            .compactMap { $0 as? NSScrollView }
            .compactMap(\.documentView)
            .compactMap { $0 as? NSTextView }
            .first
    }
}

@MainActor
private final class FailingTerminalRenderer: TerminalOutputRendering {
    let view = NSView()
    let backend: TerminalRenderingBackend = .metal
    var onPermanentFailure: (() -> Void)?
    private(set) var renderAttempts = 0

    func render(
        attributedText: NSAttributedString,
        viewportSize: CGSize,
        backingScale: CGFloat
    ) -> Bool {
        renderAttempts += 1
        return false
    }
}

@MainActor
private final class SucceedingTerminalRenderer: TerminalOutputRendering {
    let view = NSView()
    let backend: TerminalRenderingBackend = .metal
    var onPermanentFailure: (() -> Void)?
    private(set) var renderAttempts = 0

    func render(
        attributedText: NSAttributedString,
        viewportSize: CGSize,
        backingScale: CGFloat
    ) -> Bool {
        renderAttempts += 1
        return true
    }
}
