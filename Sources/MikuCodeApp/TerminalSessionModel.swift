import Foundation
import SwiftUI

@MainActor
final class TerminalSessionModel: ObservableObject {
    @Published private(set) var snapshot = TerminalSnapshot(lines: [TerminalLine()])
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
        let chunks = pendingOutput.takeAll()
        guard !chunks.isEmpty else { return }
        for chunk in chunks {
            buffer.ingest(chunk)
        }
        isBracketedPasteEnabled = buffer.isBracketedPasteEnabled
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

private final class PendingTerminalOutputQueue: @unchecked Sendable {
    private static let maximumByteCount = 1024 * 1024

    private let lock = NSLock()
    private var chunks: [Data] = []
    private var byteCount = 0

    func append(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }

        let wasEmpty = byteCount == 0
        if data.count >= Self.maximumByteCount {
            chunks = [Data(data.suffix(Self.maximumByteCount))]
            byteCount = Self.maximumByteCount
            return wasEmpty
        }

        chunks.append(data)
        byteCount += data.count
        dropOldestBytes(byteCount - Self.maximumByteCount)
        return wasEmpty
    }

    func takeAll() -> [Data] {
        lock.lock()
        defer { lock.unlock() }

        let pending = chunks
        chunks.removeAll(keepingCapacity: true)
        byteCount = 0
        return pending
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
        case let .launchFailed(code): "The shell could not launch (\(code))."
        case let .systemCall(name, code): "\(name) failed (errno \(code))."
        }
    }
}
