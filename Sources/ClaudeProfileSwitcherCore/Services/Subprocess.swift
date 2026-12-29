import Darwin
import Foundation

/// Runs a short-lived helper process with a hard deadline. Output is drained
/// while the process runs: waiting for the exit first deadlocks as soon as the
/// output is larger than the pipe buffer (64 KB).
enum Subprocess {
    struct Output: Sendable {
        let status: Int32
        /// False when the process was killed by a signal.
        let exitedNormally: Bool
        let timedOut: Bool
        let stdout: Data
        let stderr: Data

        var errorText: String {
            String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Runs on a dispatch thread; waiting would starve Swift's small task pool.
    static func runInBackground(
        _ executable: URL, _ arguments: [String], environment: [String: String]? = nil, directory: URL? = nil,
        standardInput: FileHandle = .nullDevice, timeout: TimeInterval
    ) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(
                    with: Result {
                        try run(
                            executable, arguments, environment: environment, directory: directory,
                            standardInput: standardInput, timeout: timeout)
                    })
            }
        }
    }

    /// Blocks the calling thread, so call it off the main actor.
    static func run(
        _ executable: URL, _ arguments: [String], environment: [String: String]? = nil, directory: URL? = nil,
        standardInput: FileHandle = .nullDevice, timeout: TimeInterval
    ) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        let stdout = Collector()
        let stderr = Collector()
        process.standardInput = standardInput
        process.standardOutput = stdout.pipe
        process.standardError = stderr.pipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            stdout.stop()
            stderr.stop()
            throw error
        }
        let timedOut = exited.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 0.5) == .timedOut {
                // Interactive shells ignore SIGTERM.
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        return Output(
            status: process.terminationStatus,
            exitedNormally: process.terminationReason == .exit,
            timedOut: timedOut,
            stdout: stdout.finish(),
            stderr: stderr.finish())
    }

    private final class Collector: @unchecked Sendable {
        let pipe = Pipe()
        private let lock = NSLock()
        private let ended = DispatchSemaphore(value: 0)
        private var data = Data()

        init() {
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else {
                    handle.readabilityHandler = nil
                    self?.ended.signal()
                    return
                }
                self?.lock.withLock { self?.data.append(chunk) }
            }
        }

        func stop() { pipe.fileHandleForReading.readabilityHandler = nil }

        /// A background child can keep the pipe open after the process itself
        /// is gone, so don't wait for the end of file forever.
        func finish() -> Data {
            _ = ended.wait(timeout: .now() + 0.5)
            stop()
            return lock.withLock { data }
        }
    }
}
