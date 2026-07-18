import AppKit
import XCTest
@testable import MikuCodeApp

final class TerminalWorkspaceViewTests: XCTestCase {
    func testRightAndBottomShortcutsRequireExactModifierSets() throws {
        let right = try keyEvent(characters: "d", modifiers: .command)
        let bottom = try keyEvent(characters: "d", modifiers: [.command, .shift])
        let option = try keyEvent(characters: "d", modifiers: [.command, .option])
        let control = try keyEvent(characters: "d", modifiers: [.command, .control])

        XCTAssertEqual(TerminalWorkspaceShortcut.action(for: right), .splitRight)
        XCTAssertEqual(TerminalWorkspaceShortcut.action(for: bottom), .splitBottom)
        XCTAssertNil(TerminalWorkspaceShortcut.action(for: option))
        XCTAssertNil(TerminalWorkspaceShortcut.action(for: control))
    }

    func testNewTabShortcutRequiresCommandOnly() throws {
        let newTab = try keyEvent(characters: "t", modifiers: .command)
        let shift = try keyEvent(characters: "t", modifiers: [.command, .shift])
        let option = try keyEvent(characters: "t", modifiers: [.command, .option])
        let control = try keyEvent(characters: "t", modifiers: [.command, .control])

        XCTAssertEqual(TerminalWorkspaceShortcut.action(for: newTab), .newTab)
        XCTAssertNil(TerminalWorkspaceShortcut.action(for: shift))
        XCTAssertNil(TerminalWorkspaceShortcut.action(for: option))
        XCTAssertNil(TerminalWorkspaceShortcut.action(for: control))
    }

    func testCompactHeaderRequiresScrollableTabStripForFiveTabs() {
        let fiveTabContentWidth = TerminalWorkspaceHeaderLayout.tabContentWidth(for: 5)

        XCTAssertEqual(TerminalWorkspaceHeaderLayout.tabWidth, 48)
        XCTAssertGreaterThan(
            fiveTabContentWidth,
            TerminalWorkspaceHeaderLayout.compactTabStripWidth
        )
    }

    func testResizeHandlesDoNotClaimTheComposerInterior() {
        let bounds = CGRect(x: 0, y: 0, width: 1_000, height: 700)
        let regions = TerminalResizeHitRegions(in: bounds)

        XCTAssertFalse(regions.contains(CGPoint(x: 500, y: 350)))
        XCTAssertTrue(regions.contains(CGPoint(x: 500, y: 4)))
        XCTAssertTrue(regions.contains(CGPoint(x: 4, y: 350)))
        XCTAssertTrue(regions.contains(CGPoint(x: 996, y: 696)))
    }

    func testNestedLayoutSplitsTheFocusedPane() {
        let first = TerminalWorkspaceLeafID(rawValue: UUID())
        let second = TerminalWorkspaceLeafID(rawValue: UUID())
        let third = TerminalWorkspaceLeafID(rawValue: UUID())
        let root = TerminalWorkspaceNode.split(
            orientation: .vertical,
            first: .leaf(TerminalWorkspaceLeaf(id: first)),
            second: .split(
                orientation: .horizontal,
                first: .leaf(TerminalWorkspaceLeaf(id: second)),
                second: .leaf(TerminalWorkspaceLeaf(id: third))
            )
        )

        let layout = TerminalWorkspaceLayout.leafFrames(
            for: root,
            in: CGRect(x: 0, y: 0, width: 900, height: 600)
        )

        XCTAssertEqual(layout.count, 3)
        XCTAssertEqual(try XCTUnwrap(layout[first]).width, 450, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(layout[second]).height, 300, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(layout[third]).minY, 300, accuracy: 0.001)
    }

    @MainActor
    func testClickFocusTargetsOnlyThatPaneBeforeTheNextSplit() throws {
        let workspace = TerminalWorkspaceModel(persistence: .disabled)
        let first = workspace.focusedLeafID
        let right = workspace.splitRight()

        workspace.focus(first)
        let bottom = workspace.splitBottom()

        guard case let .split(_, nestedFirst, nestedSecond) = try XCTUnwrap(workspace.selectedTab?.root) else {
            return XCTFail("expected a split root")
        }
        guard case let .split(orientation, firstNode, secondNode) = nestedFirst else {
            return XCTFail("expected the clicked first pane to be split")
        }
        XCTAssertEqual(orientation, .horizontal)
        XCTAssertEqual(firstNode.leafIDs, Set([first]))
        XCTAssertEqual(secondNode.leafIDs, Set([bottom]))
        XCTAssertEqual(nestedSecond.leafIDs, Set([right]))
        XCTAssertEqual(workspace.focusedLeafID, bottom)
    }

    @MainActor
    func testPanelShortcutRoutesToSplitCallbackWithoutASecondWindowOrInputPath() throws {
        let panel = MikuPanel(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isTerminalPresented = true
        var rightSplits = 0
        var bottomSplits = 0
        panel.onSplitRight = { rightSplits += 1 }
        panel.onSplitBottom = { bottomSplits += 1 }

        let right = try keyEvent(characters: "d", modifiers: .command)
        let bottom = try keyEvent(characters: "d", modifiers: [.command, .shift])
        let rejected = try keyEvent(characters: "d", modifiers: [.command, .option])

        XCTAssertTrue(panel.performKeyEquivalent(with: right))
        XCTAssertTrue(panel.performKeyEquivalent(with: bottom))
        XCTAssertFalse(panel.performKeyEquivalent(with: rejected))
        XCTAssertEqual(rightSplits, 1)
        XCTAssertEqual(bottomSplits, 1)
    }

    @MainActor
    func testPanelCommandTRoutesToNewTabCallbackWithoutCreatingAWindow() throws {
        let panel = MikuPanel(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isTerminalPresented = true
        var newTabs = 0
        panel.onNewTab = { newTabs += 1 }

        let newTab = try keyEvent(characters: "t", modifiers: .command)
        let rejected = try keyEvent(characters: "t", modifiers: [.command, .option])

        XCTAssertTrue(panel.performKeyEquivalent(with: newTab))
        XCTAssertFalse(panel.performKeyEquivalent(with: rejected))
        XCTAssertEqual(newTabs, 1)
    }

    @MainActor
    func testPanelDoesNotRouteWorkspaceShortcutsWhileIdle() throws {
        let panel = MikuPanel(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        var newTabs = 0
        panel.onNewTab = { newTabs += 1 }

        let newTab = try keyEvent(characters: "t", modifiers: .command)

        XCTAssertFalse(panel.performKeyEquivalent(with: newTab))
        XCTAssertEqual(newTabs, 0)
    }

    @MainActor
    func testCreatingAndSelectingTabsUsesTheWorkspaceModel() {
        let workspace = TerminalWorkspaceModel()
        let originalTab = workspace.state.selectedTabID
        let newTab = workspace.createTab()

        XCTAssertEqual(workspace.state.tabs.count, 2)
        XCTAssertEqual(workspace.state.selectedTabID, newTab)

        workspace.selectTab(originalTab)
        XCTAssertEqual(workspace.state.selectedTabID, originalTab)
    }

    private func keyEvent(
        characters: String,
        modifiers: NSEvent.ModifierFlags
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: 2
        ))
    }
}
