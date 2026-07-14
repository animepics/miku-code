import AppKit
import SwiftUI
import XCTest
@testable import MikuCodeApp

@MainActor
final class TerminalVisualSmokeTests: XCTestCase {
    func testTerminalPanelRendersAtWorkingSize() throws {
        let renderer = ImageRenderer(
            content: ZStack {
                Color(red: 0.045, green: 0.055, blue: 0.075)
                TerminalPanel()
                    .frame(width: 390)
                    .padding(12)
            }
            .frame(width: 414, height: 390)
        )
        renderer.proposedSize = ProposedViewSize(width: 414, height: 390)
        renderer.scale = 2

        let image = try XCTUnwrap(renderer.nsImage)
        let representation = try XCTUnwrap(image.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: representation))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))

        XCTAssertGreaterThan(png.count, 10_000)
        if let captureDirectory = ProcessInfo.processInfo.environment["MIKUCODE_CAPTURE_DIR"] {
            let directory = URL(fileURLWithPath: captureDirectory, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try png.write(to: directory.appendingPathComponent("terminal-panel.png"))
        }
    }
}
