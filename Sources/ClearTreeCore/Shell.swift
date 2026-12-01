import Foundation

public struct ShellResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String

    public init(status: Int32, stdout: String, stderr: String) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum ShellError: Error, Equatable {
    case executableNotFound(String)
    case timedOut(String)

    /// Plain copy for people, instead of Foundation's error strings.
    public var userMessage: String {
        switch self {
        case .executableNotFound(let name): "Clear Tree couldn't find \(name)."
        case .timedOut: "This took too long, so Clear Tree stopped waiting. Nothing else was changed."
        }
    }
}

private final class ProcessBox: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var _timedOut = false

    var timedOut: Bool {
        lock.lock(); defer { lock.unlock() }
        return _timedOut
    }

    /// Marks a timeout only if the process is still running, so a command that
    /// exits just as the timer fires is never reported as timed out.
    func terminateForTimeout() {
        lock.lock()
        if process.isRunning {
            _timedOut = true
            process.terminate()
        }
        lock.unlock()
    }

    func terminate() {
        lock.lock(); defer { lock.unlock() }
        if process.isRunning { process.terminate() }
    }

    func kill() {
        lock.lock(); defer { lock.unlock() }
        if process.isRunning { Foundation.kill(process.processIdentifier, SIGKILL) }
    }
}

public enum Shell {
    private static let extraSearchDirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]

    static func resolve(_ executable: String) -> String? {
        let fm = FileManager.default
        if executable.contains("/") {
            return fm.isExecutableFile(atPath: executable) ? executable : nil
        }
        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        for dir in pathDirs + extraSearchDirs {
            let candidate = (dir as NSString).appendingPathComponent(executable)
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    public static func run(
        _ executable: String,
        _ args: [String],
        in cwd: URL? = nil,
        timeout: Duration = .seconds(60)
    ) async throws -> ShellResult {
        guard let path = resolve(executable) else {
            throw ShellError.executableNotFound(executable)
        }
        let box = ProcessBox()
        let process = box.process
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        env["PATH"] = (dirs + extraSearchDirs.filter { !dirs.contains($0) }).joined(separator: ":")
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        // Read both pipes concurrently so a full pipe buffer can never block the child.
        let outTask = Task.detached { outPipe.fileHandleForReading.readDataToEndOfFile() }
        let errTask = Task.detached { errPipe.fileHandleForReading.readDataToEndOfFile() }
        let timer = Task {
            try await Task.sleep(for: timeout)
            box.terminateForTimeout()
            try await Task.sleep(for: .seconds(2))
            box.kill()
        }

        // The exit signal comes from the termination handler (not an AsyncStream,
        // which would return early on cancellation); terminationStatus is only read after it.
        let launchFailed: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                process.terminationHandler = { _ in cont.resume(returning: false) }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    cont.resume(returning: true)
                }
            }
        } onCancel: {
            box.terminate()
        }
        timer.cancel()
        if launchFailed {
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            _ = await outTask.value; _ = await errTask.value
            throw ShellError.executableNotFound(executable)
        }
        let outData = await outTask.value
        let errData = await errTask.value
        if Task.isCancelled { throw CancellationError() }

        if box.timedOut {
            throw ShellError.timedOut("\(executable) \(args.joined(separator: " "))")
        }
        return ShellResult(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }
}
