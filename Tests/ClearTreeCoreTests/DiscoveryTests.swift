import Testing
import Foundation
@testable import ClearTreeCore

@Suite struct DiscoveryTests {
    func resolved(_ url: URL) -> String { Discovery.key(url) }

    @Test func findsRepoUnderRoot() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let result = await Discovery(home: home, roots: [t.root]).run()
        #expect(result.repos.map { resolved($0.url) } == [resolved(t.main)])
        #expect(result.repos.first?.name == "main")
        let main = try #require(result.worktrees.first)
        #expect(main.isMain)
    }

    @Test func findsClaudeWorktreeAndLabelsAgent() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = t.main.appendingPathComponent(".claude/worktrees/task-1")
        try await t.git(t.main, ["worktree", "add", "-b", "claude/task-1", wt.path])
        let result = await Discovery(home: t.root.appendingPathComponent("home"), roots: [t.root]).run()
        let found = try #require(result.worktrees.first { resolved($0.path) == resolved(wt) })
        #expect(found.agent == .claudeCode)
        #expect(found.branch == "claude/task-1")
        #expect(!found.isMain)
        #expect(result.orphans.isEmpty)
    }

    @Test func findsCursorWorktreeFromHomeFolder() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let wt = home.appendingPathComponent(".cursor/worktrees/repo/ab12")
        try FileManager.default.createDirectory(at: wt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await t.git(t.main, ["worktree", "add", "-b", "cursor/ab12", wt.path])
        let elsewhere = t.root.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let result = await Discovery(home: home, roots: [elsewhere]).run()
        #expect(result.repos.map { resolved($0.url) } == [resolved(t.main)])
        let found = try #require(result.worktrees.first { resolved($0.path) == resolved(wt) })
        #expect(found.agent == .cursor)
        #expect(result.orphans.isEmpty)
    }

    @Test func unregisteredFolderIsOrphan() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let stray = home.appendingPathComponent(".cursor/worktrees/zz99")
        try t.write("notes.txt", in: stray)
        let result = await Discovery(home: home, roots: [t.root]).run()
        let orphan = try #require(result.orphans.first)
        #expect(orphan.kind == .unregisteredFolder)
        #expect(orphan.agent == .cursor)
        #expect(resolved(orphan.path) == resolved(stray))
    }

    @Test func codexEmptyShellIsOrphan() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let shell = home.appendingPathComponent(".codex/worktrees/018c")
        try t.write(".codex-worktree-name", "018c\n", in: shell)
        let result = await Discovery(home: home, roots: [t.root]).run()
        let orphan = try #require(result.orphans.first)
        #expect(orphan.kind == .emptyShell)
        #expect(orphan.agent == .codex)
        #expect(resolved(orphan.path) == resolved(shell))
    }

    @Test func prunableEntryBecomesOrphan() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "gone", branch: "gone")
        try FileManager.default.removeItem(at: wt)
        let result = await Discovery(home: t.root.appendingPathComponent("home"), roots: [t.root]).run()
        #expect(!result.worktrees.contains { resolved($0.path) == resolved(wt) })
        let orphan = try #require(result.orphans.first)
        #expect(orphan.kind == .prunableEntry)
        #expect(orphan.repo?.name == "main")
    }

    @Test func skipsNodeModules() async throws {
        let t = try await TestRepo.make(withRemote: false)
        defer { t.cleanup() }
        let hidden = t.root.appendingPathComponent("tools/node_modules/pkg")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try await t.git(hidden, ["init", "-b", "main", hidden.path])
        let result = await Discovery(home: t.root.appendingPathComponent("home"), roots: [t.root]).run()
        #expect(result.repos.map { resolved($0.url) } == [resolved(t.main)])
    }

    @Test func scanFailureDoesNotOrphanLiveWorktree() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let wt = home.appendingPathComponent(".cursor/worktrees/repo/ab12")
        try FileManager.default.createDirectory(at: wt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await t.git(t.main, ["worktree", "add", "-b", "c", wt.path])
        let result = await Discovery(home: home, roots: [t.root], gitPath: "/nonexistent/git").run()
        #expect(result.orphans.isEmpty)
    }

    @Test func bareRepoWorktreeIsNotOrphan() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let bare = t.root.appendingPathComponent("bare.git")
        try await t.git(t.root, ["clone", "--bare", t.main.path, bare.path])
        let wt = home.appendingPathComponent(".cursor/worktrees/bare/ab12")
        try FileManager.default.createDirectory(at: wt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await t.git(bare, ["worktree", "add", "-b", "x", wt.path, "main"])
        let result = await Discovery(home: home, roots: [t.root]).run()
        #expect(result.orphans.isEmpty)
    }

    @Test func independentCloneIsNotOrphan() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let clone = home.appendingPathComponent(".codex/worktrees/ab12/name")
        try FileManager.default.createDirectory(at: clone.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await t.git(t.root, ["clone", t.origin.path, clone.path])
        let result = await Discovery(home: home, roots: []).run()
        #expect(result.orphans.isEmpty)
    }

    @Test func gitFilePointingNowhereIsOrphan() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let dir = home.appendingPathComponent(".cursor/worktrees/zz99")
        try t.write(".git", "gitdir: /nonexistent/repo/.git/worktrees/zz99\n", in: dir)
        let result = await Discovery(home: home, roots: []).run()
        #expect(result.orphans.map { $0.kind } == [.unregisteredFolder])
    }

    @Test func halfDeletedFolderIsOneOrphan() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let a = home.appendingPathComponent(".cursor/worktrees/repo")
        try t.write("x.swift", in: a.appendingPathComponent("src"))
        try t.write("y.md", in: a.appendingPathComponent("docs"))
        let result = await Discovery(home: home, roots: []).run()
        #expect(result.orphans.count == 1)
        #expect(resolved(try #require(result.orphans.first).path) == resolved(a))
    }

    @Test func repoFoundTwiceIsListedOnce() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let wt = home.appendingPathComponent(".cursor/worktrees/repo/ab12")
        try FileManager.default.createDirectory(at: wt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await t.git(t.main, ["worktree", "add", "-b", "c", wt.path])
        let result = await Discovery(home: home, roots: [t.root]).run()
        #expect(result.repos.count == 1)
        #expect(result.worktrees.count == 2)
    }
}

@Suite struct DiscoveryAgentFolderTests {
    @Test func skipsAgentFoldersWhenAsked() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let leftover = home.appendingPathComponent(".cursor/worktrees/x/abcd")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        let wt = home.appendingPathComponent(".cursor/worktrees/repo/ab12")
        try FileManager.default.createDirectory(at: wt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await t.git(t.main, ["worktree", "add", "-b", "cursor/ab12", wt.path])
        let elsewhere = t.root.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let off = await Discovery(home: home, roots: [elsewhere], includeAgentFolders: false).run()
        #expect(off.orphans.isEmpty)
        #expect(off.worktrees.isEmpty)
        let on = await Discovery(home: home, roots: [elsewhere]).run()
        #expect(!on.orphans.isEmpty)
        #expect(!on.worktrees.isEmpty)
    }

    @Test func neverDescendsIntoProtectedHomeFolders() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let fm = FileManager.default
        for name in ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Library"] {
            let repo = home.appendingPathComponent("\(name)/proj")
            try fm.createDirectory(at: repo, withIntermediateDirectories: true)
            try await t.git(t.root, ["init", "-b", "main", repo.path])
        }
        let dev = home.appendingPathComponent("dev/proj")
        try fm.createDirectory(at: dev, withIntermediateDirectories: true)
        try await t.git(t.root, ["init", "-b", "main", dev.path])
        try t.write("a.txt", in: dev)
        try await t.git(dev, ["add", "a.txt"])
        try await t.git(dev, ["commit", "-m", "a"])

        let fromHome = await Discovery(home: home, roots: [home], includeAgentFolders: false).run()
        #expect(fromHome.repos.map { Discovery.key($0.url) } == [Discovery.key(dev)])
    }

    @Test func protectedFolderIsScannedWhenItIsTheRoot() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let repo = home.appendingPathComponent("Documents/proj")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try await t.git(t.root, ["init", "-b", "main", repo.path])
        try t.write("a.txt", in: repo)
        try await t.git(repo, ["add", "a.txt"])
        try await t.git(repo, ["commit", "-m", "a"])
        let docs = home.appendingPathComponent("Documents")
        let result = await Discovery(home: home, roots: [docs], includeAgentFolders: false).run()
        #expect(result.repos.map { Discovery.key($0.url) } == [Discovery.key(repo)])
    }

    @Test func folderHoldingANestedRepositoryIsNotAnOrphan() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let home = t.root.appendingPathComponent("home")
        let stray = home.appendingPathComponent(".cursor/worktrees/zz99")
        let nested = stray.appendingPathComponent("vendor/lib")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try await t.git(t.root, ["init", "-b", "main", nested.path])
        let result = await Discovery(home: home, roots: [t.root]).run()
        #expect(!result.orphans.contains { Discovery.key($0.path) == Discovery.key(stray) })
    }

    @Test func ownRepositoryOfALinkedWorktree() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feature")
        #expect(Discovery.ownRepository(of: wt).map(Discovery.key) == Discovery.key(t.main))
        #expect(Discovery.ownRepository(of: t.main) == nil)
    }
}
