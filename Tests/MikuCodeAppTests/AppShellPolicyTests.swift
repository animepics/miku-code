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

    func testDockReopenRoutesThroughTheExistingPanel() {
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
        XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        XCTAssertEqual(coordinator.panel.level, .floating)
    }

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

        XCTAssertFalse(originalPanel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(originalPanel.ignoresMouseEvents)
        XCTAssertFalse(originalPanel.becomesKeyOnlyIfNeeded)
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
        XCTAssertFalse(originalPanel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(originalPanel.styleMask.contains(.titled))
        XCTAssertEqual(originalPanel.level, .normal)
        XCTAssertFalse(originalPanel.becomesKeyOnlyIfNeeded)
        XCTAssertFalse(originalPanel.collectionBehavior.contains(.fullScreenAuxiliary))
        coordinator.requestClose()
        coordinator.completeClosing()

        XCTAssertTrue(originalPanel === coordinator.panel)
        XCTAssertFalse(originalPanel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(originalPanel.ignoresMouseEvents)
    }

    func testIdleHitTestingPassesThroughOutsideMikuRegion() {
        let root = OverlayHitTestView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let hostedContent = NSView(frame: root.bounds)
        root.addSubview(hostedContent)
        root.idlePassthroughEnabled = true
        root.interactiveRegion = CGRect(x: 616, y: 352, width: 160, height: 224)

        XCTAssertTrue(
            root.acceptsFirstMouse(for: nil),
            "The idle Miku entry must receive the first click instead of passing it to Finder."
        )
        XCTAssertNil(root.hitTest(CGPoint(x: 200, y: 200)))
        XCTAssertTrue(root.hitTest(CGPoint(x: 700, y: 500)) === hostedContent)

        root.idlePassthroughEnabled = false
        XCTAssertTrue(root.acceptsFirstMouse(for: nil))
        XCTAssertTrue(root.hitTest(CGPoint(x: 200, y: 200)) === hostedContent)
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
        XCTAssertFalse(session.isRunning)

        coordinator.requestClose()
        coordinator.completeClosing()

        XCTAssertTrue(panel === coordinator.panel)
        XCTAssertFalse(session.isRunning)
        XCTAssertFalse(panel.styleMask.contains(.nonactivatingPanel))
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
        XCTAssertFalse(coordinator.panel.isTerminalPresented)
        coordinator.panel.sendEvent(up)

        XCTAssertTrue(coordinator.panel.isTerminalPresented)
        XCTAssertEqual(coordinator.panel.level, .normal)
        coordinator.completeOpening()
        XCTAssertFalse(session.isRunning)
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

        XCTAssertFalse(coordinator.panel.isTerminalPresented)
        XCTAssertFalse(coordinator.panel.styleMask.contains(.nonactivatingPanel))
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

        XCTAssertNil(coordinator.panel.onNewTab)
        XCTAssertNil(coordinator.panel.onSplitRight)
        XCTAssertNil(coordinator.panel.onSplitBottom)
    }

    func testAgentPanelDoesNotConsumeWorkspaceShortcutsWithoutHandlers() throws {
        let panel = MikuPanel(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isTerminalPresented = true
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

        XCTAssertFalse(panel.performKeyEquivalent(with: commandT))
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

    func testActiveWorkspaceRoutesComposerClickToNativeTextInput() throws {
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_728, height: 1_117),
            terminalSession: TerminalSessionModel(
                persistence: TerminalSessionPersistence(url: nil),
                shell: "/bin/sh"
            ),
            ordersFront: false
        )
        coordinator.requestOpen()
        coordinator.completeOpening()

        let panel = coordinator.panel
        panel.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        panel.layoutIfNeeded()
        panel.contentView?.layoutSubtreeIfNeeded()

        let clickPoint = CGPoint(x: 650, y: 139)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: clickPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))

        panel.sendEvent(event)

        XCTAssertTrue(
            panel.firstResponder is NSTextView,
            "Clicking the visible composer field must focus its native text input."
        )

        let textEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: clickPoint,
            modifierFlags: [],
            timestamp: 0.1,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: "x",
            charactersIgnoringModifiers: "x",
            isARepeat: false,
            keyCode: 7
        ))
        panel.sendEvent(textEvent)

        XCTAssertEqual((panel.firstResponder as? NSTextView)?.string, "x")
    }

    func testActiveWorkspaceProviderClickOpensPickerPopover() throws {
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_728, height: 1_117),
            terminalSession: TerminalSessionModel(
                persistence: TerminalSessionPersistence(url: nil),
                shell: "/bin/sh"
            ),
            ordersFront: false
        )
        coordinator.requestOpen()
        coordinator.completeOpening()
        let panel = coordinator.panel
        panel.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        panel.layoutIfNeeded()
        panel.contentView?.layoutSubtreeIfNeeded()

        let hit = panel.contentView?.hitTest(CGPoint(x: 300, y: 139))
        XCTAssertNotNil(hit, "The provider control must remain in the active panel hit-test tree.")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type,
                location: CGPoint(x: 300, y: 139),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ))
            panel.sendEvent(event)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertTrue(
            NSApp.windows.contains { String(describing: type(of: $0)).contains("TUINSWindow") },
            "Clicking the provider control must open its picker popover."
        )
    }

    func testCompletingOpeningFocusesTheComposerWhenPanelIsFrontmost() {
        let coordinator = MikuPanelCoordinator(
            screenFrame: CGRect(x: 0, y: 0, width: 1_728, height: 1_117),
            terminalSession: TerminalSessionModel(
                persistence: TerminalSessionPersistence(url: nil),
                shell: "/bin/sh"
            )
        )

        coordinator.requestOpen()
        coordinator.completeOpening()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertTrue(
            coordinator.panel.firstResponder is NSTextView,
            "Opening the frontmost workspace must focus its prompt input."
        )
    }
}
