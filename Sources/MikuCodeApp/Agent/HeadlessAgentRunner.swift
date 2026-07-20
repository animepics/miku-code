import Foundation

enum AgentRunOutcome: Equatable {
    case exited(Int32)
    case terminated
}

/// One agent run: launched once, streams normalized events, reports completion
/// exactly once. Abstracted so tests drive the workspace model without spawning
/// real processes.
@MainActor
protocol AgentRunProcess: AnyObject {
    var onEvent: ((AgentStreamEvent) -> Void)? { get set }
    var onCompletion: ((AgentRunOutcome) -> Void)? { get set }
    func launch() -> Bool
    func cancel()
}

/// Runs one headless agent turn (`claude -p --output-format stream-json` /
/// `codex exec --json`) as a subprocess of the user's login shell so the CLI is
/// resolved from their normal PATH. Stdout JSONL is parsed into transcript
/// events; the terminal PTY is never involved — it stays a plain auxiliary
/// shell.
@MainActor
final class HeadlessAgentRunner: AgentRunProcess {
    var onEvent: ((AgentStreamEvent) -> Void)?
    var onCompletion: ((AgentRunOutcome) -> Void)?

    private let command: String
    private let workingDirectory: URL?
    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let lines = LineAccumulator()
    private let parser = AgentEventStreamParser()
    private var didComplete = false

    convenience init(request: AgentRunRequest, workingDirectory: URL?) {
        self.init(command: request.headlessCommand, workingDirectory: workingDirectory)
    }

    /// Exposed for tests, which substitute a script that prints JSONL fixtures
    /// for the real CLI.
    init(command: String, workingDirectory: URL?) {
        self.command = command
        self.workingDirectory = workingDirectory
    }

    func launch() -> Bool {
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        // Drain stderr so the child never blocks on a full pipe; its content is
        // not part of the structured stream.
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }
        let accumulator = lines
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            let completeLines = accumulator.append(data)
            guard !completeLines.isEmpty, let self else { return }
            Task { @MainActor in
                self.emit(lines: completeLines)
            }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            let reason = finished.terminationReason
            guard let self else { return }
            Task { @MainActor in
                self.finish(status: status, reason: reason)
            }
        }
        do {
            try process.run()
            return true
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            return false
        }
    }

    func cancel() {
        guard process.isRunning else { return }
        process.terminate()
    }

    private func emit(lines: [String]) {
        guard !didComplete else { return }
        for line in lines {
            for event in parser.events(fromLine: line) {
                onEvent?(event)
            }
        }
    }

    private func finish(status: Int32, reason: Process.TerminationReason) {
        guard !didComplete else { return }
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        // Flush any final partial line the handler had not seen yet.
        let remainder = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? nil
        var tail = lines.append(remainder ?? Data())
        if let last = lines.flush() {
            tail.append(last)
        }
        emit(lines: tail)
        didComplete = true
        onCompletion?(reason == .uncaughtSignal ? .terminated : .exited(status))
    }
}

/// Thread-safe byte-to-line splitter shared between the pipe's readability
/// handler (background queue) and the main-actor flush at termination.
final class LineAccumulator: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()

    /// Appends raw bytes and returns every newline-terminated line completed by
    /// this chunk.
    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        var complete: [String] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let lineData = buffer[buffer.startIndex ..< newline]
            complete.append(String(decoding: lineData, as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex ... newline)
        }
        return complete
    }

    /// Returns the trailing unterminated line, if any, and clears the buffer.
    func flush() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !buffer.isEmpty else { return nil }
        let line = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll()
        return line
    }
}
