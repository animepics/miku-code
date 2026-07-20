import XCTest
@testable import MikuCodeApp

final class PresentationStateMachineTests: XCTestCase {
    func testPresentationRunsIdleOpeningTerminalClosingIdle() {
        var machine = PresentationStateMachine()

        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.send(.requestOpen).destination, .opening)
        XCTAssertEqual(
            machine.send(.finishOpening),
            PresentationTransition(
                source: .opening,
                destination: .terminal,
                effects: [.startTerminal, .focusTerminal]
            )
        )
        XCTAssertEqual(
            machine.send(.requestClose),
            PresentationTransition(
                source: .terminal,
                destination: .closing,
                effects: [.stopTerminal]
            )
        )
        XCTAssertEqual(machine.send(.finishClosing).destination, .idle)
    }

    func testRepeatedAndOutOfOrderEventsAreIdempotent() {
        var machine = PresentationStateMachine()

        XCTAssertTrue(machine.send(.finishOpening).isNoOp)
        XCTAssertFalse(machine.send(.requestOpen).isNoOp)
        XCTAssertTrue(machine.send(.requestOpen).isNoOp)
        XCTAssertFalse(machine.send(.requestClose).isNoOp)
        XCTAssertTrue(machine.send(.requestClose).isNoOp)
        XCTAssertFalse(machine.send(.finishClosing).isNoOp)
        XCTAssertTrue(machine.send(.finishClosing).isNoOp)
    }

    func testClosingDuringOpeningNeverStartsOrStopsTerminal() {
        var machine = PresentationStateMachine()

        _ = machine.send(.requestOpen)
        let transition = machine.send(.requestClose)

        XCTAssertEqual(transition.destination, .closing)
        XCTAssertTrue(transition.effects.isEmpty)
    }
}

@MainActor
final class PresentationStoreTests: XCTestCase {
    func testTerminalLifecycleIsTiedOnlyToTerminalState() {
        let terminal = TerminalLifecycleSpy()
        let store = AppPresentationStore(terminalLifecycle: terminal)

        XCTAssertTrue(store.requestOpen())
        XCTAssertFalse(store.requestOpen())
        XCTAssertEqual(store.state, .opening)
        XCTAssertEqual(terminal.startCount, 0)

        XCTAssertTrue(store.finishOpening())
        XCTAssertEqual(store.state, .terminal)
        XCTAssertEqual(terminal.startCount, 1)
        XCTAssertEqual(store.focusRequestID, 1)
        XCTAssertFalse(store.finishOpening())
        XCTAssertEqual(terminal.startCount, 1)

        XCTAssertTrue(store.requestClose())
        XCTAssertEqual(store.state, .closing)
        XCTAssertEqual(terminal.stopCount, 1)
        XCTAssertFalse(store.requestClose())
        XCTAssertEqual(terminal.stopCount, 1)

        XCTAssertTrue(store.finishClosing())
        XCTAssertEqual(store.state, .idle)
    }
}

final class PresentationLayoutTests: XCTestCase {
    func testBubbleResizeKeepsFrameOnScreenAndLeavesMikuRail() {
        let size = CGSize(width: 1_440, height: 900)
        let initial = PresentationLayout.metrics(in: size).terminalFrame
        let bounds = TerminalBubbleLayout.resizeBounds(in: size)

        for edge in TerminalBubbleResizeEdge.allCases {
            let resized = TerminalBubbleLayout.resized(
                initial,
                by: CGSize(width: 9_999, height: 9_999),
                edge: edge,
                within: bounds
            )
            XCTAssertTrue(bounds.frame.contains(resized), "\\(edge) escaped the display bounds")
            XCTAssertGreaterThanOrEqual(resized.width, bounds.minimumSize.width)
            XCTAssertGreaterThanOrEqual(resized.height, bounds.minimumSize.height)
        }

        let larger = TerminalBubbleLayout.resized(
            initial,
            by: CGSize(width: 600, height: 600),
            edge: .bottomRight,
            within: bounds
        )

        XCTAssertEqual(larger.minX, initial.minX)
        XCTAssertEqual(larger.maxX, bounds.frame.maxX)
        XCTAssertEqual(larger.maxY, bounds.frame.maxY)
        XCTAssertGreaterThanOrEqual(size.width - larger.maxX, size.width * 0.10)

        let smaller = TerminalBubbleLayout.resized(
            initial,
            by: CGSize(width: 9_999, height: 9_999),
            edge: .topLeft,
            within: bounds
        )

        XCTAssertEqual(smaller.size, bounds.minimumSize)
        XCTAssertTrue(bounds.frame.contains(smaller))
    }

    func testSelectsTheDisplayContainingThePointerInsteadOfArbitraryMainDisplay() {
        let builtIn = CGRect(x: 0, y: 0, width: 1_728, height: 1_117)
        let external = CGRect(x: 1_728, y: -152, width: 1_920, height: 1_080)

        XCTAssertEqual(
            DisplayFrameSelector.frame(containing: CGPoint(x: 640, y: 540), in: [builtIn, external]),
            builtIn
        )
        XCTAssertEqual(
            DisplayFrameSelector.frame(containing: CGPoint(x: 2_400, y: 400), in: [builtIn, external]),
            external
        )
    }

    func testWorkspacePresentsOnTheDisplayTheIdleMikuOccupies() {
        let builtIn = CGRect(x: 0, y: 0, width: 1_728, height: 1_117)
        let external = CGRect(x: 1_728, y: -152, width: 1_920, height: 1_080)
        let externalVisible = external.insetBy(dx: 0, dy: 12)

        // Window created on the built-in display, Miku now on the external one:
        // the presentation must move it to the external display's visible frame.
        XCTAssertEqual(
            WorkspaceDisplayPlacement.frameForPresentation(
                windowScreenFrame: builtIn,
                targetScreenFrame: external,
                targetVisibleFrame: externalVisible,
                isFullScreen: false
            ),
            externalVisible
        )

        // A window that has never been on screen also moves to Miku's display.
        XCTAssertEqual(
            WorkspaceDisplayPlacement.frameForPresentation(
                windowScreenFrame: nil,
                targetScreenFrame: external,
                targetVisibleFrame: externalVisible,
                isFullScreen: false
            ),
            externalVisible
        )

        // Same display: keep the user's manually adjusted frame.
        XCTAssertNil(
            WorkspaceDisplayPlacement.frameForPresentation(
                windowScreenFrame: external,
                targetScreenFrame: external,
                targetVisibleFrame: externalVisible,
                isFullScreen: false
            )
        )

        // Never fight an in-flight full-screen transition.
        XCTAssertNil(
            WorkspaceDisplayPlacement.frameForPresentation(
                windowScreenFrame: builtIn,
                targetScreenFrame: external,
                targetVisibleFrame: externalVisible,
                isFullScreen: true
            )
        )
    }

    func testAdaptiveMetricsKeepTerminalLargeAndMikuFarRight() {
        let displaySizes = [
            CGSize(width: 1_024, height: 768),
            CGSize(width: 1_440, height: 900),
            CGSize(width: 1_728, height: 1_117)
        ]

        for size in displaySizes {
            let metrics = PresentationLayout.metrics(in: size)
            let terminalWidthRatio = metrics.terminalFrame.width / size.width
            let terminalHeightRatio = metrics.terminalFrame.height / size.height

            XCTAssertGreaterThanOrEqual(terminalWidthRatio, 0.76)
            XCTAssertLessThanOrEqual(terminalWidthRatio, 0.78)
            XCTAssertGreaterThanOrEqual(terminalHeightRatio, 0.80)
            XCTAssertLessThanOrEqual(terminalHeightRatio, 0.88)
            XCTAssertGreaterThan(metrics.mikuFrame.midX, size.width * 0.84)
            XCTAssertLessThan(metrics.mikuFrame.width / size.width, 0.25)
            XCTAssertEqual(metrics.mikuFrame.maxX, size.width - 16, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(
                metrics.mikuFrame.height,
                metrics.terminalFrame.height * 0.88
            )
            XCTAssertTrue(
                metrics.terminalFrame.intersection(metrics.mikuFrame).isNull,
                "The Miku close target must never cover the coding workspace."
            )
            XCTAssertGreaterThanOrEqual(
                metrics.mikuFrame.minX - metrics.terminalFrame.maxX,
                MikuVisualTokens.mikuWorkspaceGap
            )
        }
    }

    func testIdleEntryRemainsSmallAndLowerRight() {
        let size = CGSize(width: 1_440, height: 900)
        let frame = PresentationLayout.metrics(in: size).idleEntryFrame

        XCTAssertEqual(frame.size, CGSize(width: 220, height: 360))
        XCTAssertEqual(frame.maxX, size.width - 24)
        XCTAssertEqual(
            frame.maxY,
            size.height - MikuVisualTokens.space6 - MikuVisualTokens.idleBottomLift
        )
        XCTAssertLessThan(frame.width * frame.height, size.width * size.height * 0.07)
    }
}

@MainActor
private final class TerminalLifecycleSpy: PresentationTerminalLifecycle {
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func start() {
        startCount += 1
    }

    func stop() {
        stopCount += 1
    }
}
