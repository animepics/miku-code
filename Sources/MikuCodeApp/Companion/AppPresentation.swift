import CoreGraphics
import SwiftUI

enum PresentationState: String, CaseIterable, Sendable {
    case idle
    case opening
    case terminal
    case closing
}

enum PresentationEvent: Sendable {
    case requestOpen
    case finishOpening
    case requestClose
    case finishClosing
}

enum PresentationEffect: Equatable, Sendable {
    case startTerminal
    case stopTerminal
    case focusTerminal
}

struct PresentationTransition: Equatable, Sendable {
    let source: PresentationState
    let destination: PresentationState
    let effects: [PresentationEffect]

    var isNoOp: Bool {
        source == destination && effects.isEmpty
    }
}

struct PresentationStateMachine: Sendable {
    private(set) var state: PresentationState = .idle

    mutating func send(_ event: PresentationEvent) -> PresentationTransition {
        let source = state
        let destination: PresentationState
        let effects: [PresentationEffect]

        switch (state, event) {
        case (.idle, .requestOpen):
            destination = .opening
            effects = []
        case (.opening, .finishOpening):
            destination = .terminal
            effects = [.startTerminal, .focusTerminal]
        case (.opening, .requestClose):
            destination = .closing
            effects = []
        case (.terminal, .requestClose):
            destination = .closing
            effects = [.stopTerminal]
        case (.closing, .finishClosing):
            destination = .idle
            effects = []
        default:
            destination = source
            effects = []
        }

        state = destination
        return PresentationTransition(
            source: source,
            destination: destination,
            effects: effects
        )
    }
}

@MainActor
protocol PresentationTerminalLifecycle: AnyObject {
    func start()
    func stop()
}

extension TerminalSessionModel: PresentationTerminalLifecycle { }

extension TerminalWorkspaceModel: PresentationTerminalLifecycle {
    func start() {
        startAllSessions()
    }

    func stop() {
        stopAllSessions()
    }
}

@MainActor
final class AppPresentationStore: ObservableObject {
    @Published private(set) var state: PresentationState = .idle
    @Published private(set) var focusRequestID = 0

    private var machine = PresentationStateMachine()
    private let terminalLifecycle: any PresentationTerminalLifecycle

    init(terminalLifecycle: any PresentationTerminalLifecycle) {
        self.terminalLifecycle = terminalLifecycle
    }

    @discardableResult
    func requestOpen() -> Bool {
        apply(.requestOpen)
    }

    @discardableResult
    func finishOpening() -> Bool {
        apply(.finishOpening)
    }

    @discardableResult
    func requestClose() -> Bool {
        apply(.requestClose)
    }

    @discardableResult
    func finishClosing() -> Bool {
        apply(.finishClosing)
    }

    func requestTerminalFocus() {
        focusRequestID &+= 1
    }

    private func apply(_ event: PresentationEvent) -> Bool {
        let transition = machine.send(event)
        guard !transition.isNoOp else { return false }

        state = transition.destination
        for effect in transition.effects {
            switch effect {
            case .startTerminal:
                terminalLifecycle.start()
            case .stopTerminal:
                terminalLifecycle.stop()
            case .focusTerminal:
                focusRequestID &+= 1
            }
        }
        return true
    }
}

struct PresentationLayoutMetrics: Equatable {
    let idleEntryFrame: CGRect
    let terminalFrame: CGRect
    let mikuFrame: CGRect
}

enum TerminalBubbleResizeEdge: CaseIterable {
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left
    case topLeft

    var adjustsLeft: Bool {
        self == .left || self == .topLeft || self == .bottomLeft
    }

    var adjustsRight: Bool {
        self == .right || self == .topRight || self == .bottomRight
    }

    var adjustsTop: Bool {
        self == .top || self == .topLeft || self == .topRight
    }

    var adjustsBottom: Bool {
        self == .bottom || self == .bottomLeft || self == .bottomRight
    }
}

struct TerminalBubbleResizeBounds: Equatable {
    let frame: CGRect
    let minimumSize: CGSize
}

enum TerminalBubbleLayout {
    static func resizeBounds(in size: CGSize) -> TerminalBubbleResizeBounds {
        let inset = MikuVisualTokens.space6
        let width = max(1, size.width)
        let height = max(1, size.height)
        let minimumMikuRail = max(120, width * 0.10) + MikuVisualTokens.mikuWorkspaceGap
        let frame = CGRect(
            x: inset,
            y: inset,
            width: max(1, width - inset - minimumMikuRail),
            height: max(1, height - inset * 2)
        )
        let minimumSize = CGSize(
            width: min(frame.width, max(480, width * 0.42)),
            height: min(frame.height, max(320, height * 0.42))
        )
        return TerminalBubbleResizeBounds(frame: frame, minimumSize: minimumSize)
    }

    static func resized(
        _ frame: CGRect,
        by translation: CGSize,
        edge: TerminalBubbleResizeEdge,
        within bounds: TerminalBubbleResizeBounds
    ) -> CGRect {
        let minimumWidth = bounds.minimumSize.width
        let minimumHeight = bounds.minimumSize.height
        var minX = frame.minX
        var maxX = frame.maxX
        var minY = frame.minY
        var maxY = frame.maxY

        if edge.adjustsLeft {
            minX = min(maxX - minimumWidth, max(bounds.frame.minX, minX + translation.width))
        }
        if edge.adjustsRight {
            maxX = max(minX + minimumWidth, min(bounds.frame.maxX, maxX + translation.width))
        }
        if edge.adjustsTop {
            minY = min(maxY - minimumHeight, max(bounds.frame.minY, minY + translation.height))
        }
        if edge.adjustsBottom {
            maxY = max(minY + minimumHeight, min(bounds.frame.maxY, maxY + translation.height))
        }

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

enum DisplayFrameSelector {
    static func frame(containing point: CGPoint, in frames: [CGRect]) -> CGRect? {
        frames.first(where: { $0.contains(point) })
    }
}

/// Decides where the reused workspace window must be placed before each
/// presentation. The window is created once, but the idle Miku panel can move
/// to another display between opens (screen-parameter changes rebind it to the
/// display under the pointer) — without this, the workspace reopens on
/// whichever display it was first created on.
enum WorkspaceDisplayPlacement {
    /// Returns the frame the window should adopt, or nil to keep its current
    /// frame (same display — preserves the user's manual size/position — or
    /// mid-full-screen, where reframing fights the system transition).
    static func frameForPresentation(
        windowScreenFrame: CGRect?,
        targetScreenFrame: CGRect,
        targetVisibleFrame: CGRect,
        isFullScreen: Bool
    ) -> CGRect? {
        guard !isFullScreen else { return nil }
        guard windowScreenFrame != targetScreenFrame else { return nil }
        return targetVisibleFrame
    }
}

enum PresentationLayout {
    static func metrics(in size: CGSize) -> PresentationLayoutMetrics {
        let width = max(1, size.width)
        let height = max(1, size.height)
        let activeInset = min(32, max(16, width * 0.03))
        let terminalSize = CGSize(width: width * 0.77, height: height * 0.84)
        let terminalFrame = CGRect(
            x: activeInset,
            y: (height - terminalSize.height) / 2,
            width: terminalSize.width,
            height: terminalSize.height
        )
        let mikuFrame = mikuFrame(for: terminalFrame, in: size)
        let idleSize = CGSize(width: 220, height: 360)
        let idleEntryFrame = CGRect(
            x: width - MikuVisualTokens.space6 - idleSize.width,
            y: height - MikuVisualTokens.space6 - MikuVisualTokens.idleBottomLift - idleSize.height,
            width: idleSize.width,
            height: idleSize.height
        )
        return PresentationLayoutMetrics(
            idleEntryFrame: idleEntryFrame,
            terminalFrame: terminalFrame,
            mikuFrame: mikuFrame
        )
    }

    /// Layout for the standard workspace window: the bubble is anchored flush
    /// to the window's top-left (so the native traffic lights sit at the
    /// bubble's top-left corner) and the Miku rail fills the remaining
    /// trailing region over a transparent background.
    static func workspaceMetrics(in size: CGSize) -> PresentationLayoutMetrics {
        let width = max(1, size.width)
        let height = max(1, size.height)
        let mikuRail = max(200, width * 0.22)
        let terminalFrame = CGRect(
            x: 0,
            y: 0,
            width: max(1, width - mikuRail),
            height: height
        )
        return PresentationLayoutMetrics(
            idleEntryFrame: .zero,
            terminalFrame: terminalFrame,
            mikuFrame: mikuFrame(for: terminalFrame, in: size)
        )
    }

    static func mikuFrame(for terminalFrame: CGRect, in size: CGSize) -> CGRect {
        let width = max(1, size.width)
        let height = max(1, size.height)
        let mikuMaxX = width - MikuVisualTokens.space4
        let mikuMinX = min(mikuMaxX - 1, terminalFrame.maxX + MikuVisualTokens.mikuWorkspaceGap)
        let mikuHeight = terminalFrame.height * 0.92
        return CGRect(
            x: mikuMinX,
            y: (height - mikuHeight) / 2,
            width: max(1, mikuMaxX - mikuMinX),
            height: mikuHeight
        )
    }
}

enum MikuVisualTokens {
    static let space1: CGFloat = 4
    static let space2: CGFloat = 8
    static let space3: CGFloat = 12
    static let space4: CGFloat = 16
    static let space6: CGFloat = 24
    static let space8: CGFloat = 32

    static let openingDuration = 0.24
    static let closingDuration = 0.18
    static let idleBottomLift: CGFloat = 96
    static let idleFloatDuration = 1.8
    static let idleBreathingDuration = 3.6
    static let pressDuration = 0.12
    static let terminalResizeHitSize: CGFloat = 12
    static let mikuWorkspaceGap: CGFloat = 18
    static let terminalFontSize: CGFloat = 13
    static let terminalPaddingX: CGFloat = 16
    static let terminalPaddingY: CGFloat = 12
    static let terminalCellLineHeight: CGFloat = 16

    static let bubbleTop = Color(red: 0.060, green: 0.067, blue: 0.075).opacity(0.98)
    static let bubbleBottom = Color(red: 0.025, green: 0.030, blue: 0.035).opacity(0.99)
    static let bubbleRim = Color.white.opacity(0.11)
    static let terminalText = Color.white.opacity(0.88)
    static let terminalBackground = Color(red: 0.035, green: 0.047, blue: 0.060)
    static let terminalCursor = Color(red: 0.49, green: 0.89, blue: 0.92)
    static let agentMeta = Color.white.opacity(0.46)
    static let agentHeader = Color.white.opacity(0.035)
    static let agentControl = Color.white.opacity(0.075)
    static let mikuTeal = Color(red: 0.224, green: 0.851, blue: 0.812)
    static let mikuTealDeep = Color(red: 0.067, green: 0.498, blue: 0.514)
    static let mikuNeutral = Color.white.opacity(0.82)
    static let focusRing = mikuTeal.opacity(0.88)
}
