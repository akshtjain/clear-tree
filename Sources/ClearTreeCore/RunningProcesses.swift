import Foundation

public struct ProcessCwd: Sendable, Hashable, Codable {
    public let pid: Int32
    public let name: String
    public let path: URL

    public init(pid: Int32, name: String, path: URL) {
        self.pid = pid
        self.name = name
        self.path = path
    }
}

public enum RunningProcesses {
    /// Current directories of processes owned by the current user only; other users'
    /// processes are not visible. Empty when lsof is unavailable: safety checks should
    /// use `cwdsIfAvailable()` so "could not look" is not read as "nothing is running".
    public static func cwds() async -> [ProcessCwd] {
        await cwdsIfAvailable() ?? []
    }

    /// nil when lsof cannot be run, times out, or lists no process at all (a logged-in
    /// user always has some, so an empty list means lsof did not really look). Exit
    /// status 1 with output is normal (some processes cannot be read) and still counts.
    public static func cwdsIfAvailable(lsofPath: String = "/usr/sbin/lsof") async -> [ProcessCwd]? {
        let uid = String(getuid())
        guard let r = try? await Shell.run(
            // -b: report names from the kernel without stat-ing them, so lsof (running as
            // Clear Tree) never reaches into other apps' private folders. -w: no warnings.
            lsofPath, ["-b", "-w", "-a", "-d", "cwd", "-F", "pcn", "-u", uid], timeout: .seconds(20))
        else { return nil }
        let cwds = parse(lsofOutput: r.stdout)
        return cwds.isEmpty ? nil : cwds
    }

    /// Processes that have `file` open (used for cache lock files).
    public static func holders(ofFile file: URL) async -> [ProcessCwd] {
        guard let r = try? await Shell.run(
            "/usr/sbin/lsof", ["-F", "pcn", "--", file.path], timeout: .seconds(20))
        else { return [] }
        return parse(lsofOutput: r.stdout)
    }

    public static func parse(lsofOutput: String) -> [ProcessCwd] {
        var result: [ProcessCwd] = []
        var pid: Int32?
        var name = ""
        for line in lsofOutput.split(separator: "\n", omittingEmptySubsequences: true) {
            let value = String(line.dropFirst())
            switch line.first {
            case "p":
                pid = Int32(value)
                name = ""
            case "c":
                name = value
            case "n":
                if let pid, value.hasPrefix("/") {
                    // isDirectory given up front: without it Foundation stats the path to
                    // find out, which can reach into other apps' private folders.
                    result.append(ProcessCwd(pid: pid, name: name,
                                             path: URL(fileURLWithPath: value, isDirectory: true)))
                }
            default:
                break
            }
        }
        return result
    }

    /// A process whose cwd is `path` or inside it, compared by path components ignoring
    /// case (the default macOS volume is case-insensitive, so this errs toward blocking).
    ///
    /// Only `path` (a worktree Clear Tree already reads) is resolved on disk. Process
    /// folders are compared as text: many sit inside other apps' private containers
    /// (Music, Photos), and touching those makes macOS ask for access on our behalf.
    public static func holder(of path: URL, in cwds: [ProcessCwd]) -> ProcessCwd? {
        let base = lexicalComponents(path.resolvingSymlinksInPath().path)
        return cwds.first { cwd in
            let c = lexicalComponents(cwd.path.path)
            return c.count >= base.count && Array(c.prefix(base.count)) == base
        }
    }

    /// Lower-cased components with macOS's `/private` alias for var, tmp and etc removed,
    /// worked out from the text alone.
    static func lexicalComponents(_ path: String) -> [String] {
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map { $0.lowercased() }
        if parts.count >= 2, parts[0] == "private", ["var", "tmp", "etc"].contains(parts[1]) {
            parts.removeFirst()
        }
        return parts
    }
}
