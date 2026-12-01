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
}

private final class ProcessBox: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var _timedOut = false

    var timedOut: Bool {
        lock.lock(); defer { lock.unlock() }
        return _timedOut
    }

    func terminateForTimeout() {
        lock.lock()
        _timedOut = true
        lock.unlock()
        if process.isRunning { process.terminate() }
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
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        env["PATH"] = (dirs + extraSearchDirs.filter { !dirs.contains($0) }).joined(separator: ":")
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        let exited: AsyncStream<Void> = AsyncStream { continuation in
            process.terminationHandler = { _ in
                continuation.yield()
                continuation.finish()
            }
        }

        do {
            try process.run()
        } catch {
            throw ShellError.executableNotFound(executable)
        }

        // Read both pipes concurrently so a full pipe buffer can never block the child.
        let outTask = Task.detached { outPipe.fileHandleForReading.readDataToEndOfFile() }
        let errTask = Task.detached { errPipe.fileHandleForReading.readDataToEndOfFile() }
        let timer = Task {
            try await Task.sleep(for: timeout)
            box.terminateForTimeout()
        }

        for await _ in exited { break }
        timer.cancel()
        let outData = await outTask.value
        let errData = await errTask.value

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
