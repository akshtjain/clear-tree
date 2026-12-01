import Foundation

public struct WorktreeReport: Sendable, Hashable, Codable {
    public static let listCap = 200

    public let worktree: Worktree
    public let facts: WorktreeFacts
    public let assessment: Assessment
    public let untracked: [String]
    public let changed: [String]
    public let precious: [String]

    public init(worktree: Worktree, facts: WorktreeFacts, assessment: Assessment,
                untracked: [String], changed: [String], precious: [String]) {
        self.worktree = worktree
        self.facts = facts
        self.assessment = assessment
        self.untracked = Array(untracked.prefix(Self.listCap))
        self.changed = Array(changed.prefix(Self.listCap))
        self.precious = Array(precious.prefix(Self.listCap))
    }
}

public struct ScanReport: Sendable, Hashable, Codable {
    public let reports: [WorktreeReport]
    public let orphans: [Orphan]
    public let repos: [Repo]
    public let gitAvailable: Bool
    public let scannedAt: Date

    public init(reports: [WorktreeReport], orphans: [Orphan], repos: [Repo], gitAvailable: Bool, scannedAt: Date) {
        self.reports = reports
        self.orphans = orphans
        self.repos = repos
        self.gitAvailable = gitAvailable
        self.scannedAt = scannedAt
    }
}

public struct ScanOptions: Sendable {
    public var home: URL
    public var roots: [URL]
    public var useGitHub: Bool
    public var gitPath: String
    public var maxDepth: Int
    public var includeAgentFolders: Bool

    public init(home: URL, roots: [URL], useGitHub: Bool = true, gitPath: String = "git", maxDepth: Int = 4,
                includeAgentFolders: Bool = true) {
        self.includeAgentFolders = includeAgentFolders
        self.home = home
        self.roots = roots
        self.useGitHub = useGitHub
        self.gitPath = gitPath
        self.maxDepth = maxDepth
    }
}

private struct NoPullRequestLookup: PullRequestLookup {
    func mergedHeadSHAs(repo: URL, branch: String) async -> [String]? { nil }
}

public actor Scanner {
    private let options: ScanOptions
    private static let concurrency = 4

    private let clock: @Sendable () -> Date

    public init(options: ScanOptions) {
        self.options = options
        self.clock = { Date() }
    }

    /// Tests use this to move "now" past the recent-activity window.
    init(options: ScanOptions, clock: @escaping @Sendable () -> Date) {
        self.options = options
        self.clock = clock
    }

    public func scan() async -> ScanReport {
        let now = clock()
        let git = options.gitPath
        guard let version = try? await Shell.run(git, ["--version"]), version.status == 0 else {
            return ScanReport(reports: [], orphans: [], repos: [], gitAvailable: false, scannedAt: now)
        }
        let discovery = await Discovery(home: options.home, roots: options.roots,
                                        maxDepth: options.maxDepth, gitPath: git,
                                        includeAgentFolders: options.includeAgentFolders).run()
        let lookup: PullRequestLookup = options.useGitHub ? GhPullRequestLookup() : NoPullRequestLookup()
        let collector = FactCollector(prLookup: lookup, processes: await RunningProcesses.cwds(),
                                      now: now, gitPath: git)

        var reports: [WorktreeReport] = []
        let worktrees = discovery.worktrees
        await withTaskGroup(of: WorktreeReport.self) { group in
            var next = 0
            func addNext() {
                guard next < worktrees.count else { return }
                let wt = worktrees[next]
                next += 1
                group.addTask {
                    let c = await collector.collect(for: wt)
                    return WorktreeReport(worktree: wt, facts: c.facts,
                                          assessment: VerdictEngine.assess(c.facts, now: now),
                                          untracked: c.untracked, changed: c.changed, precious: c.precious)
                }
            }
            for _ in 0..<Self.concurrency { addNext() }
            while let report = await group.next() {
                reports.append(report)
                addNext()
            }
        }
        reports.sort {
            if $0.worktree.repo.name != $1.worktree.repo.name { return $0.worktree.repo.name < $1.worktree.repo.name }
            if $0.assessment.verdict != $1.assessment.verdict { return $0.assessment.verdict > $1.assessment.verdict }
            return $0.worktree.path.path < $1.worktree.path.path
        }
        return ScanReport(reports: reports, orphans: discovery.orphans, repos: discovery.repos,
                          gitAvailable: true, scannedAt: now)
    }

    /// Yields each path's size as it is measured; finishes when every path is done.
    public nonisolated func sizes(for paths: [URL]) -> AsyncStream<(URL, Int64)> {
        AsyncStream { continuation in
            let task = Task.detached {
                await withTaskGroup(of: (URL, Int64).self) { group in
                    var next = 0
                    func addNext() {
                        guard next < paths.count else { return }
                        let url = paths[next]
                        next += 1
                        group.addTask { (url, Sizer.allocatedBytes(of: url)) }
                    }
                    for _ in 0..<Self.concurrency { addNext() }
                    while let item = await group.next() {
                        continuation.yield(item)
                        addNext()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
