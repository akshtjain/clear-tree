import Foundation

/// Finds repositories, their worktrees and leftovers, from two directions:
/// the folders the user chose, and the folders agents create worktrees in.
public struct Discovery: Sendable {
    public let home: URL
    public let roots: [URL]
    public let maxDepth: Int
    public let gitPath: String
    public let includeAgentFolders: Bool

    static let skippedNames: Set<String> = ["node_modules", ".build", "Library"]
    static let bookkeepingFiles: Set<String> = [".codex-worktree-name", ".DS_Store"]

    public init(home: URL, roots: [URL], maxDepth: Int = 4, gitPath: String = "git",
                includeAgentFolders: Bool = true) {
        self.includeAgentFolders = includeAgentFolders
        self.home = home
        self.roots = roots
        self.maxDepth = maxDepth
        self.gitPath = gitPath
    }

    public func run() async -> DiscoveryResult {
        // 1 and 2: candidate repositories.
        var candidates: [String: URL] = [:]
        func add(_ url: URL) { candidates[Self.key(url)] = Self.real(url) }
        for root in roots { for repo in findRepos(under: root) { add(repo) } }
        let agentFolders = includeAgentFolders ? Self.agentWorktreeFolders(home: home) : []
        for folder in agentFolders {
            if let repo = Self.repoNamed(by: folder) { add(repo) }
        }

        // 3: one task per repository; a failing repo is skipped.
        let gitPath = self.gitPath, home = self.home
        let found: [RepoScan] = await withTaskGroup(of: RepoScan?.self) { group in
            for url in candidates.values {
                group.addTask { await Self.scan(repo: url, home: home, gitPath: gitPath) }
            }
            var out: [RepoScan] = []
            for await scan in group { if let scan { out.append(scan) } }
            return out
        }

        // De-duplicate by the main worktree's resolved path.
        var byKey: [String: RepoScan] = [:]
        for scan in found { byKey[Self.key(scan.repo.url)] = scan }
        let scans = byKey.values.sorted { $0.repo.url.path < $1.repo.url.path }

        var result = DiscoveryResult()
        var registered = Set<String>()
        var repoByKey: [String: Repo] = [:]
        for scan in scans {
            result.repos.append(scan.repo)
            result.worktrees.append(contentsOf: scan.worktrees)
            result.orphans.append(contentsOf: scan.prunable)
            repoByKey[Self.key(scan.repo.url)] = scan.repo
            for w in scan.worktrees { registered.insert(Self.key(w.path)) }
            for p in scan.prunable { registered.insert(Self.key(p.path)) }
        }

        // 4: folders in agent locations that no repo lists.
        var seen = Set<String>()
        func report(_ url: URL, _ kind: Orphan.Kind) {
            guard seen.insert(Self.key(url)).inserted else { return }
            let repo = Self.repoNamed(by: url).flatMap { repoByKey[Self.key($0)] }
            result.orphans.append(Orphan(path: url, kind: kind,
                                         agent: AgentLocations.agent(for: url, home: home), repo: repo))
        }
        for (_, scan) in (includeAgentFolders ? AgentLocations.scanFolders(home: home) : []) {
            classifyLeftovers(in: scan, registered: registered, report: report)
        }
        for scan in scans {
            let claude = scan.repo.url.appendingPathComponent(".claude/worktrees", isDirectory: true)
            for dir in Self.subdirectories(of: claude) {
                if case .orphan(let k) = standing(dir, registered: registered) { report(dir, k) }
            }
        }
        return result
    }

    // MARK: Walking

    private func findRepos(under root: URL) -> [URL] {
        var repos: [URL] = []
        let rootKey = Self.key(root)
        let protected = Set(AgentLocations.protectedFolders.map { Self.key(home.appendingPathComponent($0)) })
        func walk(_ dir: URL, depth: Int) {
            if Self.isDirectory(dir.appendingPathComponent(".git")) {
                repos.append(dir)
                return
            }
            guard depth < maxDepth else { return }
            for child in Self.subdirectories(of: dir) {
                let name = child.lastPathComponent
                if Self.skippedNames.contains(name) { continue }
                if name.hasPrefix(".") && name != ".claude" { continue }
                let key = Self.key(child)
                if protected.contains(key) && key != rootKey { continue }
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return repos
    }

    /// Candidate worktree folders under the agent scan folders: one level down
    /// (an id or repo name), and the level below that.
    private static func agentWorktreeFolders(home: URL) -> [URL] {
        var out: [URL] = []
        for (_, scan) in AgentLocations.scanFolders(home: home) {
            for a in subdirectories(of: scan) {
                out.append(a)
                out.append(contentsOf: subdirectories(of: a))
            }
        }
        return out
    }

    /// What we can prove about a folder in an agent location.
    private enum Standing { case live, orphan(Orphan.Kind) }

    /// A folder is an orphan only when git provably does not know it: it has no
    /// `.git` at all, or its `.git` file names a gitdir that is gone, and nothing
    /// below it is a repository. Anything else (a `.git` directory, a gitdir that
    /// exists, an unreadable file, a nested repository) is left alone.
    private func standing(_ dir: URL, registered: Set<String>) -> Standing {
        if registered.contains(Self.key(dir)) { return .live }
        if Self.holdsRepository(dir) { return .live }
        let dotGit = dir.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) else {
            return .orphan(Self.isOnlyBookkeeping(dir) ? .emptyShell : .unregisteredFolder)
        }
        if isDir.boolValue { return .live }
        guard let gitdir = Self.gitdir(of: dir) else { return .live }
        return FileManager.default.fileExists(atPath: gitdir.path) ? .live : .orphan(.unregisteredFolder)
    }

    /// How deep below a leftover folder to look for a `.git` entry.
    static let orphanGitSearchDepth = 3

    /// True when the folder holds a repository or worktree at its root or up to three
    /// levels down. Discovery never lists such a folder, and the Remover never trashes one.
    static func holdsRepository(_ folder: URL) -> Bool {
        containsGitEntry(folder, depth: orphanGitSearchDepth)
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

    private static func hasGitEntry(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path)
    }

    /// Layouts are `<scan>/<a>` or `<scan>/<a>/<b>`; report what no repository lists.
    private func classifyLeftovers(in scan: URL, registered: Set<String>,
                                   report: (URL, Orphan.Kind) -> Void) {
        for a in Self.subdirectories(of: scan) {
            let children = Self.subdirectories(of: a)
            let isContainer = !Self.hasGitEntry(a) && !registered.contains(Self.key(a))
                && children.contains { Self.hasGitEntry($0) || registered.contains(Self.key($0)) }
            if isContainer {
                for b in children { if case .orphan(let k) = standing(b, registered: registered) { report(b, k) } }
            } else if case .orphan(let k) = standing(a, registered: registered) {
                report(a, k)
            }
        }
    }

    // MARK: Per repository

    struct RepoScan: Sendable {
        let repo: Repo
        let worktrees: [Worktree]
        let prunable: [Orphan]
    }

    static func scan(repo url: URL, home: URL, gitPath: String) async -> RepoScan? {
        guard let records = try? await Git(repo: url, gitPath: gitPath).worktreeList(),
              let first = records.first, !first.isBare else { return nil }
        let repo = Repo(url: first.path)
        var worktrees: [Worktree] = []
        var prunable: [Orphan] = []
        for (index, r) in records.enumerated() {
            let agent = AgentLocations.agent(for: r.path, home: home)
            if r.isPrunable {
                prunable.append(Orphan(path: r.path, kind: .prunableEntry, agent: agent, repo: repo))
            } else {
                worktrees.append(Worktree(path: r.path, repo: repo, branch: r.branch, head: r.head,
                                          isMain: index == 0, isLocked: r.isLocked, isPrunable: false,
                                          agent: agent))
            }
        }
        return RepoScan(repo: repo, worktrees: worktrees, prunable: prunable)
    }

    // MARK: Helpers

    /// The main repository a worktree folder belongs to, read from its `.git` file.
    static func gitdir(of folder: URL) -> URL? {
        let dotGit = folder.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir), !isDir.boolValue,
              let text = try? String(contentsOf: dotGit, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") })
        else { return nil }
        let raw = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        return (raw.hasPrefix("/") ? URL(fileURLWithPath: raw)
                : folder.appendingPathComponent(raw)).standardizedFileURL
    }

    /// The main repository of a linked worktree, read from its `.git` file; nil for
    /// anything else.
    public static func ownRepository(of worktree: URL) -> URL? { repoNamed(by: worktree) }

    static func repoNamed(by folder: URL) -> URL? {
        guard let gitdir = gitdir(of: folder) else { return nil }
        let parts = gitdir.pathComponents
        guard parts.count > 4, parts[parts.count - 2] == "worktrees", parts[parts.count - 3] == ".git"
        else { return nil }
        return gitdir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static func isOnlyBookkeeping(_ dir: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return false }
        return names.allSatisfy { bookkeepingFiles.contains($0) }
    }

    static func subdirectories(of dir: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys) else { return [] }
        return items.filter { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return v?.isDirectory == true && v?.isSymbolicLink != true
        }.sorted { $0.path < $1.path }
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    static func real(_ url: URL) -> URL {
        guard let p = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p), isDirectory: true)
    }

    static func key(_ url: URL) -> String { real(url).path }
}
