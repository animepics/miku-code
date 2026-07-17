import Darwin
import Dispatch
import Foundation

final class PTYProcess: @unchecked Sendable {
    typealias OutputCapacityHandler = @Sendable () -> Int
    typealias OutputHandler = @Sendable (Data) -> Void
    typealias ExitHandler = @Sendable (Int32) -> Void
    typealias InputErrorHandler = @Sendable (TerminalSessionError) -> Void
    typealias WriteOperation = @Sendable (Int32, UnsafeRawBufferPointer) -> PTYWriteResult

    static let outboundCapacity = 1_048_576
    static let defaultWorkingDirectory: String? = {
        let desktop = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
        return FileManager.default.fileExists(atPath: desktop.path) ? desktop.path : nil
    }()

    private static let forceStopQueue = DispatchQueue(
        label: "io.mikucode.terminal.pty.force-stop",
        qos: .userInitiated
    )

    private let processID: pid_t
    private let masterFileDescriptor: Int32
    private let queue = DispatchQueue(
        label: "io.mikucode.terminal.pty",
        qos: .userInitiated
    )
    private let queueKey = DispatchSpecificKey<Void>()
    private let readSource: any DispatchSourceRead
    private let writeSource: any DispatchSourceWrite
    private let onOutput: OutputHandler
    private let outputCapacity: OutputCapacityHandler
    private let onExit: ExitHandler
    private let onInputError: InputErrorHandler
    private let inputChannel: PTYInputChannel
    private let state = PTYProcessState()
    private var readBuffer = [UInt8](repeating: 0, count: 8_192)
    private var pendingInput = PTYOutboundBuffer(capacity: PTYProcess.outboundCapacity)
    private var writeSourceResumed = false
    private var writeSourceCancelled = false
    private var readSourceResumed = true

    static func launch(
        shell: String,
        columns: Int = 80,
        rows: Int = 24,
        workingDirectory: String? = defaultWorkingDirectory,
        outputCapacity: @escaping OutputCapacityHandler = { .max },
        onOutput: @escaping OutputHandler,
        onExit: @escaping ExitHandler,
        onInputError: @escaping InputErrorHandler = { _ in },
        writeOperation: WriteOperation? = nil
    ) throws -> PTYProcess {
        guard let shellPath = strdup(shell),
              let loginArgument = strdup("-l")
        else {
            throw TerminalSessionError.launchFailed(ENOMEM)
        }
        defer {
            free(shellPath)
            free(loginArgument)
        }
        let workingDirectoryPath = workingDirectory.flatMap { strdup($0) }
        defer {
            if let workingDirectoryPath {
                free(workingDirectoryPath)
            }
        }
        var arguments: [UnsafeMutablePointer<CChar>?] = [
            shellPath,
            loginArgument,
            nil
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = environment["COLORTERM"] ?? "truecolor"
        environment["TERM_PROGRAM"] = "MikuCode"
        var environmentPointers = environment
            .map { strdup("\($0.key)=\($0.value)") }
        guard !environmentPointers.contains(where: { $0 == nil }) else {
            for pointer in environmentPointers where pointer != nil {
                free(pointer)
            }
            throw TerminalSessionError.launchFailed(ENOMEM)
        }
        environmentPointers.append(nil)
        defer {
            for pointer in environmentPointers where pointer != nil {
                free(pointer)
            }
        }

        var master: Int32 = -1
        var size = winsize(
            ws_row: UInt16(clamping: rows),
            ws_col: UInt16(clamping: columns),
            ws_xpixel: 0,
            ws_ypixel: 0
        )
        let pid = forkpty(&master, nil, nil, &size)
        guard pid >= 0 else {
            throw TerminalSessionError.systemCall("forkpty", errno)
        }

        if pid == 0 {
            if let workingDirectoryPath {
                _ = chdir(workingDirectoryPath)
            }
            execve(shellPath, &arguments, &environmentPointers)
            _exit(127)
        }

        let flags = fcntl(master, F_GETFL)
        if flags >= 0 {
            _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
        }
        return PTYProcess(
            processID: pid,
            masterFileDescriptor: master,
            onOutput: onOutput,
            outputCapacity: outputCapacity,
            onExit: onExit,
            onInputError: onInputError,
            writeOperation: writeOperation ?? Self.systemWrite
        )
    }

    private init(
        processID: pid_t,
        masterFileDescriptor: Int32,
        onOutput: @escaping OutputHandler,
        outputCapacity: @escaping OutputCapacityHandler,
        onExit: @escaping ExitHandler,
        onInputError: @escaping InputErrorHandler,
        writeOperation: @escaping WriteOperation
    ) {
        self.processID = processID
        self.masterFileDescriptor = masterFileDescriptor
        self.onOutput = onOutput
        self.outputCapacity = outputCapacity
        self.onExit = onExit
        self.onInputError = onInputError
        inputChannel = PTYInputChannel(
            ownedFileDescriptor: masterFileDescriptor,
            writeOperation: writeOperation
        )
        queue.setSpecific(key: queueKey, value: ())
        readSource = DispatchSource.makeReadSource(
            fileDescriptor: masterFileDescriptor,
            queue: queue
        )
        writeSource = DispatchSource.makeWriteSource(
            fileDescriptor: masterFileDescriptor,
            queue: queue
        )
        readSource.setEventHandler { [weak self] in
            self?.drainAvailableOutput()
        }
        readSource.setCancelHandler { [masterFileDescriptor] in
            Darwin.close(masterFileDescriptor)
        }
        writeSource.setEventHandler { [weak self] in
            self?.drainPendingInputFromWriteSource()
        }
        readSource.resume()
        monitorExit()
    }

    deinit {
        stopAndDrain()
    }

    func write(_ data: Data) throws {
        guard !data.isEmpty else { throw TerminalSessionError.emptyInput }

        try syncOnQueue {
            guard isProcessActive else { throw TerminalSessionError.notRunning }
            try pendingInput.enqueue(data)
            try drainPendingInput()
        }
    }

    func resize(columns: Int, rows: Int) throws {
        guard isProcessActive else { throw TerminalSessionError.notRunning }
        guard columns > 0, rows > 0 else { throw TerminalSessionError.invalidSize }
        var size = winsize(
            ws_row: UInt16(clamping: rows),
            ws_col: UInt16(clamping: columns),
            ws_xpixel: 0,
            ws_ypixel: 0
        )
        guard ioctl(masterFileDescriptor, TIOCSWINSZ, &size) == 0 else {
            throw TerminalSessionError.systemCall("ioctl(TIOCSWINSZ)", errno)
        }
        _ = kill(processID, SIGWINCH)
    }

    func stop() {
        stopAndDrain()
    }

    func resumeOutputReading() {
        syncOnQueue {
            guard !readSourceResumed else { return }
            readSource.resume()
            readSourceResumed = true
        }
    }

    func stopAndDrain() {
        state.lock.lock()
        let shouldStop = state.isActive
        state.isActive = false
        state.lock.unlock()
        guard shouldStop else { return }

        scheduleForceStop()
        _ = kill(processID, SIGHUP)
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            drainAvailableOutput(whileInactive: true)
            cancelSourcesAndPendingInput()
        } else {
            queue.sync {
                drainAvailableOutput(whileInactive: true)
                cancelSourcesAndPendingInput()
            }
        }
    }

    private func scheduleForceStop() {
        Self.forceStopQueue.asyncAfter(
            deadline: .now() + .milliseconds(500)
        ) { [state, processID] in
            state.lock.lock()
            guard !state.hasBeenReaped, !state.hasSentKillSignal else {
                state.lock.unlock()
                return
            }
            state.hasSentKillSignal = true
            _ = kill(processID, SIGKILL)
            state.lock.unlock()
        }
    }

    private var isProcessActive: Bool {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.isActive
    }

    private func drainAvailableOutput() {
        drainAvailableOutput(whileInactive: false)
    }

    private func drainAvailableOutput(whileInactive: Bool) {
        while whileInactive || isProcessActive {
            let capacity = min(readBuffer.count, max(0, outputCapacity()))
            guard capacity > 0 else {
                suspendReadSource()
                return
            }
            let count = Darwin.read(masterFileDescriptor, &readBuffer, capacity)
            if count > 0 {
                onOutput(Data(readBuffer[0 ..< count]))
            } else if count == 0 {
                return
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                return
            } else if errno == EIO {
                return
            } else {
                return
            }
        }
    }

    private func monitorExit() {
        DispatchQueue.global(qos: .utility).async { [weak self, processID, state] in
            var status: Int32 = 0
            var result: pid_t = -1
            repeat {
                result = waitpid(processID, &status, 0)
            } while result < 0 && errno == EINTR
            guard result == processID else { return }
            state.lock.lock()
            state.hasBeenReaped = true
            state.lock.unlock()
            self?.finish(status: Self.exitCode(fromWaitStatus: status))
        }
    }

    private func finish(status: Int32) {
        queue.async { [weak self] in
            guard let self else { return }
            drainAvailableOutput()
            state.lock.lock()
            let shouldNotify = state.isActive
            state.isActive = false
            state.lock.unlock()
            cancelSourcesAndPendingInput()
            if shouldNotify {
                onExit(status)
            }
        }
    }

    private func syncOnQueue(_ work: () throws -> Void) rethrows {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            try work()
        } else {
            try queue.sync(execute: work)
        }
    }

    private func drainPendingInputFromWriteSource() {
        do {
            try drainPendingInput()
        } catch let error as TerminalSessionError {
            onInputError(error)
        } catch {
            onInputError(.systemCall("write", EIO))
        }
    }

    private func drainPendingInput() throws {
        guard isProcessActive else {
            pendingInput.removeAll()
            return
        }
        do {
            let result = try pendingInput.drain { [inputChannel] data in
                data.withUnsafeBytes { rawBuffer in
                    inputChannel.write(rawBuffer)
                }
            }
            if result == .wouldBlock {
                resumeWriteSource()
            } else {
                suspendWriteSource()
            }
        } catch let error as TerminalSessionError {
            pendingInput.removeAll()
            suspendWriteSource()
            throw error
        } catch {
            pendingInput.removeAll()
            suspendWriteSource()
            throw TerminalSessionError.systemCall("write", EIO)
        }
    }

    private func resumeWriteSource() {
        guard !writeSourceCancelled, !writeSourceResumed else { return }
        writeSource.resume()
        writeSourceResumed = true
    }

    private func suspendWriteSource() {
        guard writeSourceResumed else { return }
        writeSource.suspend()
        writeSourceResumed = false
    }

    private func cancelSourcesAndPendingInput() {
        pendingInput.removeAll()
        guard !writeSourceCancelled else { return }
        if !writeSourceResumed {
            writeSource.resume()
            writeSourceResumed = true
        }
        writeSource.cancel()
        writeSourceCancelled = true
        if readSourceResumed {
            readSource.cancel()
        } else {
            readSource.resume()
            readSourceResumed = true
            readSource.cancel()
        }
    }

    private func suspendReadSource() {
        guard readSourceResumed else { return }
        readSource.suspend()
        readSourceResumed = false
    }

    private static let systemWrite: WriteOperation = { fileDescriptor, buffer in
        let count = Darwin.write(fileDescriptor, buffer.baseAddress, buffer.count)
        if count > 0 { return .written(count) }
        if count == 0 { return .failed(EIO) }
        if errno == EINTR { return .interrupted }
        if errno == EAGAIN || errno == EWOULDBLOCK { return .wouldBlock }
        return .failed(errno)
    }

    private static func exitCode(fromWaitStatus status: Int32) -> Int32 {
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }
}

struct PTYInputChannel: Sendable {
    private let ownedFileDescriptor: Int32
    private let writeOperation: PTYProcess.WriteOperation

    init(
        ownedFileDescriptor: Int32,
        writeOperation: @escaping PTYProcess.WriteOperation
    ) {
        self.ownedFileDescriptor = ownedFileDescriptor
        self.writeOperation = writeOperation
    }

    func write(_ buffer: UnsafeRawBufferPointer) -> PTYWriteResult {
        writeOperation(ownedFileDescriptor, buffer)
    }
}

enum PTYWriteResult: Equatable, Sendable {
    case written(Int)
    case interrupted
    case wouldBlock
    case failed(Int32)
}

struct PTYOutboundBuffer: Sendable {
    private struct Chunk: Sendable {
        var data: Data
        var offset: Int
    }

    let capacity: Int
    private(set) var byteCount = 0
    private var chunks: [Chunk] = []

    init(capacity: Int) {
        self.capacity = capacity
    }

    mutating func enqueue(_ data: Data) throws {
        guard data.count <= capacity - byteCount else {
            throw TerminalSessionError.inputQueueFull
        }
        chunks.append(Chunk(data: data, offset: 0))
        byteCount += data.count
    }

    mutating func drain(using write: (Data) -> PTYWriteResult) throws -> PTYWriteResult {
        while !chunks.isEmpty {
            let chunk = chunks[0]
            let remaining = Data(chunk.data.dropFirst(chunk.offset))
            switch write(remaining) {
            case let .written(count):
                guard count > 0, count <= remaining.count else {
                    throw TerminalSessionError.systemCall("write", EIO)
                }
                byteCount -= count
                if count == remaining.count {
                    chunks.removeFirst()
                } else {
                    chunks[0].offset += count
                }
            case .interrupted:
                continue
            case .wouldBlock:
                return .wouldBlock
            case let .failed(code):
                throw TerminalSessionError.systemCall("write", code)
            }
        }
        return .written(0)
    }

    mutating func removeAll() {
        chunks.removeAll(keepingCapacity: true)
        byteCount = 0
    }
}

private final class PTYProcessState: @unchecked Sendable {
    let lock = NSLock()
    var isActive = true
    var hasBeenReaped = false
    var hasSentKillSignal = false
}
