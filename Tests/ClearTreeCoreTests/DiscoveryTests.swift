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
        let stray = home.appendingPathComponent(".cursor/worktrees/repo/zz99")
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
}
