import Foundation

public struct RemovalOptions: Sendable, Hashable {
    /// Copy untracked and worth-keeping ignored files to the rescue folder first.
    public var rescueUntracked: Bool
    /// The person confirmed this specific item despite its Keep reasons or unrescued files.
    public var allowOverride: Bool
    /// Delete the branch with `git branch -d` when it is merged into the default branch.
    public var deleteMergedBranch: Bool
    /// Unlock a locked worktree before removing it.
    public var unlock: Bool

    public init(rescueUntracked: Bool = false, allowOverride: Bool = false,
                deleteMergedBranch: Bool = false, unlock: Bool = false) {
        self.rescueUntracked = rescueUntracked
        self.allowOverride = allowOverride
        self.deleteMergedBranch = deleteMergedBranch
        self.unlock = unlock
    }
}

public enum RemovalError: Error, Equatable, Sendable {
    /// No override exists: the main worktree, or a program is running inside it.
    case hardBlocked(Reason)
    /// Work would be lost; these reasons need an explicit, specific override.
    case needsOverride([Reason])
    /// The worktree is locked and unlocking was not asked for.
    case locked
    case gitFailed(String)
    /// The running programs could not be listed, so a running one cannot be ruled out.
    case cannotCheckProcesses
    /// The folder holds a repository or worktree, or git no longer reports it as an orphan.
    case notAnOrphan
}

public struct RemovalOutcome: Sendable, Hashable {
    public let path: URL
    public let rescuedTo: URL?
    public let branchDeleted: Bool

    public init(path: URL, rescuedTo: URL?, branchDeleted: Bool) {
        self.path = path
        self.rescuedTo = rescuedTo
        self.branchDeleted = branchDeleted
    }
}

/// The only code that deletes anything. Every decision is made on facts read
/// again right before removal, never on the report the caller passes in.
public struct Remover: Sendable {
    public static let rescueFolderName = "ClearTree Rescue"
    static let hasSubmodules = "This worktree has submodules. Clear Tree leaves it for you to remove by hand so no submodule work is lost."
    static let gitTookTooLong = "git took too long to remove this worktree. Nothing else was changed; check it in Finder."
    /// How deep below an orphan folder to look for a `.git` entry.
    static let orphanGitSearchDepth = 3

    public let home: URL
    public let gitPath: String
    /// The limit for `git worktree remove` and `git worktree prune`.
    public let gitTimeout: Duration
    private let prLookup: PullRequestLookup
    private let processProvider: @Sendable () async -> [ProcessCwd]?
    private let now: @Sendable () -> Date
    private let trash: @Sendable (URL) throws -> Void

    public init(home: URL, gitPath: String = "git",
                prLookup: PullRequestLookup = GhPullRequestLookup(),
                processProvider: @escaping @Sendable () async -> [ProcessCwd]? = { await RunningProcesses.cwdsIfAvailable() },
                now: @escaping @Sendable () -> Date = Date.init,
                trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                gitTimeout: Duration = Git.longTimeout) {
        self.home = home
        self.gitPath = gitPath
        self.gitTimeout = gitTimeout
        self.prLookup = prLookup
        self.processProvider = processProvider
        self.now = now
        self.trash = trash
    }

    // MARK: Worktrees

    public func remove(_ report: WorktreeReport, options: RemovalOptions) async throws -> RemovalOutcome {
        if report.worktree.isMain { throw RemovalError.hardBlocked(.mainWorktree) }
        let git = Git(repo: report.worktree.repo.url, gitPath: gitPath, slowCommandTimeout: gitTimeout)
        let worktree = try await liveWorktree(report.worktree, git: git)
        if worktree.isMain { throw RemovalError.hardBlocked(.mainWorktree) }

        guard let processes = await processProvider() else { throw RemovalError.cannotCheckProcesses }
        let date = now()
        let fresh = await FactCollector(prLookup: prLookup, processes: processes, now: date, gitPath: gitPath)
            .collect(for: worktree)
        let assessment = VerdictEngine.assess(fresh.facts, now: date)

        if let block = assessment.reasons.first(where: \.isHardBlock) {
            throw RemovalError.hardBlocked(block)
        }
        // Without a readable status the file lists are empty, not complete: nothing
        // would be rescued and --force would delete files nobody was shown.
        guard fresh.statusReadable else { throw RemovalError.gitFailed("Couldn't read this worktree's status") }
        // Work inside a checked-out submodule is outside what Clear Tree checks or rescues.
        let submodules = try await gitStep { try await git.populatedSubmodules(at: worktree.path) }
        if !submodules.isEmpty { throw RemovalError.gitFailed(Self.hasSubmodules) }

        let keepReasons = assessment.verdict == .keep ? assessment.reasons.filter(Self.isKeepReason) : []
        if !keepReasons.isEmpty && !options.allowOverride { throw RemovalError.needsOverride(keepReasons) }
        if fresh.facts.isLocked && !options.unlock { throw RemovalError.locked }

        let looseFiles = fresh.untracked + fresh.precious
        var looseReasons: [Reason] = []
        if !fresh.untracked.isEmpty { looseReasons.append(.untrackedFiles(count: fresh.untracked.count)) }
        if !fresh.precious.isEmpty { looseReasons.append(.preciousIgnoredFiles(count: fresh.precious.count)) }
        if !looseReasons.isEmpty && !options.rescueUntracked && !options.allowOverride {
            throw RemovalError.needsOverride(looseReasons)
        }

        // An override covers only what the person was shown in the report.
        let overridden = keepReasons + (options.rescueUntracked ? [] : looseReasons)
        if !overridden.isEmpty && !Self.reportCovers(report, fresh: fresh, reasons: overridden) {
            throw RemovalError.needsOverride(overridden)
        }

        var rescuedTo: URL?
        if options.rescueUntracked && !looseFiles.isEmpty {
            rescuedTo = try rescue(looseFiles, from: worktree)
        }

        // git refuses to remove a worktree with changed or untracked files; force only
        // once those files were rescued or the person overrode this specific item.
        // Accepted race: a file created between the status read above and this remove
        // is lost when force is used (without force, git refuses on its own).
        let force = (!looseFiles.isEmpty && (rescuedTo != nil || options.allowOverride))
            || (fresh.facts.changedCount > 0 && options.allowOverride)

        try await gitStep {
            if fresh.facts.isLocked { try await git.unlockWorktree(worktree.path) }
            do {
                try await git.removeWorktree(worktree.path, force: force)
            } catch {
                // Leave it as we found it.
                if fresh.facts.isLocked { try? await git.lockWorktree(worktree.path) }
                throw error
            }
            try await git.prune()
        }

        var branchDeleted = false
        if options.deleteMergedBranch, fresh.facts.inDefaultBranch, let branch = worktree.branch {
            branchDeleted = (try? await git.deleteBranch(branch)) != nil
        }
        return RemovalOutcome(path: worktree.path, rescuedTo: rescuedTo, branchDeleted: branchDeleted)
    }

    /// The worktree as git lists it now: still registered, with its current lock state.
    /// git lists the main worktree first.
    private func liveWorktree(_ wt: Worktree, git: Git) async throws -> Worktree {
        let records = try await gitStep { try await git.worktreeList() }
        let key = Self.key(wt.path)
        guard let index = records.firstIndex(where: { Self.key($0.path) == key }) else {
            throw RemovalError.gitFailed("\(wt.path.path) is not a worktree of \(wt.repo.name) any more")
        }
        let record = records[index]
        return Worktree(path: record.path, repo: wt.repo, branch: record.branch, head: record.head,
                        isMain: index == 0 || record.isBare, isLocked: record.isLocked,
                        isPrunable: record.isPrunable, agent: wt.agent)
    }

    private static func isKeepReason(_ r: Reason) -> Bool {
        switch r {
        case .uncommittedChanges, .unpreservedCommits, .locked: true
        default: false
        }
    }

    /// True when every reason was in the report with at least the fresh count, and every
    /// fresh file path was listed (a list cut at the cap is compared by count only).
    /// Overridden commits are the ones shown only while HEAD is still the commit the
    /// report saw: a reset and a new commit keep the count but not the work.
    static func reportCovers(_ report: WorktreeReport, fresh: CollectedFacts, reasons: [Reason]) -> Bool {
        let overridesCommits = reasons.contains { if case .unpreservedCommits = $0 { true } else { false } }
        if overridesCommits && fresh.headSHA != report.worktree.head { return false }
        let seen = report.assessment.reasons
        func covered(_ r: Reason) -> Bool {
            seen.contains { s in
                switch (r, s) {
                case let (.uncommittedChanges(n), .uncommittedChanges(m)),
                     let (.unpreservedCommits(n), .unpreservedCommits(m)),
                     let (.untrackedFiles(n), .untrackedFiles(m)),
                     let (.preciousIgnoredFiles(n), .preciousIgnoredFiles(m)):
                    return n <= m
                default:
                    return r == s
                }
            }
        }
        func listed(_ paths: [String], in shown: [String]) -> Bool {
            shown.count >= WorktreeReport.listCap || Set(paths).isSubset(of: shown)
        }
        return reasons.allSatisfy(covered)
            && listed(fresh.changed, in: report.changed)
            && listed(fresh.untracked, in: report.untracked)
            && listed(fresh.precious, in: report.precious)
    }

    // MARK: Rescue

    /// Copies each relative path (a trailing `/` marks a directory, copied whole) into
    /// a new rescue folder. Any failure stops the removal before anything is deleted.
    private func rescue(_ relativePaths: [String], from wt: Worktree) throws -> URL {
        let fm = FileManager.default
        let parent = home.appendingPathComponent(Self.rescueFolderName, isDirectory: true)
            .appendingPathComponent(wt.repo.name, isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let dest = try Self.newFolder(in: parent, named: wt.path.lastPathComponent)

        var copiedDirs: [[String]] = []
        for rel in relativePaths.sorted() {
            let comps = rel.split(separator: "/").map(String.init)
            guard !comps.isEmpty, !comps.contains(".."), !comps.contains(".") else {
                throw CocoaError(.fileReadInvalidFileName, userInfo: [NSFilePathErrorKey: rel])
            }
            // A directory already copied whole includes this entry.
            if copiedDirs.contains(where: { comps.count > $0.count && Array(comps.prefix($0.count)) == $0 }) { continue }
            let source = comps.reduce(wt.path) { $0.appendingPathComponent($1) }
            let target = comps.reduce(dest) { $0.appendingPathComponent($1) }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target)
            if rel.hasSuffix("/") { copiedDirs.append(comps) }
        }
        return dest
    }

    /// `name`, or `name 2`, `name 3`… whichever does not exist yet, created atomically.
    private static func newFolder(in parent: URL, named name: String) throws -> URL {
        let fm = FileManager.default
        var n = 1
        while true {
            let candidate = parent.appendingPathComponent(n == 1 ? name : "\(name) \(n)", isDirectory: true)
            do {
                try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
                return candidate
            } catch CocoaError.fileWriteFileExists {
                n += 1
            }
        }
    }

    // MARK: Orphans

    public func remove(_ orphan: Orphan) async throws {
        switch orphan.kind {
        case .unregisteredFolder, .emptyShell:
            if Self.containsGitEntry(orphan.path, depth: Self.orphanGitSearchDepth) {
                throw RemovalError.notAnOrphan
            }
            guard let processes = await processProvider() else { throw RemovalError.cannotCheckProcesses }
            if let p = RunningProcesses.holder(of: orphan.path, in: processes) {
                throw RemovalError.hardBlocked(.runningProcess(name: p.name, pid: p.pid))
            }
            try trash(orphan.path)
        case .prunableEntry:
            guard let repo = orphan.repo else { throw RemovalError.notAnOrphan }
            let git = Git(repo: repo.url, gitPath: gitPath, slowCommandTimeout: gitTimeout)
            try await gitStep { try await git.prune() }
        }
    }

    /// True when `folder` or anything up to `depth` levels below it is named `.git`, except
    /// a `.git` file at the root whose gitdir is gone (the same test Discovery uses to
    /// call a folder an orphan).
    static func containsGitEntry(_ folder: URL, depth: Int) -> Bool {
        let fm = FileManager.default
        let rootLink = folder.appendingPathComponent(".git")
        if fm.fileExists(atPath: rootLink.path) {
            guard let gitdir = Discovery.gitdir(of: folder),
                  !fm.fileExists(atPath: gitdir.path) else { return true }
        }
        // Something that can't be listed can't be shown to be free of repositories.
        var failed = false
        guard let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [],
                                             errorHandler: { _, _ in failed = true; return false })
        else { return true }
        while let url = enumerator.nextObject() as? URL {
            // The root `.git` was judged above; any deeper one is a repository or worktree.
            if url.lastPathComponent == ".git" && enumerator.level > 1 { return true }
            if enumerator.level >= depth { enumerator.skipDescendants() }
        }
        return failed
    }

    // MARK: Helpers

    private static func key(_ url: URL) -> String { Discovery.key(url) }

    private func gitStep<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GitError {
            throw RemovalError.gitFailed(error.description)
        } catch ShellError.timedOut {
            throw RemovalError.gitFailed(Self.gitTookTooLong)
        }
    }
}
