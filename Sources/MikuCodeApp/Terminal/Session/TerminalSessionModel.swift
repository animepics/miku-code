import Foundation
import SwiftUI

@MainActor
final class TerminalSessionModel: ObservableObject {
    @Published private(set) var snapshot = TerminalSnapshot(lines: [TerminalLine()])
    @Published private(set) var cursorPosition = TerminalCursor.zero
    @Published private(set) var statusText = "STOPPED"
    @Published private(set) var isRunning = false
    @Published private(set) var isBracketedPasteEnabled = false
    var onInputDeliveryUpdate: ((TerminalInputDeliveryUpdate) -> Void)?
    /// Fires after each non-empty output flush. Used by the agent workspace to
    /// re-check run completion (the shell redrawing its prompt is itself output).
    var onOutputFlush: (() -> Void)?

    private var buffer = TerminalBuffer(columns: 80, rows: 24)
    private var lifecycle = TerminalSessionLifecycle()
    private var process: PTYProcess?
    private var generation = 0
    private var pendingFlush: Task<Void, Never>?
    private var lastFlushInstant: ContinuousClock.Instant?
    private static let minimumFlushInterval: Duration = .milliseconds(16) // ~60Hz
    private var lastSize: (columns: Int, rows: Int)?
    private var workingDirectory: String?
    private var pendingWorkingDirectoryInput = Data()
    private let pendingOutput = PendingTerminalOutputQueue()
    private let persistence: TerminalSessionPersistence
    private let shell: String
    /// Thread-specific spawn directory. Used when no persisted state restores a
    /// tracked working directory; nil keeps the default (~/Desktop when present).
    private let initialWorkingDirectory: String?

    init(
        persistence: TerminalSessionPersistence = TerminalSessionPersistence(),
        shell: String? = nil,
        initialWorkingDirectory: String? = nil
    ) {
        self.persistence = persistence
        self.shell = shell ?? Self.userShell
        self.initialWorkingDirectory = initialWorkingDirectory
    }

    func start() {
        guard !isRunning else { return }
        generation += 1
        let currentGeneration = generation
        isBracketedPasteEnabled = false
        do {
            if let state = try persistence.load(shell: shell) {
                lastSize = (state.columns, state.rows)
                workingDirectory = state.workingDirectory ?? initialWorkingDirectory
                buffer.resize(columns: state.columns, rows: state.rows)
                buffer.restore(snapshot: state.snapshot, cursorPosition: state.cursorPosition)
            } else {
                lastSize = (80, 24)
                workingDirectory = initialWorkingDirectory
                buffer.reset()
                buffer.resize(columns: 80, rows: 24)
                if !persistence.hasShownWelcome() {
                    buffer.ingest(TerminalWelcomeBanner.text)
                    try? persistence.markWelcomeShown()
                }
            }
            isBracketedPasteEnabled = buffer.isBracketedPasteEnabled
            publishSnapshot()
        } catch {
            reportPersistenceError("load", error: error)
            buffer.reset()
            lastSize = (80, 24)
            workingDirectory = initialWorkingDirectory
            buffer.resize(columns: 80, rows: 24)
            isBracketedPasteEnabled = buffer.isBracketedPasteEnabled
            publishSnapshot()
        }
        pendingOutput.reset(bracketedPasteEnabled: buffer.isBracketedPasteEnabled)

        do {
            let launchSize = lastSize ?? (80, 24)
            let pendingOutput = pendingOutput
            let launched = try PTYProcess.launch(
                shell: shell,
                columns: launchSize.0,
                rows: launchSize.1,
                workingDirectory: workingDirectory ?? PTYProcess.defaultWorkingDirectory,
                outputCapacity: { pendingOutput.availableCapacity },
                onOutput: { [weak self] data in
                    if pendingOutput.append(data) {
                        Task { @MainActor [weak self] in
                            guard self?.generation == currentGeneration else { return }
                            self?.requestFlush()
                        }
                    }
                },
                onExit: { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard self?.generation == currentGeneration else { return }
                        self?.flushPendingOutput()
                        self?.didExit(status: status)
                    }
                },
                onInputError: { [weak self] deliveryToken, error in
                    Task { @MainActor [weak self] in
                        guard self?.generation == currentGeneration else { return }
                        self?.didReceiveInputError(deliveryToken: deliveryToken, error: error)
                    }
                },
                onInputDelivered: { [weak self] deliveryToken in
                    Task { @MainActor [weak self] in
                        guard self?.generation == currentGeneration else { return }
                        self?.didDeliverQueuedInput(deliveryToken: deliveryToken)
                    }
                }
            )
            try lifecycle.start()
            process = launched
            launched.resumeOutputReading()
            isRunning = true
            statusText = "LIVE · \(URL(fileURLWithPath: shell).lastPathComponent)"
        } catch {
            statusText = "ERROR"
            appendSystemMessage("Unable to start shell: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func submit(_ line: String) -> Bool {
        writeInput(Data((line + "\n").utf8)) != nil
    }

    func submitAgentCommand(_ line: String) -> TerminalAgentInputSubmission? {
        let deliveryToken = UUID()
        guard let delivery = writeInput(
            Data((line + "\n").utf8),
            deliveryToken: deliveryToken
        ) else {
            return nil
        }
        return TerminalAgentInputSubmission(delivery: delivery, deliveryToken: deliveryToken)
    }

    func interrupt() {
        sendRawInput(Data([0x03]))
    }

    func sendRawInput(_ data: Data) {
        _ = writeInput(data)
    }

    private func writeInput(
        _ data: Data,
        deliveryToken: UUID? = nil
    ) -> TerminalInputDelivery? {
        do {
            try lifecycle.validateInput(data)
            guard let process else {
                statusText = "INPUT ERROR"
                appendSystemMessage("Terminal process is unavailable.")
                return nil
            }
            let delivery = try process.write(data, deliveryToken: deliveryToken)
            updateWorkingDirectory(from: data)
            return delivery
        } catch {
            statusText = "INPUT ERROR"
            appendSystemMessage(error.localizedDescription)
            return nil
        }
    }

    func sendPaste(_ data: Data) {
        guard !data.isEmpty else { return }
        do {
            let encoded = try TerminalKeyEncoder.encodePaste(
                data,
                bracketedPasteEnabled: isBracketedPasteEnabled
            )
            sendRawInput(encoded)
        } catch {
            statusText = "INPUT ERROR"
            appendSystemMessage(error.localizedDescription)
        }
    }

    func resize(columns: Int, rows: Int) {
        guard isRunning else { return }
        if lastSize?.columns == columns, lastSize?.rows == rows { return }
        do {
            try lifecycle.validateResize(columns: columns, rows: rows)
            try process?.resize(columns: columns, rows: rows)
            buffer.resize(columns: columns, rows: rows)
            lastSize = (columns, rows)
        } catch {
            statusText = "RESIZE ERROR"
        }
    }

    func clear() {
        buffer.clear()
        do {
            try persistence.clear()
        } catch {
            reportPersistenceError("clear", error: error)
        }
        publishSnapshot()
    }

    func stop() {
        guard isRunning || process != nil else { return }
        process?.stopAndDrain()
        flushPendingOutput()
        saveSession()
        generation += 1
        process = nil
        lastSize = nil
        if lifecycle.state == .running {
            try? lifecycle.stop()
        }
        isRunning = false
        isBracketedPasteEnabled = false
        statusText = "STOPPED"
        onInputDeliveryUpdate?(.sessionEnded)
    }

    // Coalesces bursty PTY output to ~60Hz: flushes immediately when at least a
    // frame has elapsed since the last flush, otherwise schedules a single deferred
    // flush so an idle stream still drains promptly (within one frame). stop()/exit
    // call flushPendingOutput() directly for a synchronous, lossless final drain.
    private func requestFlush() {
        guard pendingFlush == nil else { return }
        let now = ContinuousClock.now
        if let last = lastFlushInstant, last.duration(to: now) < Self.minimumFlushInterval {
            let delay = Self.minimumFlushInterval - last.duration(to: now)
            let currentGeneration = generation
            pendingFlush = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                self.pendingFlush = nil
                guard self.generation == currentGeneration else { return }
                self.flushPendingOutput()
            }
        } else {
            flushPendingOutput()
        }
    }

    private func flushPendingOutput() {
        pendingFlush?.cancel()
        pendingFlush = nil
        lastFlushInstant = ContinuousClock.now
        let batch = pendingOutput.takeAll()
        process?.resumeOutputReading()
        guard !batch.chunks.isEmpty else {
            isBracketedPasteEnabled = batch.isBracketedPasteEnabled
            return
        }
        if batch.hasDiscontinuity {
            buffer.recoverFromInputDiscontinuity()
        }
        for chunk in batch.chunks {
            buffer.ingest(chunk)
        }
        isBracketedPasteEnabled = batch.isBracketedPasteEnabled
        publishSnapshot()
        onOutputFlush?()
    }

    /// True while a foreground command other than the interactive shell owns the
    /// PTY. The agent workspace uses this (checked when output flushes) to detect
    /// that an agent run has finished — the foreground process group returns to
    /// the shell once the launched command exits. Read-only probe.
    func isForegroundCommandRunning() -> Bool {
        guard let process else { return false }
        let foreground = process.foregroundProcessGroup()
        guard foreground > 0 else { return false }
        return foreground != process.shellProcessGroup
    }

    private func didExit(status: Int32) {
        lifecycle.didExit(status: status)
        process = nil
        isRunning = false
        statusText = status == 0 ? "EXITED" : "EXIT \(status)"
        appendSystemMessage("Shell exited with status \(status).")
        saveSession()
        onInputDeliveryUpdate?(.sessionEnded)
    }

    private func didReceiveInputError(
        deliveryToken: UUID?,
        error: TerminalSessionError
    ) {
        guard isRunning else { return }
        statusText = "INPUT ERROR"
        appendSystemMessage(error.localizedDescription)
        if let deliveryToken {
            onInputDeliveryUpdate?(.failed(deliveryToken, error))
        }
    }

    private func didDeliverQueuedInput(deliveryToken: UUID) {
        onInputDeliveryUpdate?(.delivered(deliveryToken))
    }

    private func appendSystemMessage(_ message: String) {
        if buffer.snapshot.lines.last?.cells.isEmpty == false {
            buffer.ingest("\n")
        }
        buffer.ingest("[miku] \(message)")
        publishSnapshot()
    }

    private func updateWorkingDirectory(from data: Data) {
        for byte in data {
            if byte == 0x0D || byte == 0x0A {
                updateWorkingDirectory(fromCompletedInput: pendingWorkingDirectoryInput)
                pendingWorkingDirectoryInput.removeAll(keepingCapacity: true)
                continue
            }
            if byte == 0x03 || byte == 0x1B {
                pendingWorkingDirectoryInput.removeAll(keepingCapacity: true)
                continue
            }
            guard byte >= 0x20, byte != 0x7F else { continue }
            pendingWorkingDirectoryInput.append(byte)
            if pendingWorkingDirectoryInput.count > Self.maximumTrackedInputBytes {
                pendingWorkingDirectoryInput.removeAll(keepingCapacity: true)
            }
        }
    }

    private func updateWorkingDirectory(fromCompletedInput input: Data) {
        guard let commandLine = String(data: input, encoding: .utf8) else { return }
        let rawLine = commandLine.split(separator: ";", maxSplits: 1).first ?? Substring(commandLine)
        let command = rawLine.trimmingCharacters(in: .whitespaces)
        guard command == "cd" || command.hasPrefix("cd ") else { return }
        let argument = command.dropFirst(2).trimmingCharacters(in: .whitespaces)
        guard argument != "-" else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let base = workingDirectory
            ?? PTYProcess.defaultWorkingDirectory
            ?? home
        let target = argument.isEmpty ? home : String(argument)
        let url = target.hasPrefix("/")
            ? URL(fileURLWithPath: target)
            : URL(fileURLWithPath: base).appendingPathComponent(target)
        let standardized = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: standardized.path,
            isDirectory: &isDirectory
        ), isDirectory.boolValue else { return }
        workingDirectory = standardized.path
    }

    private func publishSnapshot() {
        snapshot = buffer.snapshot
        cursorPosition = buffer.cursorPosition
    }

    private func saveSession() {
        guard let size = lastSize else { return }
        do {
            try persistence.save(PersistedTerminalSession(
                shell: shell,
                columns: size.columns,
                rows: size.rows,
                snapshot: buffer.persistenceSnapshot,
                cursorPosition: buffer.persistenceCursorPosition,
                workingDirectory: workingDirectory
            ))
        } catch {
            reportPersistenceError("save", error: error)
        }
    }

    private func reportPersistenceError(_ operation: String, error: Error) {
        let message = "[miku] Terminal session \(operation) failed: \(error)\n"
        FileHandle.standardError.write(Data(message.utf8))
    }

    private static var userShell: String {
        let configured = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        if configured.hasPrefix("/"),
           FileManager.default.isExecutableFile(atPath: configured) {
            return configured
        }
        return "/bin/zsh"
    }

    private static let maximumTrackedInputBytes = 4 * 1024
}

enum TerminalInputDeliveryUpdate: Equatable {
    case delivered(UUID)
    case failed(UUID, TerminalSessionError)
    case sessionEnded
}

struct TerminalAgentInputSubmission: Equatable {
    let delivery: TerminalInputDelivery
    let deliveryToken: UUID
}

struct PendingTerminalOutputBatch: Sendable {
    let chunks: [Data]
    let hasDiscontinuity: Bool
    let isBracketedPasteEnabled: Bool
}

final class PendingTerminalOutputQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [Data] = []
    private var byteCount = 0
    private var hasDiscontinuity = false
    private var droppedSinceLastRetained = false
    private var protocolState = TerminalProtocolState()

    init(maximumByteCount: Int = 1024 * 1024) {
        self.maximumByteCount = max(1, maximumByteCount)
    }

    private let maximumByteCount: Int

    var availableCapacity: Int {
        lock.lock()
        defer { lock.unlock() }
        return maximumByteCount - byteCount
    }

    func reset(bracketedPasteEnabled: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        chunks.removeAll(keepingCapacity: true)
        byteCount = 0
        hasDiscontinuity = false
        droppedSinceLastRetained = false
        protocolState.reset(bracketedPasteEnabled: bracketedPasteEnabled)
    }

    func append(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }

        let wasEmpty = byteCount == 0
        guard data.count <= maximumByteCount - byteCount else {
            // Remember the drop: the retained stream now has a gap. Flag it on the
            // next chunk we actually keep (below), so the parser resets across the
            // discontinuity instead of decoding post-drop bytes as a continuation.
            droppedSinceLastRetained = true
            return false
        }
        if droppedSinceLastRetained {
            hasDiscontinuity = true
            droppedSinceLastRetained = false
        }
        protocolState.consume(data)
        chunks.append(data)
        byteCount += data.count
        return wasEmpty
    }

    func takeAll() -> PendingTerminalOutputBatch {
        lock.lock()
        defer { lock.unlock() }

        let batch = PendingTerminalOutputBatch(
            chunks: chunks,
            hasDiscontinuity: hasDiscontinuity,
            isBracketedPasteEnabled: protocolState.isBracketedPasteEnabled
        )
        chunks.removeAll(keepingCapacity: true)
        byteCount = 0
        hasDiscontinuity = false
        return batch
    }
}

extension TerminalSessionError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .alreadyRunning: "The terminal is already running."
        case .notRunning: "The terminal is not running."
        case .emptyInput: "Empty terminal input is invalid."
        case .invalidPaste: "Terminal paste contains unsupported control characters."
        case .invalidSize: "Terminal dimensions must be positive."
        case .inputQueueFull: "Terminal input queue is full."
        case let .launchFailed(code): "The shell could not launch (\(code))."
        case let .systemCall(name, code): "\(name) failed (errno \(code))."
        }
    }
}
