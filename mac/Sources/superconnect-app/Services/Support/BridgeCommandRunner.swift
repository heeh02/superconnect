import Darwin
import Foundation

struct BridgeCommandResult {
    let output: String
    let exitCode: Int32?
    let timedOut: Bool
    let launchError: String?
    let elapsed: TimeInterval

    var succeeded: Bool {
        !timedOut && launchError == nil && exitCode == 0
    }
}

protocol BridgeCommandRunning: AnyObject {
    func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        outputLimit: Int
    ) -> BridgeCommandResult

    func runAsync(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        outputLimit: Int
    ) async -> BridgeCommandResult
}

/// Serializes commands for one bridge binary and bounds both execution time and retained output.
/// The pipe is always drained to prevent a verbose child from blocking before it exits.
final class BridgeCommandRunner: BridgeCommandRunning, @unchecked Sendable {
    private let owner: DispatchQueue
    private let drainQueue: DispatchQueue
    private let terminationGrace: TimeInterval
    private let environment: [String: String]

    init(
        label: String,
        terminationGrace: TimeInterval = 0.5,
        environment: [String: String] = [:]
    ) {
        owner = DispatchQueue(label: "superconnect.bridge.\(label)")
        drainQueue = DispatchQueue(
            label: "superconnect.bridge.\(label).output",
            qos: .utility,
            attributes: .concurrent
        )
        self.terminationGrace = terminationGrace
        self.environment = environment
    }

    func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        outputLimit: Int
    ) -> BridgeCommandResult {
        owner.sync {
            execute(executable: executable, arguments: arguments, timeout: timeout, outputLimit: outputLimit)
        }
    }

    func runAsync(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        outputLimit: Int
    ) async -> BridgeCommandResult {
        await withCheckedContinuation { continuation in
            owner.async {
                continuation.resume(returning: self.execute(
                    executable: executable,
                    arguments: arguments,
                    timeout: timeout,
                    outputLimit: outputLimit
                ))
            }
        }
    }

    private func execute(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        outputLimit: Int
    ) -> BridgeCommandResult {
        let started = ProcessInfo.processInfo.systemUptime
        let process = Process()
        let pipe = Pipe()
        let processDone = DispatchSemaphore(value: 0)
        let drainDone = DispatchSemaphore(value: 0)
        let output = BoundedOutput(limit: max(0, outputLimit))

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, override in override }
        process.standardOutput = pipe
        process.standardError = pipe
        process.terminationHandler = { _ in processDone.signal() }

        drainQueue.async {
            defer { drainDone.signal() }
            let reader = pipe.fileHandleForReading
            while true {
                do {
                    guard let chunk = try reader.read(upToCount: 8_192), !chunk.isEmpty else { return }
                    output.append(chunk)
                } catch {
                    return
                }
            }
        }

        do {
            try process.run()
        } catch {
            try? pipe.fileHandleForReading.close()
            _ = drainDone.wait(timeout: .now() + 0.2)
            return BridgeCommandResult(
                output: output.string,
                exitCode: nil,
                timedOut: false,
                launchError: String(describing: error),
                elapsed: ProcessInfo.processInfo.systemUptime - started
            )
        }

        let deadline = DispatchTime.now() + max(0, timeout)
        let timedOut = processDone.wait(timeout: deadline) == .timedOut
        if timedOut {
            if process.isRunning { process.terminate() }
            if processDone.wait(timeout: .now() + terminationGrace) == .timedOut {
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
                _ = processDone.wait(timeout: .now() + 0.1)
            }
        }

        if drainDone.wait(timeout: .now() + 0.2) == .timedOut {
            try? pipe.fileHandleForReading.close()
            _ = drainDone.wait(timeout: .now() + 0.1)
        }

        return BridgeCommandResult(
            output: output.string,
            exitCode: process.isRunning ? nil : process.terminationStatus,
            timedOut: timedOut,
            launchError: nil,
            elapsed: ProcessInfo.processInfo.systemUptime - started
        )
    }
}

private final class BoundedOutput {
    private let limit: Int
    private let lock = NSLock()
    private var data = Data()

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard data.count < limit else { return }
        data.append(chunk.prefix(limit - data.count))
    }

    var string: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
