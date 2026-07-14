import Darwin
import Dispatch
import Foundation

final class PTYProcess: @unchecked Sendable {
    typealias OutputHandler = @Sendable (Data) -> Void
    typealias ExitHandler = @Sendable (Int32) -> Void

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
    private let onOutput: OutputHandler
    private let onExit: ExitHandler
    private let state = PTYProcessState()
    private var readBuffer = [UInt8](repeating: 0, count: 8_192)

    static func launch(
        shell: String,
        columns: Int = 80,
        rows: Int = 24,
        onOutput: @escaping OutputHandler,
        onExit: @escaping ExitHandler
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
        var arguments: [UnsafeMutablePointer<CChar>?] = [
            shellPath,
            loginArgument,
            nil
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = environment["COLORTERM"] ?? "truecolor"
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
            onExit: onExit
        )
    }

    private init(
        processID: pid_t,
        masterFileDescriptor: Int32,
        onOutput: @escaping OutputHandler,
        onExit: @escaping ExitHandler
    ) {
        self.processID = processID
        self.masterFileDescriptor = masterFileDescriptor
        self.onOutput = onOutput
        self.onExit = onExit
        queue.setSpecific(key: queueKey, value: ())
        readSource = DispatchSource.makeReadSource(
            fileDescriptor: masterFileDescriptor,
            queue: queue
        )
        readSource.setEventHandler { [weak self] in
            self?.drainAvailableOutput()
        }
        readSource.setCancelHandler { [masterFileDescriptor] in
            Darwin.close(masterFileDescriptor)
        }
        readSource.resume()
        monitorExit()
    }

    deinit {
        stopAndDrain()
    }

    func write(_ data: Data) throws {
        guard isProcessActive else { throw TerminalSessionError.notRunning }
        guard !data.isEmpty else { throw TerminalSessionError.emptyInput }

        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                throw TerminalSessionError.emptyInput
            }
            var sent = 0
            while sent < rawBuffer.count {
                let count = Darwin.write(
                    masterFileDescriptor,
                    baseAddress.advanced(by: sent),
                    rawBuffer.count - sent
                )
                if count > 0 {
                    sent += count
                } else if count < 0, errno == EINTR {
                    continue
                } else {
                    throw TerminalSessionError.systemCall("write", errno)
                }
            }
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
            readSource.cancel()
        } else {
            queue.sync {
                drainAvailableOutput(whileInactive: true)
                readSource.cancel()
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
            let capacity = readBuffer.count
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
            readSource.cancel()
            if shouldNotify {
                onExit(status)
            }
        }
    }

    private static func exitCode(fromWaitStatus status: Int32) -> Int32 {
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }
}

private final class PTYProcessState: @unchecked Sendable {
    let lock = NSLock()
    var isActive = true
    var hasBeenReaped = false
    var hasSentKillSignal = false
}
