import Foundation

public struct WorktreeRecord: Sendable, Hashable {
    public let path: URL
    public let head: String
    public let branch: String?
    public let isBare: Bool
    public let isDetached: Bool
    public let isLocked: Bool
    public let isPrunable: Bool

    public init(path: URL, head: String, branch: String?, isBare: Bool, isDetached: Bool, isLocked: Bool, isPrunable: Bool) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isBare = isBare
        self.isDetached = isDetached
        self.isLocked = isLocked
        self.isPrunable = isPrunable
    }
}

public struct StatusCounts: Sendable, Hashable {
    public var changed: [String]
    public var untracked: [String]
    public var ignored: [String]

    public init(changed: [String] = [], untracked: [String] = [], ignored: [String] = []) {
        self.changed = changed
        self.untracked = untracked
        self.ignored = ignored
    }
}

public struct GitError: Error, CustomStringConvertible {
    public let command: String
    public let status: Int32
    public let stderr: String
    public var description: String { "git \(command) failed (\(status)): \(stderr)" }
}

public struct Git: Sendable {
    /// How long removing, pruning and fetching may take: a big worktree on a slow
    /// disk, or a fetch over a poor connection, can take many minutes.
    public static let longTimeout: Duration = .seconds(30 * 60)

    public let repo: URL
    public let gitPath: String
    /// The limit for the slow commands above.
    public let slowCommandTimeout: Duration

    public init(repo: URL, gitPath: String = "git", slowCommandTimeout: Duration = Git.longTimeout) {
        self.repo = repo
        self.gitPath = gitPath
        self.slowCommandTimeout = slowCommandTimeout
    }

    private func run(_ args: [String], at dir: URL? = nil, timeout: Duration = .seconds(60)) async throws -> ShellResult {
        try await Shell.run(gitPath, ["-C", (dir ?? repo).path] + args, timeout: timeout)
    }

    private func runChecked(_ args: [String], at dir: URL? = nil, timeout: Duration = .seconds(60)) async throws -> String {
        let r = try await run(args, at: dir, timeout: timeout)
        guard r.status == 0 else {
            throw GitError(command: args.joined(separator: " "), status: r.status, stderr: r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return r.stdout
    }

    /// Success output, or nil on any failure (for best-effort queries).
    private func runOrNil(_ args: [String], at dir: URL? = nil) async -> String? {
        guard let r = try? await run(args, at: dir), r.status == 0 else { return nil }
        return r.stdout
    }

    // MARK: Queries

    public func worktreeList() async throws -> [WorktreeRecord] {
        let out = try await runChecked(["worktree", "list", "--porcelain", "-z"])
        var records: [WorktreeRecord] = []
        var path: String?
        var head = "", branch: String?
        var bare = false, detached = false, locked = false, prunable = false

        func flush() {
            if let p = path {
                records.append(WorktreeRecord(
                    path: URL(fileURLWithPath: p), head: head, branch: branch,
                    isBare: bare, isDetached: detached, isLocked: locked, isPrunable: prunable))
            }
            path = nil; head = ""; branch = nil
            bare = false; detached = false; locked = false; prunable = false
        }

        for field in out.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) {
            if field.isEmpty { flush(); continue }
            if field.hasPrefix("worktree ") {
                flush()
                path = String(field.dropFirst("worktree ".count))
            } else if field.hasPrefix("HEAD ") {
                head = String(field.dropFirst("HEAD ".count))
            } else if field.hasPrefix("branch ") {
                let ref = String(field.dropFirst("branch ".count))
                branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
            } else if field == "bare" {
                bare = true
            } else if field == "detached" {
                detached = true
            } else if field == "locked" || field.hasPrefix("locked ") {
                locked = true
            } else if field == "prunable" || field.hasPrefix("prunable ") {
                prunable = true
            }
        }
        flush()
        return records
    }

    public func status(at dir: URL) async throws -> StatusCounts {
        let out = try await runChecked(
            ["status", "--porcelain=v1", "-z", "--ignore-submodules=none", "--ignored=matching", "--untracked-files=all"], at: dir)
        var counts = StatusCounts()
        let fields = out.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var i = 0
        while i < fields.count {
            let entry = fields[i]
            i += 1
            guard entry.count > 3 else { continue }
            let code = entry.prefix(2)
            let file = String(entry.dropFirst(3))
            // Renames and copies carry the original path as a following field.
            if code.contains("R") || code.contains("C") { i += 1 }
            switch code {
            case "??": counts.untracked.append(file)
            case "!!": counts.ignored.append(file)
            default: counts.changed.append(file)
            }
        }
        return counts
    }

    /// Paths of submodules checked out in `dir` (any `submodule status` entry not marked "-").
    public func populatedSubmodules(at dir: URL) async throws -> [String] {
        let out = try await runChecked(["submodule", "status", "--recursive"], at: dir)
        return out.split(separator: "\n").compactMap { line in
            guard let first = line.first, first != "-" else { return nil }
            // "<flag><sha> <path> (<describe>)"; the path itself may contain spaces.
            let rest = line.dropFirst().split(separator: " ", maxSplits: 1).dropFirst().first ?? ""
            let path = rest.hasSuffix(")") ? (rest.range(of: " (", options: .backwards).map { rest[..<$0.lowerBound] } ?? rest) : rest
            return String(path)
        }
    }

    public func defaultBranch() async -> String? {
        if let out = await runOrNil(["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"]) {
            let ref = out.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = "refs/remotes/"
            if ref.hasPrefix(prefix) { return String(ref.dropFirst(prefix.count)) }
        }
        for candidate in ["refs/remotes/origin/main", "refs/remotes/origin/master"] {
            if await runOrNil(["rev-parse", "--verify", "--quiet", candidate]) != nil {
                return String(candidate.dropFirst("refs/remotes/".count))
            }
        }
        for candidate in ["main", "master"] {
            if await runOrNil(["rev-parse", "--verify", "--quiet", "refs/heads/\(candidate)"]) != nil {
                return candidate
            }
        }
        return nil
    }

    public func isAncestor(_ a: String, of b: String) async -> Bool {
        guard let r = try? await run(["merge-base", "--is-ancestor", a, b]) else { return false }
        return r.status == 0
    }

    public func remoteBranchesContaining(_ sha: String) async -> [String] {
        guard let out = await runOrNil(["branch", "-r", "--contains", sha]) else { return [] }
        return out.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains(" -> ") }
    }

    public func remotes() async -> [String] {
        guard let out = await runOrNil(["remote"]) else { return [] }
        return out.split(separator: "\n").map(String.init)
    }

    public func lastCommitDate(at dir: URL) async -> Date? {
        guard let out = await runOrNil(["log", "-1", "--format=%ct"], at: dir),
              let secs = TimeInterval(out.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        return Date(timeIntervalSince1970: secs)
    }

    public func lastFetchDate() async -> Date? {
        guard let out = await runOrNil(["rev-parse", "--path-format=absolute", "--git-common-dir"]) else { return nil }
        let common = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.mtime(URL(fileURLWithPath: common).appendingPathComponent("FETCH_HEAD"))
    }

    public func reflogDate(worktreeGitDir: URL) -> Date? {
        Self.mtime(worktreeGitDir.appendingPathComponent("logs/HEAD"))
    }

    private static func mtime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // MARK: Mutations

    public func fetch() async throws {
        _ = try await runChecked(["fetch", "--all", "--prune"], timeout: slowCommandTimeout)
    }

    public func removeWorktree(_ path: URL, force: Bool) async throws {
        var args = ["worktree", "remove"]
        if force { args.append("--force") }
        args.append(path.path)
        _ = try await runChecked(args, timeout: slowCommandTimeout)
    }

    public func unlockWorktree(_ path: URL) async throws {
        _ = try await runChecked(["worktree", "unlock", path.path])
    }

    public func lockWorktree(_ path: URL) async throws {
        _ = try await runChecked(["worktree", "lock", path.path])
    }

    public func prune() async throws {
        _ = try await runChecked(["worktree", "prune"], timeout: slowCommandTimeout)
    }

    public func deleteBranch(_ name: String) async throws {
        _ = try await runChecked(["branch", "-d", name])
    }
}
