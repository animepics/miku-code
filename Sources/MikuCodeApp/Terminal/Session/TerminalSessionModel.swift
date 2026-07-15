import Foundation
import SwiftUI

@MainActor
final class TerminalSessionModel: ObservableObject {
    @Published private(set) var snapshot = TerminalSnapshot(lines: [TerminalLine()])
    @Published private(set) var cursorPosition = TerminalCursor.zero
    @Published private(set) var statusText = "STOPPED"
    @Published private(set) var isRunning = false
    @Published private(set) var isBracketedPasteEnabled = false

    private var buffer = TerminalBuffer()
    private var lifecycle = TerminalSessionLifecycle()
    private var process: PTYProcess?
    private var generation = 0
    private var lastSize: (columns: Int, rows: Int)?
    private let pendingOutput = PendingTerminalOutputQueue()
    private let persistence: TerminalSessionPersistence
    private let shell: String

    init(
        persistence: TerminalSessionPersistence = TerminalSessionPersistence(),
        shell: String? = nil
    ) {
        self.persistence = persistence
        self.shell = shell ?? Self.userShell
    }

    func start() {
        guard !isRunning else { return }
        generation += 1
        let currentGeneration = generation
        isBracketedPasteEnabled = false
        do {
            if let state = try persistence.load(shell: shell) {
                buffer.restore(snapshot: state.snapshot)
                lastSize = (state.columns, state.rows)
            } else {
                buffer.reset()
                if !persistence.hasShownWelcome() {
                    buffer.ingest(TerminalWelcomeBanner.text)
                    try? persistence.markWelcomeShown()
                }
                lastSize = (80, 24)
            }
            isBracketedPasteEnabled = buffer.isBracketedPasteEnabled
            publishSnapshot()
        } catch {
            reportPersistenceError("load", error: error)
            buffer.reset()
            lastSize = (80, 24)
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
                onOutput: { [weak self] data in
                    if pendingOutput.append(data) {
                        Task { @MainActor [weak self] in
                            guard self?.generation == currentGeneration else { return }
                            self?.flushPendingOutput()
                        }
                    }
                },
                onExit: { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard self?.generation == currentGeneration else { return }
                        self?.flushPendingOutput()
                        self?.didExit(status: status)
                    }
                }
            )
            try lifecycle.start()
            process = launched
            isRunning = true
            statusText = "LIVE · \(URL(fileURLWithPath: shell).lastPathComponent)"
        } catch {
            statusText = "ERROR"
            appendSystemMessage("Unable to start shell: \(error.localizedDescription)")
        }
    }

    func submit(_ line: String) {
        sendRawInput(Data((line + "\n").utf8))
    }

    func interrupt() {
        sendRawInput(Data([0x03]))
    }

    func sendRawInput(_ data: Data) {
        do {
            try lifecycle.validateInput(data)
            try process?.write(data)
        } catch {
            statusText = "INPUT ERROR"
            appendSystemMessage(error.localizedDescription)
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
    }

    private func flushPendingOutput() {
        let batch = pendingOutput.takeAll()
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
    }

    private func didExit(status: Int32) {
        lifecycle.didExit(status: status)
        process = nil
        isRunning = false
        statusText = status == 0 ? "EXITED" : "EXIT \(status)"
        appendSystemMessage("Shell exited with status \(status).")
        saveSession()
    }

    private func appendSystemMessage(_ message: String) {
        if buffer.snapshot.lines.last?.cells.isEmpty == false {
            buffer.ingest("\n")
        }
        buffer.ingest("[miku] \(message)")
        publishSnapshot()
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
                snapshot: buffer.snapshot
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
}

struct PendingTerminalOutputBatch: Sendable {
    let chunks: [Data]
    let hasDiscontinuity: Bool
    let isBracketedPasteEnabled: Bool
}

final class PendingTerminalOutputQueue: @unchecked Sendable {
    private let maximumByteCount: Int

    private let lock = NSLock()
    private var chunks: [Data] = []
    private var byteCount = 0
    private var hasDiscontinuity = false
    private var protocolState = TerminalProtocolState()

    init(maximumByteCount: Int = 1024 * 1024) {
        self.maximumByteCount = max(1, maximumByteCount)
    }

    func reset(bracketedPasteEnabled: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        chunks.removeAll(keepingCapacity: true)
        byteCount = 0
        hasDiscontinuity = false
        protocolState.reset(bracketedPasteEnabled: bracketedPasteEnabled)
    }

    func append(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }

        let wasEmpty = byteCount == 0
        protocolState.consume(data)
        if data.count >= maximumByteCount {
            chunks = [Data(data.suffix(maximumByteCount))]
            byteCount = maximumByteCount
            hasDiscontinuity = hasDiscontinuity || data.count > maximumByteCount || !wasEmpty
            return wasEmpty
        }

        chunks.append(data)
        byteCount += data.count
        let droppedByteCount = byteCount - maximumByteCount
        if droppedByteCount > 0 {
            hasDiscontinuity = true
            dropOldestBytes(droppedByteCount)
        }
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

    private func dropOldestBytes(_ count: Int) {
        guard count > 0 else { return }

        var remainingCount = count
        var droppedChunkCount = 0
        while droppedChunkCount < chunks.count {
            let chunkByteCount = chunks[droppedChunkCount].count
            guard remainingCount >= chunkByteCount else { break }
            remainingCount -= chunkByteCount
            byteCount -= chunkByteCount
            droppedChunkCount += 1
        }

        if droppedChunkCount > 0 {
            chunks.removeFirst(droppedChunkCount)
        }
        if remainingCount > 0 {
            chunks[0] = Data(chunks[0].dropFirst(remainingCount))
            byteCount -= remainingCount
        }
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
