import XCTest
@testable import MikuCodeApp

final class AgentWorkspaceLayoutTests: XCTestCase {
    func testResizedTerminalHeightClampsToPanelBounds() {
        // Dragging up (negative translation) grows the panel to at most 60% of
        // the workspace height.
        XCTAssertEqual(
            AgentWorkspaceLayout.resizedTerminalHeight(base: 200, dragTranslation: -1_000, workspaceHeight: 800),
            800 * 0.6
        )
        // Dragging down shrinks it, but the live height never collapses below
        // the minimum — closing is a separate decision at drag end.
        XCTAssertEqual(
            AgentWorkspaceLayout.resizedTerminalHeight(base: 200, dragTranslation: 1_000, workspaceHeight: 800),
            AgentWorkspaceLayout.terminalMinHeight
        )
        XCTAssertEqual(
            AgentWorkspaceLayout.resizedTerminalHeight(base: 200, dragTranslation: 40, workspaceHeight: 800),
            160
        )
    }

    func testTerminalDragClosesOnlyBelowThreshold() {
        // 200 - 150 = 50 < 56: the drag ended under the close threshold.
        XCTAssertTrue(AgentWorkspaceLayout.terminalDragShouldClose(base: 200, dragTranslation: 150))
        // 200 - 100 = 100: still an ordinary resize.
        XCTAssertFalse(AgentWorkspaceLayout.terminalDragShouldClose(base: 200, dragTranslation: 100))
        // Dragging upward can never close.
        XCTAssertFalse(AgentWorkspaceLayout.terminalDragShouldClose(base: 200, dragTranslation: -40))
    }
}
