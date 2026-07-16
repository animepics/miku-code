import Foundation
import XCTest
@testable import MikuCodeApp

final class TerminalWorkspaceStateTests: XCTestCase {
    func testInitialStateHasOneSelectedFocusedLeaf() {
        let state = TerminalWorkspaceState.initial

        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertEqual(state.selectedTabID, state.tabs[0].id)
        XCTAssertEqual(state.focusedLeafID, state.tabs[0].root.onlyLeafID)
        XCTAssertTrue(state.isValid)
    }

    func testNewTabAppendsAndSelectsAnIndependentLeaf() {
        let state = TerminalWorkspaceState.initial
        let next = state.newTab(
            tabID: TerminalTabID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!),
            sessionID: TerminalSessionID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!),
            leafID: TerminalWorkspaceLeafID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!)
        )

        XCTAssertEqual(next.tabs.count, 2)
        XCTAssertEqual(next.selectedTabID, next.tabs[1].id)
        XCTAssertEqual(next.focusedLeafID, next.tabs[1].root.onlyLeafID)
        XCTAssertNotEqual(next.tabs[0].root.onlyLeafID, next.tabs[1].root.onlyLeafID)
        XCTAssertNotEqual(next.tabs[0].root.onlySessionID, next.tabs[1].root.onlySessionID)
        XCTAssertTrue(next.isValid)
    }

    func testRightSplitKeepsExistingLeafFirstAndFocusesNewLeaf() {
        let state = TerminalWorkspaceState.initial
        let originalLeafID = state.focusedLeafID
        let next = state.splitRight(
            sessionID: fixedSessionID(2),
            leafID: fixedLeafID(2)
        )

        guard case let .split(orientation, first, second) = next.tabs[0].root else {
            return XCTFail("expected a split root")
        }
        XCTAssertEqual(orientation, .vertical)
        XCTAssertEqual(first.onlyLeafID, originalLeafID)
        XCTAssertEqual(second.onlyLeafID, fixedLeafID(2))
        XCTAssertEqual(next.focusedLeafID, fixedLeafID(2))
        XCTAssertTrue(next.isValid)
    }

    func testBottomSplitUsesHorizontalOrientationAndPreservesOrder() {
        let state = TerminalWorkspaceState.initial
        let next = state.splitBottom(
            sessionID: fixedSessionID(3),
            leafID: fixedLeafID(3)
        )

        guard case let .split(orientation, first, second) = next.tabs[0].root else {
            return XCTFail("expected a split root")
        }
        XCTAssertEqual(orientation, .horizontal)
        XCTAssertEqual(first.onlyLeafID, state.focusedLeafID)
        XCTAssertEqual(second.onlyLeafID, fixedLeafID(3))
        XCTAssertEqual(next.focusedLeafID, fixedLeafID(3))
    }

    func testNestedSplitsReplaceFocusedLeafOnly() {
        let initial = TerminalWorkspaceState.initial
        let originalLeafID = initial.focusedLeafID
        let first = initial.splitRight(
            sessionID: fixedSessionID(2),
            leafID: fixedLeafID(2)
        )
        let next = first.splitBottom(
            sessionID: fixedSessionID(3),
            leafID: fixedLeafID(3)
        )

        guard case let .split(_, left, right) = next.tabs[0].root else {
            return XCTFail("expected a split root")
        }
        XCTAssertEqual(left.onlyLeafID, originalLeafID)
        guard case let .split(orientation, nestedFirst, nestedSecond) = right else {
            return XCTFail("expected the focused leaf to become a nested split")
        }
        XCTAssertEqual(orientation, .horizontal)
        XCTAssertEqual(nestedFirst.onlyLeafID, fixedLeafID(2))
        XCTAssertEqual(nestedSecond.onlyLeafID, fixedLeafID(3))
        XCTAssertEqual(next.focusedLeafID, fixedLeafID(3))
        XCTAssertTrue(next.isValid)
    }

    func testStateIsCodableAndHashable() throws {
        let state = TerminalWorkspaceState.initial
            .splitRight(sessionID: fixedSessionID(2), leafID: fixedLeafID(2))
            .newTab(tabID: fixedTabID(2), sessionID: fixedSessionID(3), leafID: fixedLeafID(3))
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(TerminalWorkspaceState.self, from: data)

        XCTAssertEqual(decoded, state)
        XCTAssertEqual(Set([state, decoded]).count, 1)
    }

    private func fixedTabID(_ value: UInt8) -> TerminalTabID {
        TerminalTabID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(value)")!)
    }

    private func fixedSessionID(_ value: UInt8) -> TerminalSessionID {
        TerminalSessionID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-00000000001\(value)")!)
    }

    private func fixedLeafID(_ value: UInt8) -> TerminalWorkspaceLeafID {
        TerminalWorkspaceLeafID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-00000000002\(value)")!)
    }
}
