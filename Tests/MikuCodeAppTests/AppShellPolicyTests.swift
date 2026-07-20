import AppKit
import XCTest
@testable import MikuCodeApp

@MainActor
final class AppShellPolicyTests: XCTestCase {
    func testApplicationLaunchPromotesIdleMikuAboveOtherWindows() {
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_280, height: 800),
            terminalSession: TerminalSessionModel(
                persistence: TerminalSessionPersistence(url: nil),
                shell: "/bin/sh"
            ),
            ordersFront: false
        )
        let delegate = MikuApplicationDelegate(
            displayFrameProvider: { coordinator.panel.frame },
            coordinatorFactory: { _ in coordinator }
        )

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )

        XCTAssertEqual(coordinator.panel.level, .floating)
    }

    func testCoordinatorRetainsOnePanelAcrossOpenAndClose() throws {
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
        XCTAssertTrue(
            originalPanel.canBecomeKey,
            "The idle Miku panel must accept the click that opens the terminal."
        )
        XCTAssertGreaterThan(
            originalPanel.level.rawValue,
            Int(CGWindowLevelForKey(.desktopIconWindow)),
            "The idle Miku panel must be above Finder's desktop layer to receive clicks."
        )
        coordinator.requestOpen()
        XCTAssertTrue(originalPanel === coordinator.panel)
        // The idle companion keeps its non-activating overlay configuration;
        // the presented workspace is a separate standard window.
        XCTAssertTrue(originalPanel.styleMask.contains(.nonactivatingPanel))
        let workspace = try XCTUnwrap(coordinator.workspaceWindow)
        XCTAssertEqual(workspace.level, .normal)
        coordinator.requestClose()
        coordinator.completeClosing()

        XCTAssertTrue(originalPanel === coordinator.panel)
        XCTAssertTrue(workspace === coordinator.workspaceWindow)
        XCTAssertFalse(workspace.isVisible)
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

    func testIdleHitTestConvertsClickIntoFlippedRegionSpace() throws {
        // Install the overlay in a real window under an unflipped superview so
        // hitTest receives points in bottom-left superview space, exactly as
        // AppKit delivers them. The region hugs the TOP of the flipped overlay,
        // so Miku's true on-screen click and its vertical mirror land on
        // opposite sides of it — diverging only once hitTest converts the
        // incoming point into this flipped view's space.
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let container = try XCTUnwrap(window.contentView)
        let root = OverlayHitTestView(frame: container.bounds)
        let hostedContent = NSView(frame: root.bounds)
        root.addSubview(hostedContent)
        container.addSubview(root)
        root.idlePassthroughEnabled = true
        root.interactiveRegion = CGRect(x: 600, y: 40, width: 160, height: 120)

        // Region center (680, 100) in the overlay's flipped space maps to the
        // superview point (680, 600 - 100) = (680, 500): Miku's real position.
        XCTAssertTrue(
            root.hitTest(CGPoint(x: 680, y: 500)) === hostedContent,
            "A click at Miku's real on-screen position must hit the overlay."
        )
        // The vertically mirrored point (680, 100) only matches when the region
        // is read in the wrong (unconverted) space.
        XCTAssertNil(
            root.hitTest(CGPoint(x: 680, y: 100)),
            "The vertically mirrored point must pass through, not hit Miku."
        )
    }

    func testDockRevealPromotesOnlyIdleMikuUntilTheAppLosesFocus() {
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_280, height: 800),
            terminalSession: TerminalSessionModel(
                persistence: TerminalSessionPersistence(url: nil),
                shell: "/bin/sh"
            ),
            ordersFront: false
        )

        coordinator.revealFromDock()
        XCTAssertEqual(coordinator.panel.level, .floating)

        coordinator.returnIdleToDesktop()
        XCTAssertGreaterThan(
            coordinator.panel.level.rawValue,
            Int(CGWindowLevelForKey(.desktopIconWindow))
        )
        XCTAssertLessThan(coordinator.panel.level.rawValue, NSWindow.Level.normal.rawValue)
    }

    func testClosingExpandedTerminalReturnsToTheSameSmallIdleCompanion() {
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_280, height: 800),
            terminalSession: session,
            ordersFront: false
        )
        let panel = coordinator.panel

        coordinator.requestOpen()
        coordinator.completeOpening()
        XCTAssertTrue(session.isRunning)

        coordinator.requestClose()
        coordinator.completeClosing()

        XCTAssertTrue(panel === coordinator.panel)
        XCTAssertFalse(session.isRunning)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(panel.level, .floating)
    }

    func testClickingVisibleMikuCharacterOpensTheTerminalPanel() throws {
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_280, height: 800),
            terminalSession: session,
            ordersFront: false
        )
        let idleFrame = PresentationLayout
            .metrics(in: coordinator.panel.contentView!.bounds.size)
            .idleEntryFrame
        let clickPoint = CGPoint(
            x: idleFrame.midX,
            y: coordinator.panel.contentView!.bounds.height - idleFrame.midY
        )
        let down = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: clickPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: coordinator.panel.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        let up = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: clickPoint,
            modifierFlags: [],
            timestamp: 0.1,
            windowNumber: coordinator.panel.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 0
        ))

        coordinator.panel.sendEvent(down)
        XCTAssertNil(coordinator.workspaceWindow)
        coordinator.panel.sendEvent(up)

        let workspace = try XCTUnwrap(coordinator.workspaceWindow)
        XCTAssertEqual(workspace.level, .normal)
        coordinator.completeOpening()
        XCTAssertTrue(session.isRunning)
    }

    func testClickingOutsideIdleMikuRegionDoesNotOpenThePanel() throws {
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_280, height: 800),
            terminalSession: TerminalSessionModel(
                persistence: TerminalSessionPersistence(url: nil),
                shell: "/bin/sh"
            ),
            ordersFront: false
        )
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: CGPoint(x: 80, y: 80),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: coordinator.panel.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))

        coordinator.panel.sendEvent(event)

        XCTAssertNil(coordinator.workspaceWindow)
        XCTAssertTrue(coordinator.panel.styleMask.contains(.nonactivatingPanel))
    }

    func testAgentCoordinatorDoesNotInstallHiddenWorkspaceShortcuts() {
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_280, height: 800),
            terminalSession: TerminalSessionModel(
                persistence: TerminalSessionPersistence(url: nil),
                shell: "/bin/sh"
            ),
            ordersFront: false
        )

        coordinator.requestOpen()

        XCTAssertNil(coordinator.workspaceWindow?.onNewTab)
        XCTAssertNil(coordinator.workspaceWindow?.onSplitRight)
        XCTAssertNil(coordinator.workspaceWindow?.onSplitBottom)
    }

    func testWorkspaceWindowDoesNotConsumeWorkspaceShortcutsWithoutHandlers() throws {
        let window = WorkspaceWindow(
            contentRect: CGRect(x: 0, y: 0, width: 960, height: 640)
        )
        let commandT = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "t",
            charactersIgnoringModifiers: "t",
            isARepeat: false,
            keyCode: 17
        ))

        XCTAssertFalse(window.performKeyEquivalent(with: commandT))
    }

    func testCommandWRoutesToCloseWithoutClosingWorkspaceWindow() throws {
        let window = WorkspaceWindow(
            contentRect: CGRect(x: 0, y: 0, width: 960, height: 640)
        )
        var closeRequests = 0
        window.onCloseRequest = { closeRequests += 1 }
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

        XCTAssertTrue(window.performKeyEquivalent(with: event))
        XCTAssertEqual(closeRequests, 1)
        XCTAssertFalse(window.isReleasedWhenClosed)
    }

    func testWorkspaceWindowIsAStandardTransparentWindow() throws {
        let session = TerminalSessionModel(
            persistence: TerminalSessionPersistence(url: nil),
            shell: "/bin/sh"
        )
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_280, height: 800),
            terminalSession: session,
            ordersFront: false
        )

        coordinator.requestOpen()
        coordinator.completeOpening()
        XCTAssertTrue(session.isRunning)
        let window = try XCTUnwrap(coordinator.workspaceWindow)

        XCTAssertTrue(window.styleMask.contains(.titled))
        XCTAssertTrue(window.styleMask.contains(.closable))
        XCTAssertTrue(window.styleMask.contains(.miniaturizable))
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .clear)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        // The tall-titlebar accessory grows the hidden titlebar so the traffic
        // lights sit lower, toward the bubble header's vertical center. AppKit
        // owns the accessory's final frame, so only its presence is asserted.
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
        XCTAssertNotNil(window.standardWindowButton(.closeButton))
        XCTAssertNotNil(window.standardWindowButton(.zoomButton))

        // The red close button must return to idle, never terminate the app.
        XCTAssertFalse(coordinator.windowShouldClose(window))
        coordinator.completeClosing()
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(session.isRunning)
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

    func testMouseDownThroughTerminalHierarchyLeavesTextViewAsFirstResponder() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let host = TerminalOutputHostView(frame: window.contentView!.bounds, renderer: nil)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.makeKeyAndOrderFront(nil)
        _ = window.makeFirstResponder(nil)

        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: CGPoint(x: 320, y: 240),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        let mouseUp = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: event.locationInWindow,
            modifierFlags: [],
            timestamp: 0.1,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        ))
        let hitView = host.hitTest(event.locationInWindow)
        XCTAssertTrue(hitView is TerminalOutputTextView)
        NSApp.postEvent(mouseUp, atStart: false)
        window.sendEvent(event)

        XCTAssertTrue(host.hasDirectTerminalFocus)
    }
}
