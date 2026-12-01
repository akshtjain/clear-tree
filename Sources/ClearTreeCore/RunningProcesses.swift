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

    /// nil when lsof cannot be run or times out. Exit status 1 with output is normal
    /// (some processes cannot be read) and still counts as available.
    public static func cwdsIfAvailable(lsofPath: String = "/usr/sbin/lsof") async -> [ProcessCwd]? {
        let uid = String(getuid())
        guard let r = try? await Shell.run(
            lsofPath, ["-a", "-d", "cwd", "-F", "pcn", "-u", uid], timeout: .seconds(20))
        else { return nil }
        return parse(lsofOutput: r.stdout)
    }

    /// Processes that have `file` open (used for cache lock files).
    public static func holders(ofFile file: URL) async -> [ProcessCwd] {
        guard let r = try? await Shell.run(
            "lsof", ["-F", "pcn", "--", file.path], timeout: .seconds(20))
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
                    result.append(ProcessCwd(pid: pid, name: name, path: URL(fileURLWithPath: value)))
                }
            default:
                break
            }
        }
        return result
    }

    /// A process whose cwd is `path` or inside it, compared by resolved path components.
    public static func holder(of path: URL, in cwds: [ProcessCwd]) -> ProcessCwd? {
        let base = path.resolvingSymlinksInPath().pathComponents
        return cwds.first { cwd in
            let c = cwd.path.resolvingSymlinksInPath().pathComponents
            return c.count >= base.count && Array(c.prefix(base.count)) == base
        }
    }
}
