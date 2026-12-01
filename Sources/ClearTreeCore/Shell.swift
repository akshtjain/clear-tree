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

/// True for the first caller only.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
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
    /// Where version managers and installers put tools for one user.
    private static let homeSearchDirs = [".local/bin", ".cargo/bin", ".bun/bin", ".volta/bin"]

    /// An app opened from Finder gets a short PATH, so add the usual tool folders
    /// and the PATH the person's login shell sets up, in that order, without repeats.
    static func searchDirectories(path: String, home: URL, loginPath: [String]) -> [String] {
        let candidates = path.split(separator: ":").map(String.init)
            + extraSearchDirs
            + homeSearchDirs.map { home.appendingPathComponent($0).path }
            + loginPath
        var seen = Set<String>()
        return candidates.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The login shell's PATH, read once per process. Empty when it can't be read.
    private static let loginPathTask = Task<[String], Never> {
        await loginShellPath(shell: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh", timeout: 3) ?? []
    }

    private static func searchDirectories(loginPath: [String]) -> [String] {
        searchDirectories(path: ProcessInfo.processInfo.environment["PATH"] ?? "",
                          home: FileManager.default.homeDirectoryForCurrentUser,
                          loginPath: loginPath)
    }

    /// Finds `executable` without starting a login shell when it can: absolute paths and
    /// tools on the usual folders resolve at once, and only a tool found nowhere else
    /// waits for the login shell's PATH (read once per process).
    static func locate(_ executable: String) async -> String? {
        if let found = resolve(executable, in: searchDirectories(loginPath: [])) { return found }
        if executable.contains("/") { return nil }
        return resolve(executable, in: searchDirectories(loginPath: await loginPathTask.value))
    }

    /// Runs `<shell> -l -c 'printf %s "$PATH"'` and returns its folders, or nil on any
    /// failure or after `timeout` seconds. Only the last line counts, since startup
    /// files can print their own text first. Output is read once the shell exits, not
    /// at end of file: a program the startup files leave running may hold the pipe open.
    static func loginShellPath(shell: String, timeout: TimeInterval) async -> [String]? {
        guard FileManager.default.isExecutableFile(atPath: shell) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-c", "printf %s \"$PATH\""]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let once = OnceFlag()
        let exited: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            process.terminationHandler = { _ in if once.claim() { cont.resume(returning: true) } }
            do { try process.run() } catch {
                if once.claim() { cont.resume(returning: false) }
                return
            }
            // A dedicated thread, not a GCD or Swift concurrency timer: those pools can
            // be busy with blocking pipe reads, which would let the deadline slip.
            Thread {
                Thread.sleep(forTimeInterval: timeout)
                if once.claim() { cont.resume(returning: false) }
            }.start()
        }
        guard exited else {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }

        let fd = out.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buffer, buffer.count)
            guard n > 0 else { break }
            data.append(buffer, count: n)
        }
        let text = String(decoding: data, as: UTF8.self)
        guard let last = text.split(separator: "\n").last else { return nil }
        let dirs = last.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        return dirs.isEmpty ? nil : dirs
    }

    /// Reads a pipe to its end on a dedicated thread.
    static func readToEnd(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { (cont: CheckedContinuation<Data, Never>) in
            Thread { cont.resume(returning: handle.readDataToEndOfFile()) }.start()
        }
    }

    static func resolve(_ executable: String, in dirs: [String]) -> String? {
        let fm = FileManager.default
        if executable.contains("/") {
            return fm.isExecutableFile(atPath: executable) ? executable : nil
        }
        for dir in dirs {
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
        guard let path = await locate(executable) else {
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
        // The child gets the usual folders plus the folder its own tool came from.
        let toolDir = (path as NSString).deletingLastPathComponent
        env["PATH"] = ([toolDir] + searchDirectories(loginPath: [])).joined(separator: ":")
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        // Read both pipes concurrently so a full pipe buffer can never block the child.
        // Each blocking read gets its own thread: on Swift's shared pool, a few running
        // commands could occupy every worker and stall timers and other work.
        let outTask = Task { await readToEnd(outPipe.fileHandleForReading) }
        let errTask = Task { await readToEnd(errPipe.fileHandleForReading) }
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
