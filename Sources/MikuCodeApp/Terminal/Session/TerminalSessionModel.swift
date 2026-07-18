import Foundation
import SwiftUI

@MainActor
final class TerminalSessionModel: ObservableObject {
    @Published private(set) var snapshot = TerminalSnapshot(lines: [TerminalLine()])
    @Published private(set) var cursorPosition = TerminalCursor.zero
    @Published private(set) var statusText = "STOPPED"
    @Published private(set) var isRunning = false
    @Published private(set) var isBracketedPasteEnabled = false
    @Published private(set) var workingDirectoryPath: String?
    var onInputDeliveryUpdate: ((TerminalInputDeliveryUpdate) -> Void)?

    private var buffer = TerminalBuffer(columns: 80, rows: 24)
    private var lifecycle = TerminalSessionLifecycle()
    private var process: PTYProcess?
    private var generation = 0
    private var lastSize: (columns: Int, rows: Int)?
    private var workingDirectory: String?
    private var pendingWorkingDirectoryInput = Data()
    private let pendingOutput = PendingTerminalOutputQueue()
    private let persistence: TerminalSessionPersistence
    private let shell: String
    private var configuredWorkingDirectory: String?
    private var hasExplicitWorkingDirectorySelection = false

    init(
        persistence: TerminalSessionPersistence = TerminalSessionPersistence(),
        shell: String? = nil,
        workingDirectory: String? = PTYProcess.defaultWorkingDirectory
    ) {
        self.persistence = persistence
        self.shell = shell ?? Self.userShell
        configuredWorkingDirectory = workingDirectory
        var resolvedWorkingDirectory = workingDirectory
        do {
            if let state = try persistence.load(shell: self.shell),
               let persistedDirectory = state.workingDirectory {
                resolvedWorkingDirectory = persistedDirectory
            }
        } catch {
            resolvedWorkingDirectory = workingDirectory
        }
        self.workingDirectory = resolvedWorkingDirectory
        workingDirectoryPath = resolvedWorkingDirectory
    }

    @discardableResult
    func setWorkingDirectory(_ url: URL) -> Bool {
        guard !isRunning else {
            statusText = "DIRECTORY LOCKED"
            appendSystemMessage("Close the active session before changing its directory.")
            return false
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: url.path,
            isDirectory: &isDirectory
        ), isDirectory.boolValue else {
            statusText = "DIRECTORY ERROR"
            appendSystemMessage("The selected path is not a directory.")
            return false
        }
        let standardizedPath = url.standardizedFileURL.path
        configuredWorkingDirectory = standardizedPath
        hasExplicitWorkingDirectorySelection = true
        workingDirectory = standardizedPath
        workingDirectoryPath = standardizedPath
        statusText = "STOPPED"
        return true
    }

    func start() {
        guard !isRunning else { return }
        generation += 1
        let currentGeneration = generation
        isBracketedPasteEnabled = false
        do {
            if let state = try persistence.load(shell: shell) {
                lastSize = (state.columns, state.rows)
                workingDirectory = hasExplicitWorkingDirectorySelection
                    ? configuredWorkingDirectory
                    : state.workingDirectory ?? configuredWorkingDirectory
                workingDirectoryPath = workingDirectory
                buffer.resize(columns: state.columns, rows: state.rows)
                buffer.restore(snapshot: state.snapshot, cursorPosition: state.cursorPosition)
            } else {
                lastSize = (80, 24)
                workingDirectory = configuredWorkingDirectory
                workingDirectoryPath = workingDirectory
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
            workingDirectory = configuredWorkingDirectory
            workingDirectoryPath = workingDirectory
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
            if isBracketedPasteEnabled {
                updateWorkingDirectory(from: data)
            }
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

    private func flushPendingOutput() {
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
        workingDirectoryPath = standardized.path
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
        protocolState.reset(bracketedPasteEnabled: bracketedPasteEnabled)
    }

    func append(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }

        let wasEmpty = byteCount == 0
        guard data.count <= maximumByteCount - byteCount else { return false }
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
