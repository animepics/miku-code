import AppKit
import SwiftUI
import XCTest
@testable import MikuCodeApp

@MainActor
final class TerminalVisualSmokeTests: XCTestCase {
    func testIdleGazeRendersAttentiveChibi() throws {
        let size = CGSize(width: 220, height: 360)
        let bitmap = try render(
            MikuCompanion(scale: .idle, looksAtUser: true),
            size: size
        )

        XCTAssertGreaterThan(nontransparentSampleRatio(in: bitmap), 0.10)

        if let captureDirectory = ProcessInfo.processInfo.environment["MIKUCODE_CAPTURE_DIR"] {
            let directory = URL(fileURLWithPath: captureDirectory, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try pngData(from: bitmap).write(
                to: directory.appendingPathComponent("idle-gaze.png")
            )
        }
    }

    func testActiveMikuHoverRendersCloseAffordance() throws {
        let size = CGSize(width: 260, height: 640)
        let bitmap = try render(
            ActiveMikuCloseTarget(isHovering: true),
            size: size
        )

        XCTAssertGreaterThan(nontransparentSampleRatio(in: bitmap), 0.12)

        if let captureDirectory = ProcessInfo.processInfo.environment["MIKUCODE_CAPTURE_DIR"] {
            let directory = URL(fileURLWithPath: captureDirectory, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try pngData(from: bitmap).write(
                to: directory.appendingPathComponent("active-miku-hover.png")
            )
        }
    }

    func testResizedTerminalBubbleRendersWithinBounds() throws {
        let displaySize = CGSize(width: 1_440, height: 900)
        let defaultFrame = PresentationLayout.metrics(in: displaySize).terminalFrame
        let frame = TerminalBubbleLayout.resized(
            defaultFrame,
            by: CGSize(width: 160, height: 120),
            edge: .bottomRight,
            within: TerminalBubbleLayout.resizeBounds(in: displaySize)
        )
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        let presentation = AppPresentationStore(terminalLifecycle: session)
        _ = presentation.requestOpen()
        _ = presentation.finishOpening()
        defer { session.stop() }
        let bitmap = try render(
            root(
                presentation: presentation,
                session: session,
                terminalFrameOverride: frame
            ),
            size: displaySize
        )

        XCTAssertEqual(bitmap.pixelsWide, Int(displaySize.width))
        XCTAssertEqual(bitmap.pixelsHigh, Int(displaySize.height))
        XCTAssertGreaterThan(nontransparentSampleRatio(in: bitmap), 0.90)

        if let captureDirectory = ProcessInfo.processInfo.environment["MIKUCODE_CAPTURE_DIR"] {
            let directory = URL(fileURLWithPath: captureDirectory, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try pngData(from: bitmap).write(
                to: directory.appendingPathComponent("resized-terminal.png")
            )
        }
    }

    func testTerminalSearchOverlayRendersActiveResultState() throws {
        let bitmap = try render(
            SearchOverlayFixture(),
            size: CGSize(width: 340, height: 48)
        )

        XCTAssertGreaterThan(nontransparentSampleRatio(in: bitmap), 0.25)

        if let captureDirectory = ProcessInfo.processInfo.environment["MIKUCODE_CAPTURE_DIR"] {
            let directory = URL(fileURLWithPath: captureDirectory, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try pngData(from: bitmap).write(
                to: directory.appendingPathComponent("terminal-search-overlay.png")
            )
        }
    }

    func testIdleOverlayAndActiveTerminalRenderAtDisplaySize() async throws {
        let size = CGSize(width: 1_280, height: 800)
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        let presentation = AppPresentationStore(terminalLifecycle: session)
        let idleBitmap = try render(
            root(presentation: presentation, session: session),
            size: size
        )

        XCTAssertLessThan(nontransparentSampleRatio(in: idleBitmap), 0.08)
        XCTAssertGreaterThan(nontransparentSampleRatio(in: idleBitmap), 0.002)

        _ = presentation.requestOpen()
        _ = presentation.finishOpening()
        defer { session.stop() }
        XCTAssertFalse(session.isRunning)
        session.start()
        try await waitUntil { session.isRunning }
        let terminalMessage = "miku terminal ready — 한글 日本語 中文"
        session.submit("printf 'miku terminal ready — 한글 日本語 中文\\n'")
        try await waitUntil {
            session.snapshot.plainText.contains(terminalMessage)
        }
        let terminalBitmap = try render(
            root(presentation: presentation, session: session),
            size: size
        )

        XCTAssertGreaterThan(nontransparentSampleRatio(in: terminalBitmap), 0.90)
        XCTAssertTrue(session.snapshot.plainText.contains(terminalMessage))

        if let captureDirectory = ProcessInfo.processInfo.environment["MIKUCODE_CAPTURE_DIR"] {
            let directory = URL(fileURLWithPath: captureDirectory, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try pngData(from: idleBitmap).write(
                to: directory.appendingPathComponent("idle-overlay.png")
            )
            try pngData(from: terminalBitmap).write(
                to: directory.appendingPathComponent("terminal-surface.png")
            )
        }
    }

    private func root(
        presentation: AppPresentationStore,
        session: TerminalSessionModel,
        terminalFrameOverride: CGRect? = nil
    ) -> some View {
        MikuRootView(
            presentation: presentation,
            terminalSession: session,
            onOpen: { },
            onOpeningComplete: { },
            onClose: { },
            onClosingComplete: { },
            terminalFrameOverride: terminalFrameOverride,
            terminalRendererPolicy: .appKitFallback
        )
    }

    private func render<Content: View>(
        _ content: Content,
        size: CGSize
    ) throws -> NSBitmapImageRep {
        let hostingView = NSHostingView(
            rootView: content.frame(width: size.width, height: size.height)
        )
        hostingView.frame = CGRect(origin: .zero, size: size)
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width),
                pixelsHigh: Int(size.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: Int(size.width) * 4,
                bitsPerPixel: 32
            )
        )
        bitmap.size = size
        hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
        XCTAssertEqual(bitmap.pixelsWide, Int(size.width))
        XCTAssertEqual(bitmap.pixelsHigh, Int(size.height))
        return bitmap
    }

    private func pngData(from bitmap: NSBitmapImageRep) throws -> Data {
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func nontransparentSampleRatio(in bitmap: NSBitmapImageRep) -> Double {
        var opaqueSamples = 0
        var sampleCount = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
                sampleCount += 1
                if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.01 {
                    opaqueSamples += 1
                }
            }
        }
        return Double(opaqueSamples) / Double(max(1, sampleCount))
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition())
    }
}

private struct SearchOverlayFixture: View {
    @FocusState private var isFocused: Bool

    var body: some View {
        TerminalSearchOverlay(
            query: .constant("needle"),
            matchCount: 12,
            activeMatchIndex: 2,
            isFocused: $isFocused,
            onNext: { },
            onPrevious: { },
            onClose: { }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
