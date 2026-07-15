import AppKit
import XCTest
@testable import MikuCodeApp

@MainActor
final class AppShellPolicyTests: XCTestCase {
    func testCoordinatorRetainsOnePanelAcrossOpenAndClose() {
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_280, height: 800),
            terminalSession: session,
            ordersFront: false
        )
        let originalPanel = coordinator.panel

        XCTAssertTrue(originalPanel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(originalPanel.ignoresMouseEvents)
        coordinator.requestOpen()
        XCTAssertTrue(originalPanel === coordinator.panel)
        XCTAssertFalse(originalPanel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(originalPanel.styleMask.contains(.titled))
        XCTAssertEqual(originalPanel.level, .normal)
        XCTAssertFalse(originalPanel.collectionBehavior.contains(.fullScreenAuxiliary))
        coordinator.requestClose()
        coordinator.completeClosing()

        XCTAssertTrue(originalPanel === coordinator.panel)
        XCTAssertTrue(originalPanel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(originalPanel.ignoresMouseEvents)
    }

    func testIdleHitTestingPassesThroughOutsideMikuRegion() {
        let root = OverlayHitTestView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let hostedContent = NSView(frame: root.bounds)
        root.addSubview(hostedContent)
        root.idlePassthroughEnabled = true
        root.interactiveRegion = CGRect(x: 616, y: 352, width: 160, height: 224)

        XCTAssertNil(root.hitTest(CGPoint(x: 200, y: 200)))
        XCTAssertTrue(root.hitTest(CGPoint(x: 700, y: 500)) === hostedContent)

        root.idlePassthroughEnabled = false
        XCTAssertTrue(root.hitTest(CGPoint(x: 200, y: 200)) === hostedContent)
    }

    func testCommandWRoutesToCloseWithoutClosingPanel() throws {
        let panel = MikuPanel(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        var closeRequests = 0
        panel.onCloseRequest = { closeRequests += 1 }
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "w",
            charactersIgnoringModifiers: "w",
            isARepeat: false,
            keyCode: 13
        ))

        XCTAssertTrue(panel.performKeyEquivalent(with: event))
        XCTAssertEqual(closeRequests, 1)
        XCTAssertFalse(panel.isReleasedWhenClosed)
    }

    func testTerminalHostTakesDirectFirstResponderFocus() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let host = TerminalOutputHostView(frame: window.contentView!.bounds, renderer: nil)
        window.contentView = host

        XCTAssertTrue(host.focusTerminal())
        XCTAssertTrue(host.hasDirectTerminalFocus)
    }
}
