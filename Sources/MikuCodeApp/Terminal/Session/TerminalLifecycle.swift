import Foundation

enum TerminalSessionState: Equatable, Sendable {
    case stopped
    case running
    case exited(Int32)
}

enum TerminalSessionError: Error, Equatable, Sendable {
    case alreadyRunning
    case notRunning
    case emptyInput
    case invalidPaste
    case invalidSize
    case inputQueueFull
    case launchFailed(Int32)
    case systemCall(String, Int32)
}

struct TerminalSessionLifecycle: Sendable {
    private(set) var state = TerminalSessionState.stopped

    mutating func start() throws {
        guard state != .running else { throw TerminalSessionError.alreadyRunning }
        state = .running
    }

    func validateInput(_ data: Data) throws {
        guard state == .running else { throw TerminalSessionError.notRunning }
        guard !data.isEmpty else { throw TerminalSessionError.emptyInput }
    }

    func validateResize(columns: Int, rows: Int) throws {
        guard state == .running else { throw TerminalSessionError.notRunning }
        guard columns > 0, rows > 0 else { throw TerminalSessionError.invalidSize }
    }

    mutating func stop() throws {
        guard state == .running else { throw TerminalSessionError.notRunning }
        state = .stopped
    }

    mutating func didExit(status: Int32) {
        state = .exited(status)
    }
}
