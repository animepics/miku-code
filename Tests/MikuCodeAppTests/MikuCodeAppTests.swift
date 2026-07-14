import XCTest
@testable import MikuCodeApp

final class MikuCodeAppTests: XCTestCase {
    func testEachModeAllowsItsNextTransition() {
        for mode in AppMode.allCases {
            XCTAssertTrue(mode.canTransition(to: mode.next))
        }
    }

    func testModesRejectSkippedAndRepeatedTransitions() {
        for source in AppMode.allCases {
            for destination in AppMode.allCases where destination != source.next {
                XCTAssertFalse(
                    source.canTransition(to: destination),
                    "Expected \(source) to reject \(destination)"
                )
            }
        }
    }

    func testOnlyIdleModeCanOpenPreview() {
        for mode in AppMode.allCases {
            XCTAssertEqual(mode.canOpenPreview, mode == .idle)
        }
    }
}
