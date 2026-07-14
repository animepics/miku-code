import XCTest
@testable import MikuCodeApp

final class TerminalLifecycleTests: XCTestCase {
    func testRejectsInvalidLifecycleAndInput() throws {
        var lifecycle = TerminalSessionLifecycle()

        XCTAssertThrowsError(try lifecycle.validateInput(Data("echo nope".utf8))) {
            XCTAssertEqual($0 as? TerminalSessionError, .notRunning)
        }
        try lifecycle.start()
        XCTAssertThrowsError(try lifecycle.start())
        try lifecycle.stop()
        XCTAssertThrowsError(try lifecycle.stop())
    }

    func testRejectsEmptyInputAndInvalidResizeWhileRunning() throws {
        var lifecycle = TerminalSessionLifecycle()
        try lifecycle.start()

        XCTAssertThrowsError(try lifecycle.validateInput(Data())) {
            XCTAssertEqual($0 as? TerminalSessionError, .emptyInput)
        }
        XCTAssertThrowsError(try lifecycle.validateResize(columns: 0, rows: 24)) {
            XCTAssertEqual($0 as? TerminalSessionError, .invalidSize)
        }
        XCTAssertNoThrow(try lifecycle.validateResize(columns: 80, rows: 24))
    }

    func testExitTransitionsToExitedAndCanRestart() throws {
        var lifecycle = TerminalSessionLifecycle()
        try lifecycle.start()
        lifecycle.didExit(status: 7)
        XCTAssertEqual(lifecycle.state, .exited(7))
        try lifecycle.start()
        XCTAssertEqual(lifecycle.state, .running)
    }
}
