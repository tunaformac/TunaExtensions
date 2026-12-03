import Darwin
import Foundation

struct SubprocessResult: Sendable {
    let exitCode: Int32
    let output: Data
}

final class StoreSubprocess: @unchecked Sendable {
    private let queue = DispatchQueue(label: "PasswordStore.Subprocess")
    private let process = Process()
    private let input: Data?
    private let inputPipe: Pipe?
    private let outputPipe: Pipe?
    private let timeout: Duration
    private var inputOffset = 0
    private var output = Data()
    private var reader: DispatchSourceRead?
    private var writer: DispatchSourceWrite?
    private var continuation: CheckedContinuation<SubprocessResult, any Error>?
    private var interruption: (any Error)?
    private var deadline: DispatchWorkItem?

    init(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        input: Data?,
        captureOutput: Bool,
        timeout: Duration
    ) {
        self.input = input
        inputPipe = input?.isEmpty == false ? Pipe() : nil
        outputPipe = captureOutput ? Pipe() : nil
        self.timeout = timeout
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        process.standardOutput = outputPipe ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    func run() async throws -> SubprocessResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { self.start(continuation) }
            }
        } onCancel: {
            self.queue.async { self.interrupt(CancellationError()) }
        }
    }

    private func start(_ continuation: CheckedContinuation<SubprocessResult, any Error>) {
        self.continuation = continuation
        if let interruption {
            complete(.failure(interruption))
            return
        }

        do {
            try preparePipes()
            process.terminationHandler = { process in
                let exitCode = process.terminationStatus
                self.queue.async { self.processExited(exitCode) }
            }
            try process.run()
        } catch {
            complete(.failure(StoreError.processFailed))
            return
        }

        if let handle = inputPipe?.fileHandleForWriting {
            let source = DispatchSource.makeWriteSource(fileDescriptor: handle.fileDescriptor, queue: queue)
            source.setEventHandler { [weak self] in self?.writeInput() }
            source.setCancelHandler { try? handle.close() }
            writer = source
            source.resume()
        }
        if let handle = outputPipe?.fileHandleForReading {
            let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
            source.setEventHandler { [weak self] in _ = self?.readOutput() }
            source.setCancelHandler { try? handle.close() }
            reader = source
            source.resume()
        }

        let deadline = DispatchWorkItem { [weak self] in self?.interrupt(StoreError.processTimedOut) }
        self.deadline = deadline
        let time = timeout.components
        let seconds = Double(time.seconds) + Double(time.attoseconds) / 1e18
        queue.asyncAfter(deadline: .now() + max(0, seconds), execute: deadline)
    }

    private func preparePipes() throws {
        if let handle = inputPipe?.fileHandleForWriting {
            guard fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1) != -1,
                  fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else {
                throw StoreError.processFailed
            }
        }
        if let handle = outputPipe?.fileHandleForReading {
            guard fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else {
                throw StoreError.processFailed
            }
        }
    }

    private func writeInput() {
        guard writer != nil, let input, let descriptor = inputPipe?.fileHandleForWriting.fileDescriptor else {
            return
        }
        let count = input.withUnsafeBytes { bytes in
            Darwin.write(
                descriptor,
                bytes.baseAddress?.advanced(by: inputOffset),
                min(input.count - inputOffset, 65_536)
            )
        }
        if count > 0 {
            inputOffset += count
            if inputOffset == input.count { closeInput() }
        } else if count < 0 {
            switch errno {
            case EAGAIN, EINTR: break
            case EPIPE: closeInput()
            default: interrupt(StoreError.processFailed)
            }
        }
    }

    private func readOutput() -> Bool {
        guard reader != nil, let descriptor = outputPipe?.fileHandleForReading.fileDescriptor else {
            return false
        }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count > 0 {
            output.append(contentsOf: buffer.prefix(count))
            return true
        }
        if count == 0 {
            closeOutput()
        } else if errno != EAGAIN && errno != EINTR {
            interrupt(StoreError.processFailed)
        }
        return false
    }

    private func interrupt(_ error: any Error) {
        guard interruption == nil else { return }
        interruption = error
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        let target = getpgid(pid) == pid ? -pid : pid
        Darwin.kill(target, SIGKILL)
    }

    private func processExited(_ exitCode: Int32) {
        if interruption == nil {
            for _ in 0..<16 {
                if !readOutput() { break }
            }
        }
        if let interruption {
            complete(.failure(interruption))
        } else {
            complete(.success(SubprocessResult(exitCode: exitCode, output: output)))
        }
    }

    private func closeInput() {
        writer?.cancel()
        writer = nil
    }

    private func closeOutput() {
        reader?.cancel()
        reader = nil
    }

    private func complete(_ result: Result<SubprocessResult, any Error>) {
        deadline?.cancel()
        process.terminationHandler = nil
        closeInput()
        closeOutput()
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(with: result)
    }
}
