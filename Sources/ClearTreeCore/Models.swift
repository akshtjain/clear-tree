import Foundation

public enum Agent: String, Sendable, Hashable, Codable {
    case claudeCode, cursor, codex, other

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .cursor: "Cursor"
        case .codex: "Codex"
        case .other: "Other"
        }
    }
}

public enum Verdict: String, Sendable, Hashable, Codable, Comparable {
    case safe, review, keep

    private var rank: Int {
        switch self {
        case .safe: 0
        case .review: 1
        case .keep: 2
        }
    }

    public static func < (lhs: Verdict, rhs: Verdict) -> Bool { lhs.rank < rhs.rank }
}

public struct ProcessRef: Sendable, Hashable, Codable {
    public let name: String
    public let pid: Int32

    public init(name: String, pid: Int32) {
        self.name = name
        self.pid = pid
    }
}

public enum Reason: Sendable, Hashable, Codable {
    case uncommittedChanges(count: Int)
    case unpreservedCommits(count: Int)
    case runningProcess(name: String, pid: Int32)
    case locked
    case mainWorktree
    case untrackedFiles(count: Int)
    case preciousIgnoredFiles(count: Int)
    case pushedNotMerged
    case mergeNotConfirmed
    case recentActivity(Date)
    case staleRemote(lastFetch: Date?)
    case noRemote
    case mergedIntoDefault(branch: String)
    case mergedPullRequest
    case onRemoteBranch(String)

    public var isHardBlock: Bool {
        switch self {
        case .runningProcess, .mainWorktree: true
        default: false
        }
    }

    public var text: String {
        switch self {
        case .uncommittedChanges(let n):
            "\(n) changed \(n == 1 ? "file" : "files") not committed"
        case .unpreservedCommits(let n):
            "\(n) \(n == 1 ? "commit exists" : "commits exist") only in this worktree"
        case .runningProcess(let name, let pid):
            "\(name) is still running here (process \(pid))"
        case .locked:
            "This worktree is locked"
        case .mainWorktree:
            "This is the main checkout of the repository"
        case .untrackedFiles(let n):
            "\(n) new \(n == 1 ? "file" : "files") not tracked by git"
        case .preciousIgnoredFiles(let n):
            "\(n) ignored \(n == 1 ? "file looks" : "files look") worth keeping, such as environment files"
        case .pushedNotMerged:
            "The branch is pushed but not merged yet"
        case .mergeNotConfirmed:
            "We could not confirm that the branch was merged"
        case .recentActivity(let date):
            "Files here changed recently, last on \(date.formatted(date: .abbreviated, time: .shortened))"
        case .staleRemote(let lastFetch):
            if let lastFetch {
                "The remote was last fetched on \(lastFetch.formatted(date: .abbreviated, time: .omitted)), so this may be out of date"
            } else {
                "The remote has never been fetched, so this may be out of date"
            }
        case .noRemote:
            "This repository has no remote to compare against"
        case .mergedIntoDefault(let branch):
            "The branch is already merged into \(branch)"
        case .mergedPullRequest:
            "Its pull request was merged"
        case .onRemoteBranch(let name):
            "All commits are on the remote branch \(name)"
        }
    }
}

public struct Repo: Sendable, Hashable, Codable {
    public let url: URL
    public let name: String

    public init(url: URL, name: String? = nil) {
        self.url = url
        self.name = name ?? url.lastPathComponent
    }
}

public struct Worktree: Sendable, Hashable, Codable {
    public let path: URL
    public let repo: Repo
    public let branch: String?
    public let head: String
    public let isMain: Bool
    public let isLocked: Bool
    public let isPrunable: Bool
    public let agent: Agent

    public init(path: URL, repo: Repo, branch: String?, head: String, isMain: Bool,
                isLocked: Bool, isPrunable: Bool, agent: Agent) {
        self.path = path
        self.repo = repo
        self.branch = branch
        self.head = head
        self.isMain = isMain
        self.isLocked = isLocked
        self.isPrunable = isPrunable
        self.agent = agent
    }
}

public struct Assessment: Sendable, Hashable, Codable {
    public let verdict: Verdict
    public let reasons: [Reason]

    public init(verdict: Verdict, reasons: [Reason]) {
        self.verdict = verdict
        self.reasons = reasons
    }
}
