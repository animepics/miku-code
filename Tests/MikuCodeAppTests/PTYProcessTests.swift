import Darwin
import Foundation
import XCTest
@testable import MikuCodeApp

final class PTYProcessTests: XCTestCase {
    func testInputChannelWritesOnlyToItsOwnedPTYDescriptor() {
        let recorder = PTYDescriptorRecorder()
        let channel = PTYInputChannel(
            ownedFileDescriptor: 73,
            writeOperation: { fileDescriptor, buffer in
                recorder.record(fileDescriptor: fileDescriptor, bytes: Array(buffer))
                return .written(buffer.count)
            }
        )
        let input = Data("printf local-only".utf8)

        let result = input.withUnsafeBytes { channel.write($0) }

        XCTAssertEqual(result, .written(input.count))
        XCTAssertEqual(recorder.fileDescriptors, [73])
        XCTAssertEqual(recorder.bytes, Array(input))
        XCTAssertFalse(recorder.fileDescriptors.contains(74))
    }

    func testOutboundBufferPreservesLargeFramedPasteAcrossPartialWriteAndWouldBlock() throws {
        let payload = Data(repeating: 0x41, count: 256 * 1024)
        var framedPaste = Data([0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E])
        framedPaste.append(payload)
        framedPaste.append(contentsOf: [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E])
        var buffer = PTYOutboundBuffer(capacity: framedPaste.count)
        try buffer.enqueue(framedPaste)
        var transmitted = Data()
        var writeCount = 0

        let firstDrain = try buffer.drain { data in
            writeCount += 1
            if writeCount == 1 {
                transmitted.append(data.prefix(17))
                return .written(17)
            }
            return .wouldBlock
        }
        XCTAssertEqual(firstDrain, .wouldBlock)
        XCTAssertEqual(buffer.byteCount, framedPaste.count - 17)

        let secondDrain = try buffer.drain { data in
            transmitted.append(data)
            return .written(data.count)
        }
        XCTAssertEqual(secondDrain, .written(0))
        XCTAssertEqual(transmitted, framedPaste)
        XCTAssertEqual(buffer.byteCount, 0)
    }

    func testOutboundBufferRejectsOverCapacityBeforeAnyTransmission() throws {
        var buffer = PTYOutboundBuffer(capacity: 4)
        try buffer.enqueue(Data("abcd".utf8))

        XCTAssertThrowsError(try buffer.enqueue(Data("e".utf8))) { error in
            XCTAssertEqual(error as? TerminalSessionError, .inputQueueFull)
        }
        XCTAssertEqual(buffer.byteCount, 4)
    }

    func testImmediateWriteFailureIsReportedToCaller() throws {
        let reportedError = LockedValue<TerminalSessionError>()
        let process = try PTYProcess.launch(
            shell: "/bin/sh",
            onOutput: { _ in },
            onExit: { _ in },
            onInputError: { _, error in reportedError.set(error) },
            writeOperation: { _, _ in .failed(EIO) }
        )
        defer { process.stop() }

        XCTAssertThrowsError(try process.write(Data("echo lost\\n".utf8))) { error in
            XCTAssertEqual(error as? TerminalSessionError, .systemCall("write", EIO))
        }
        XCTAssertNil(reportedError.value)
    }

    func testStoppedProcessBetweenQueueAndDrainRejectsInput() throws {
        let stopper = PTYProcessStopper()
        let process = try PTYProcess.launch(
            shell: "/bin/sh",
            onOutput: { _ in },
            onExit: { _ in },
            beforeInputDrain: { stopper.stop() }
        )
        stopper.install(process)

        XCTAssertThrowsError(try process.write(Data("echo stale\\n".utf8))) { error in
            XCTAssertEqual(error as? TerminalSessionError, .notRunning)
        }
    }

    func testDeferredWriteFailureReportsInputErrorAfterQueueing() throws {
        let inputFailure = expectation(description: "deferred PTY input failure")
        let observedError = LockedValue<TerminalSessionError>()
        let writeAttempts = PTYWriteAttemptCounter()
        let process = try PTYProcess.launch(
            shell: "/bin/sh",
            onOutput: { _ in },
            onExit: { _ in },
            onInputError: { _, error in
                observedError.set(error)
                inputFailure.fulfill()
            },
            writeOperation: { _, _ in
                writeAttempts.next() == 1 ? .wouldBlock : .failed(EIO)
            }
        )
        defer { process.stop() }

        XCTAssertEqual(try process.write(Data("echo queued\\n".utf8)), .queued)
        wait(for: [inputFailure], timeout: 5)
        XCTAssertEqual(observedError.value, .systemCall("write", EIO))
    }

    func testSynchronousFailureAfterQueuedAgentInputReportsQueuedToken() throws {
        let inputFailure = expectation(description: "queued agent token receives synchronous failure")
        let observedToken = LockedValue<UUID>()
        let writeAttempts = PTYWriteAttemptCounter()
        let process = try PTYProcess.launch(
            shell: "/bin/sh",
            onOutput: { _ in },
            onExit: { _ in },
            onInputError: { deliveryToken, _ in
                if let deliveryToken {
                    observedToken.set(deliveryToken)
                    inputFailure.fulfill()
                }
            },
            writeOperation: { _, _ in
                writeAttempts.next() == 1 ? .wouldBlock : .failed(EIO)
            }
        )
        defer { process.stop() }
        let agentToken = UUID()

        XCTAssertEqual(
            try process.write(Data("echo queued\\n".utf8), deliveryToken: agentToken),
            .queued
        )
        XCTAssertThrowsError(try process.write(Data("echo raw\\n".utf8))) { error in
            XCTAssertEqual(error as? TerminalSessionError, .systemCall("write", EIO))
        }
        wait(for: [inputFailure], timeout: 5)

        XCTAssertEqual(observedToken.value, agentToken)
    }

    func testLargeFramedPasteArrivesInOrderThroughPTYBackpressure() throws {
        let payload = Data(repeating: 0x41, count: 64 * 1024)
        var framedPaste = Data([0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E])
        framedPaste.append(payload)
        framedPaste.append(contentsOf: [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E])
        let ready = expectation(description: "PTY reader ready")
        let received = expectation(description: "complete framed paste")
        let exited = expectation(description: "PTY exit")
        let readyCapture = PTYCapture(token: "__MIKU_READER_READY__", expectation: ready)
        let capture = DataPTYCapture(expected: framedPaste, expectation: received)
        let process = try PTYProcess.launch(
            shell: "/bin/zsh",
            onOutput: { data in
                readyCapture.append(data)
                capture.append(data)
            },
            onExit: { _ in exited.fulfill() }
        )
        let command = "stty -echo -icanon min 1 time 0; "
            + "printf '__MIKU_READER_READY__\\n'; "
            + "dd if=/dev/tty bs=1 count=\(framedPaste.count) 2>/dev/null; exit\n"

        try process.write(Data(command.utf8))
        wait(for: [ready], timeout: 5)
        try process.write(framedPaste)
        wait(for: [received, exited], timeout: 60)
        XCTAssertEqual(capture.matchCount, 1)
    }

    func testOutputBackpressurePausesAndResumesWithoutDroppingBytes() throws {
        let outputCapacity = LockedValue<Int>()
        outputCapacity.set(0)
        let marker = "__MIKU_LOSSLESS_OUTPUT__"
        let received = expectation(description: "output after resume")
        let output = PTYCapture(token: marker, expectation: received)
        let process = try PTYProcess.launch(
            shell: "/bin/sh",
            outputCapacity: { outputCapacity.value ?? 0 },
            onOutput: { data in
                output.append(data)
            },
            onExit: { _ in }
        )
        try process.write(Data("printf '\(marker)'; exit\n".utf8))
        usleep(100_000)
        XCTAssertFalse(output.text.contains(marker))

        outputCapacity.set(4_096)
        process.resumeOutputReading()
        wait(for: [received], timeout: 5)
        XCTAssertTrue(output.text.contains(marker))
    }

    func testShellRoundTripResizeAndExitStatus() throws {
        let outputReceived = expectation(description: "PTY output")
        let processExited = expectation(description: "PTY exit")
        let capture = PTYCapture(token: "__MIKU_PTY_OK__", expectation: outputReceived)
        let exitStatus = LockedValue<Int32>()

        let process = try PTYProcess.launch(
            shell: "/bin/zsh",
            columns: 40,
            rows: 12,
            onOutput: { data in capture.append(data) },
            onExit: { status in
                exitStatus.set(status)
                processExited.fulfill()
            }
        )

        XCTAssertNoThrow(try process.resize(columns: 100, rows: 30))
        try process.write(Data("printf '__MIKU_PTY_OK__\\n'; exit 7\n".utf8))
        wait(for: [outputReceived, processExited], timeout: 5)

        XCTAssertTrue(capture.text.contains("__MIKU_PTY_OK__"))
        XCTAssertEqual(exitStatus.value, 7)
        XCTAssertThrowsError(try process.write(Data("echo late\n".utf8))) {
            XCTAssertEqual($0 as? TerminalSessionError, .notRunning)
        }
    }

    func testStopRejectsFurtherInput() throws {
        let process = try PTYProcess.launch(
            shell: "/bin/zsh",
            onOutput: { _ in },
            onExit: { _ in }
        )

        process.stop()

        XCTAssertThrowsError(try process.write(Data("echo late\n".utf8))) {
            XCTAssertEqual($0 as? TerminalSessionError, .notRunning)
        }
        XCTAssertThrowsError(try process.resize(columns: 80, rows: 24)) {
            XCTAssertEqual($0 as? TerminalSessionError, .notRunning)
        }
    }

    func testStopAndDrainDeliversOutputAlreadyQueuedByPTY() throws {
        let firstOutput = expectation(description: "first PTY output")
        let stopped = expectation(description: "PTY stopped and drained")
        let marker = "__MIKU_STOP_DRAINED__"
        let capture = BlockingPTYCapture(firstOutput: firstOutput)
        let process = try PTYProcess.launch(
            shell: "/bin/zsh",
            onOutput: { data in capture.append(data) },
            onExit: { _ in }
        )
        let command = "printf '%20000s\(marker)\\n' ''; while true; do sleep 1; done\n"
        try process.write(Data(command.utf8))
        wait(for: [firstOutput], timeout: 5)
        usleep(100_000)

        DispatchQueue.global(qos: .userInitiated).async {
            process.stopAndDrain()
            stopped.fulfill()
        }
        capture.releaseFirstOutput()
        wait(for: [stopped], timeout: 5)

        XCTAssertTrue(
            capture.text.contains(marker),
            "Expected final queued PTY bytes to be delivered before stop returned"
        )
    }

    func testStopForceKillsChildAfterProcessIsReleased() throws {
        let pidReceived = expectation(description: "child PID")
        let capture = PTYPIDCapture(expectation: pidReceived)
        var process: PTYProcess? = try PTYProcess.launch(
            shell: "/bin/zsh",
            onOutput: { data in capture.append(data) },
            onExit: { _ in }
        )
        let command = "trap '' HUP; printf '\n__MIKU_CHILD_PID__%d\n' $$; "
            + "while true; do sleep 0.1; done\n"
        try process?.write(Data(command.utf8))
        wait(for: [pidReceived], timeout: 5)
        let processID = try XCTUnwrap(capture.processID)
        defer {
            if Darwin.kill(processID, 0) == 0 {
                _ = Darwin.kill(processID, SIGKILL)
            }
        }

        process?.stop()
        process = nil

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while Darwin.kill(processID, 0) == 0, clock.now < deadline {
            usleep(20_000)
        }
        let result = Darwin.kill(processID, 0)
        XCTAssertEqual(result, -1)
        if result == -1 {
            XCTAssertEqual(errno, ESRCH)
        }
    }

    func testStopReturnsAndReapsHUPIgnoringContinuousOutputChild() throws {
        let pidReceived = expectation(description: "continuous-output child PID")
        let stopReturned = expectation(description: "stop returned")
        let capture = PTYPIDCapture(expectation: pidReceived)
        let stopDuration = LockedValue<Duration>()
        let process = try PTYProcess.launch(
            shell: "/bin/zsh",
            onOutput: { data in capture.append(data) },
            onExit: { _ in }
        )
        let command = "trap '' HUP; printf '\n__MIKU_CHILD_PID__%d\n' $$; "
            + "while :; do printf '0123456789abcdef0123456789abcdef'; done\n"
        try process.write(Data(command.utf8))
        wait(for: [pidReceived], timeout: 5)
        let processID = try XCTUnwrap(capture.processID)
        defer {
            if Darwin.kill(processID, 0) == 0 {
                _ = Darwin.kill(processID, SIGKILL)
            }
            _ = Self.waitForProcessToDisappear(processID, timeout: .seconds(2))
        }

        let clock = ContinuousClock()
        let stopStarted = clock.now
        DispatchQueue.global(qos: .userInitiated).async {
            process.stop()
            stopDuration.set(stopStarted.duration(to: clock.now))
            stopReturned.fulfill()
        }
        wait(for: [stopReturned], timeout: 2)

        let duration = try XCTUnwrap(stopDuration.value)
        XCTAssertLessThan(
            duration,
            .seconds(2),
            "stop must remain bounded while the child continuously fills the PTY"
        )
        XCTAssertTrue(
            Self.waitForProcessToDisappear(processID, timeout: .seconds(3)),
            "Expected the HUP-ignoring child to be force-killed and reaped"
        )
    }

    private static func waitForProcessToDisappear(
        _ processID: pid_t,
        timeout: Duration
    ) -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        repeat {
            if Darwin.kill(processID, 0) == -1 {
                return errno == ESRCH
            }
            usleep(20_000)
        } while clock.now < deadline
        return false
    }
}

private final class PTYDescriptorRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedFileDescriptors: [Int32] = []
    private var recordedBytes: [UInt8] = []

    var fileDescriptors: [Int32] {
        lock.withLock { recordedFileDescriptors }
    }

    var bytes: [UInt8] {
        lock.withLock { recordedBytes }
    }

    func record(fileDescriptor: Int32, bytes: [UInt8]) {
        lock.withLock {
            recordedFileDescriptors.append(fileDescriptor)
            recordedBytes.append(contentsOf: bytes)
        }
    }
}

private final class DataPTYCapture: @unchecked Sendable {
    private let lock = NSLock()
    private let expected: Data
    private let expectation: XCTestExpectation
    private var data = Data()
    private var fulfilled = false

    init(expected: Data, expectation: XCTestExpectation) {
        self.expected = expected
        self.expectation = expectation
    }

    var matchCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return data.range(of: expected) == nil ? 0 : 1
    }

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        let shouldFulfill = !fulfilled && data.range(of: expected) != nil
        fulfilled = fulfilled || shouldFulfill
        lock.unlock()
        if shouldFulfill {
            expectation.fulfill()
        }
    }
}

private final class BlockingPTYCapture: @unchecked Sendable {
    private let lock = NSLock()
    private let firstOutput: XCTestExpectation
    private let firstOutputGate = DispatchSemaphore(value: 0)
    private var data = Data()
    private var isFirstOutput = true

    init(firstOutput: XCTestExpectation) {
        self.firstOutput = firstOutput
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        let shouldBlock = isFirstOutput
        isFirstOutput = false
        lock.unlock()
        if shouldBlock {
            firstOutput.fulfill()
            firstOutputGate.wait()
        }
    }

    func releaseFirstOutput() {
        firstOutputGate.signal()
    }
}

private final class PTYCapture: @unchecked Sendable {
    private let lock = NSLock()
    private let token: String
    private let expectation: XCTestExpectation
    private var data = Data()
    private var fulfilled = false

    init(token: String, expectation: XCTestExpectation) {
        self.token = token
        self.expectation = expectation
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        let shouldFulfill = !fulfilled && String(decoding: data, as: UTF8.self).contains(token)
        fulfilled = fulfilled || shouldFulfill
        lock.unlock()
        if shouldFulfill {
            expectation.fulfill()
        }
    }
}

private final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Value?

    var value: Value? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func set(_ value: Value) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }
}

private final class PTYProcessStopper: @unchecked Sendable {
    private let lock = NSLock()
    private var process: PTYProcess?

    func install(_ process: PTYProcess) {
        lock.withLock { self.process = process }
    }

    func stop() {
        let process = lock.withLock { self.process }
        process?.stop()
    }
}

private final class PTYWriteAttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

private final class PTYPIDCapture: @unchecked Sendable {
    private static let marker = "__MIKU_CHILD_PID__"

    private let lock = NSLock()
    private let expectation: XCTestExpectation
    private var data = Data()
    private var fulfilled = false
    private var storedProcessID: pid_t?

    init(expectation: XCTestExpectation) {
        self.expectation = expectation
    }

    var processID: pid_t? {
        lock.lock()
        defer { lock.unlock() }
        return storedProcessID
    }

    func append(_ chunk: Data) {
        lock.lock()
        guard !fulfilled else {
            lock.unlock()
            return
        }
        data.append(chunk)
        var shouldFulfill = false
        if let processID = Self.extractProcessID(from: String(decoding: data, as: UTF8.self)) {
            storedProcessID = processID
            fulfilled = true
            shouldFulfill = true
        }
        lock.unlock()
        if shouldFulfill {
            expectation.fulfill()
        }
    }

    private static func extractProcessID(from text: String) -> pid_t? {
        var searchStart = text.startIndex
        while let range = text.range(
            of: marker,
            range: searchStart ..< text.endIndex
        ) {
            let digits = text[range.upperBound...].prefix { $0.isNumber }
            if let processID = pid_t(digits) {
                return processID
            }
            searchStart = range.upperBound
        }
        return nil
    }
}
