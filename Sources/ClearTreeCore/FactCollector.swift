import Foundation

/// Facts about one worktree plus the file lists behind the counts.
public struct CollectedFacts: Sendable, Hashable {
    public var facts: WorktreeFacts
    public var changed: [String]
    public var untracked: [String]
    /// Ignored entries that are precious or unknown (never regenerable ones).
    public var precious: [String]
    /// False when `git status` could not be read; the file lists are then empty, not complete.
    public var statusReadable: Bool
    /// The commit HEAD points at, read live; nil when git could not say.
    public var headSHA: String?
}

/// Gathers what the verdict engine judges. When git cannot answer, the value
/// chosen is the one that leads to the more careful verdict.
public struct FactCollector: Sendable {
    public let prLookup: PullRequestLookup
    public let processes: [ProcessCwd]
    public let now: Date
    public let gitPath: String

    public init(prLookup: PullRequestLookup, processes: [ProcessCwd], now: Date, gitPath: String = "git") {
        self.prLookup = prLookup
        self.processes = processes
        self.now = now
        self.gitPath = gitPath
    }

    public func facts(for worktree: Worktree) async -> WorktreeFacts {
        await collect(for: worktree).facts
    }

    public func collect(for wt: Worktree) async -> CollectedFacts {
        let git = Git(repo: wt.repo.url, gitPath: gitPath)

        var changed: [String] = []
        var untracked: [String] = []
        var precious: [String] = []
        var changedCount = 0
        var statusReadable = true
        if let status = try? await git.status(at: wt.path) {
            changed = status.changed
            untracked = status.untracked
            precious = status.ignored.filter { PreciousFiles.classify($0) != .regenerable }
            changedCount = changed.count
        } else {
            changedCount = 1  // could not read status: assume work is there
            statusReadable = false
        }

        // One live read of HEAD feeds every preservation check, so they agree.
        let sha = await self.git(["rev-parse", "HEAD"], at: wt.path)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let remotes = await git.remotes()
        let hasRemote = !remotes.isEmpty
        let defaultBranch = await git.defaultBranch()
        let inDefault: Bool
        if let defaultBranch, let sha { inDefault = await git.isAncestor(sha, of: defaultBranch) } else { inDefault = false }

        let containing = sha != nil ? await git.remoteBranchesContaining(sha!) : []
        let pushed = await branchPushed(wt, remotes: remotes)
        let unpreserved = await unpreservedCount(wt, sha: sha, hasRemote: hasRemote, defaultBranch: defaultBranch)
        let covered = await coveredByMergedPR(wt, sha: sha, git: git)
        let activity = await lastActivity(wt, git: git)
        let holder = RunningProcesses.holder(of: wt.path, in: processes)

        let facts = WorktreeFacts(
            isMain: wt.isMain, isLocked: wt.isLocked,
            changedCount: changedCount, untrackedCount: untracked.count, preciousIgnoredCount: precious.count,
            hasRemote: hasRemote, defaultBranch: defaultBranch, inDefaultBranch: inDefault,
            remoteBranchesContainingHead: containing, coveredByMergedPR: covered,
            unpreservedCommitCount: unpreserved, branchPushed: pushed,
            lastActivity: holder != nil ? now : activity, lastFetch: await git.lastFetchDate(),
            runningProcess: holder.map { ProcessRef(name: $0.name, pid: $0.pid) })
        return CollectedFacts(facts: facts, changed: changed, untracked: untracked, precious: precious,
                              statusReadable: statusReadable, headSHA: sha)
    }

    // MARK: Pieces

    private func git(_ args: [String], at dir: URL) async -> String? {
        guard let r = try? await Shell.run(gitPath, ["-C", dir.path] + args), r.status == 0 else { return nil }
        return r.stdout
    }

    private func branchPushed(_ wt: Worktree, remotes: [String]) async -> Bool {
        guard let branch = wt.branch else { return false }
        if await git(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "\(branch)@{upstream}"], at: wt.path) != nil {
            return true
        }
        for remote in remotes
        where await git(["rev-parse", "--verify", "--quiet", "refs/remotes/\(remote)/\(branch)"], at: wt.path) != nil {
            return true
        }
        return false
    }

    private func unpreservedCount(_ wt: Worktree, sha: String?, hasRemote: Bool, defaultBranch: String?) async -> Int {
        guard let sha else { return 1 }
        var localDefault: String?
        if let d = defaultBranch,
           await git(["rev-parse", "--verify", "--quiet", "refs/remotes/\(d)"], at: wt.path) == nil {
            localDefault = d
        }
        var args = ["rev-list", "--count", sha]
        if hasRemote || localDefault != nil { args.append("--not") }
        if hasRemote { args.append("--remotes") }
        if let localDefault { args.append(localDefault) }
        guard let out = await git(args, at: wt.path),
              let n = Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) else { return 1 }
        return n
    }

    private func coveredByMergedPR(_ wt: Worktree, sha head: String?, git: Git) async -> Bool? {
        guard let head, let branch = wt.branch,
              let shas = await prLookup.mergedHeadSHAs(repo: wt.repo.url, branch: branch) else { return nil }
        for sha in shas {
            if sha == head { return true }
            if await git.isAncestor(head, of: sha) { return true }
        }
        return false
    }

    private func lastActivity(_ wt: Worktree, git: Git) async -> Date? {
        var dates: [Date] = []
        if let c = await git.lastCommitDate(at: wt.path) { dates.append(c) }
        if let dir = await self.git(["rev-parse", "--absolute-git-dir"], at: wt.path)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let r = git.reflogDate(worktreeGitDir: URL(fileURLWithPath: dir)) { dates.append(r) }
        return dates.max()
    }
}
