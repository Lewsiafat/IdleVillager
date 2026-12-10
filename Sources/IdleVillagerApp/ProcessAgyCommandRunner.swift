import Foundation
import IdleVillagerCore

/// App-layer `AgyCommandRunner` that executes `agy usage --json` via `Foundation.Process`.
///
/// Resolves `agy` from `PATH` and common installation directories, enforces a timeout,
/// drains stdout/stderr concurrently to avoid pipe deadlocks, and never logs raw output.
struct ProcessAgyCommandRunner: AgyCommandRunner {
    private let explicitExecutablePath: String?
    private let environment: [String: String]
    private let homeDirectory: String

    init(
        executablePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.explicitExecutablePath = executablePath
        self.environment = environment
        self.homeDirectory = homeDirectory
    }

    func runUsageJSON(timeout: TimeInterval) async -> AgyCommandOutcome {
        let resolvedPath: String?
        if let explicitExecutablePath {
            resolvedPath = FileManager.default.isExecutableFile(atPath: explicitExecutablePath)
                ? explicitExecutablePath
                : nil
        } else {
            resolvedPath = AgyExecutableLocator.resolve(
                environment: environment,
                homeDirectory: homeDirectory,
                isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
            )
        }

        guard let executablePath = resolvedPath else {
            return .executableNotFound
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ["usage", "--json"]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let box = ProcessBox(process: process)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let coordinator = RunCoordinator(continuation: continuation)
                let ioQueue = DispatchQueue.global(qos: .utility)
                let readGroup = DispatchGroup()
                let outputBox = OutputBox()

                process.terminationHandler = { terminatedProcess in
                    let exitCode = terminatedProcess.terminationStatus
                    readGroup.notify(queue: ioQueue) {
                        let (stdoutData, stderrData) = outputBox.snapshot()
                        coordinator.finish(
                            with: .exited(
                                exitCode: exitCode,
                                stdout: stdoutData,
                                stderr: stderrData
                            )
                        )
                    }
                }

                do {
                    try process.run()
                } catch {
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    coordinator.finish(with: .launchFailed)
                    return
                }

                let timer = DispatchSource.makeTimerSource(queue: ioQueue)
                timer.schedule(deadline: .now() + max(1, timeout))
                timer.setEventHandler {
                    if coordinator.finish(with: .timedOut) {
                        box.terminateIfRunning()
                    }
                }
                coordinator.attachTimer(timer)
                timer.resume()

                readGroup.enter()
                ioQueue.async {
                    let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    outputBox.setStdout(data)
                    readGroup.leave()
                }

                readGroup.enter()
                ioQueue.async {
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    outputBox.setStderr(data)
                    readGroup.leave()
                }
            }
        } onCancel: {
            box.terminateIfRunning()
        }
    }
}

extension AgyUsageProvider {
    /// Creates a production `AgyUsageProvider` backed by `ProcessAgyCommandRunner`.
    static func live(timeout: TimeInterval = AgyUsageProvider.defaultTimeout) -> AgyUsageProvider {
        AgyUsageProvider(runner: ProcessAgyCommandRunner(), timeout: timeout)
    }
}

// MARK: - Concurrency Helpers

private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process

    init(process: Process) {
        self.process = process
    }

    func terminateIfRunning() {
        lock.lock()
        let isRunning = process.isRunning
        if isRunning {
            process.terminate()
        }
        lock.unlock()
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()

    func setStdout(_ data: Data) {
        lock.lock()
        stdout = data
        lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock()
        stderr = data
        lock.unlock()
    }

    func snapshot() -> (Data, Data) {
        lock.lock()
        defer { lock.unlock() }
        return (stdout, stderr)
    }
}

private final class RunCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AgyCommandOutcome, Never>?
    private var timer: DispatchSourceTimer?

    init(continuation: CheckedContinuation<AgyCommandOutcome, Never>) {
        self.continuation = continuation
    }

    func attachTimer(_ timer: DispatchSourceTimer) {
        lock.lock()
        if continuation == nil {
            lock.unlock()
            timer.cancel()
            return
        }
        self.timer = timer
        lock.unlock()
    }

    @discardableResult
    func finish(with outcome: AgyCommandOutcome) -> Bool {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeTimer = timer
        timer = nil
        lock.unlock()

        activeTimer?.cancel()
        guard let cont else { return false }
        cont.resume(returning: outcome)
        return true
    }
}
