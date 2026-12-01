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
    /// Current directories of all processes owned by the current user.
    public static func cwds() async -> [ProcessCwd] {
        let uid = String(getuid())
        // lsof exits 1 when some processes cannot be read; the output is still valid.
        guard let r = try? await Shell.run(
            "lsof", ["-a", "-d", "cwd", "-F", "pcn", "-u", uid], timeout: .seconds(20))
        else { return [] }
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
