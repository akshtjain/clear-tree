import Testing
import Foundation
@testable import ClearTreeCore

struct FakePRLookup: PullRequestLookup {
    var shas: [String]?
    func mergedHeadSHAs(repo: URL, branch: String) async -> [String]? { shas }
}

@Suite struct FactCollectorTests {
    func worktree(_ t: TestRepo, path: URL, branch: String?) async throws -> Worktree {
        let git = Git(repo: t.main)
        let record = try #require(try await git.worktreeList().first {
            Discovery.key($0.path) == Discovery.key(path)
        })
        return Worktree(path: record.path, repo: Repo(url: t.main), branch: branch, head: record.head,
                        isMain: false, isLocked: false, isPrunable: false, agent: .other)
    }

    func collector(_ lookup: FakePRLookup = FakePRLookup(shas: nil), processes: [ProcessCwd] = [],
                   now: Date = Date()) -> FactCollector {
        FactCollector(prLookup: lookup, processes: processes, now: now)
    }

    @Test func mergedWorktreeFactsAreClean() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        try await t.commit(in: wt, file: "a.txt")
        try await t.push(branch: "feat", from: wt)
        try await t.git(t.main, ["merge", "--ff-only", "feat"])
        try await t.git(t.main, ["push", "origin", "main"])
        let facts = await collector().facts(for: try await worktree(t, path: wt, branch: "feat"))
        #expect(facts.inDefaultBranch)
        #expect(facts.defaultBranch == "origin/main")
        #expect(facts.unpreservedCommitCount == 0)
        #expect(facts.changedCount == 0)
        #expect(facts.untrackedCount == 0)
        #expect(facts.hasRemote)
        #expect(facts.branchPushed)
        #expect(facts.coveredByMergedPR == nil)
    }

    @Test func unpushedCommitCounted() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        try await t.commit(in: wt, file: "a.txt")
        let facts = await collector().facts(for: try await worktree(t, path: wt, branch: "feat"))
        #expect(facts.unpreservedCommitCount == 1)
        #expect(!facts.inDefaultBranch)
        #expect(!facts.branchPushed)
        #expect(facts.remoteBranchesContainingHead.isEmpty)
    }

    @Test func noRemoteCountsCommitsNotOnLocalDefault() async throws {
        let t = try await TestRepo.make(withRemote: false)
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        try await t.commit(in: wt, file: "a.txt")
        let facts = await collector().facts(for: try await worktree(t, path: wt, branch: "feat"))
        #expect(!facts.hasRemote)
        #expect(facts.unpreservedCommitCount == 1)
    }

    @Test func statusDoesNotChangeLastActivity() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        let w = try await worktree(t, path: wt, branch: "feat")
        let before = await collector().facts(for: w).lastActivity
        try await Task.sleep(for: .milliseconds(1100))
        try await t.git(wt, ["status"])
        let after = await collector().facts(for: w).lastActivity
        #expect(before != nil)
        #expect(before == after)
    }

    @Test func dirtySubmoduleCountsAsChanged() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let src = t.root.appendingPathComponent("sub-src")
        try await t.git(t.root, ["init", "-b", "main", src.path])
        try t.write("lib.txt", "one\n", in: src)
        try await t.git(src, ["add", "lib.txt"])
        try await t.git(src, ["commit", "-m", "lib"])
        try await t.git(t.main, ["-c", "protocol.file.allow=always", "submodule", "add", src.path, "libs/sub"])
        try await t.git(t.main, ["commit", "-m", "add submodule"])
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        try await t.git(wt, ["-c", "protocol.file.allow=always", "submodule", "update", "--init"])
        try t.write("lib.txt", "edited\n", in: wt.appendingPathComponent("libs/sub"))
        let facts = await collector().facts(for: try await worktree(t, path: wt, branch: "feat"))
        #expect(facts.changedCount >= 1)
        let assessed = VerdictEngine.assess(facts, now: Date())
        #expect(assessed.verdict == .keep)
    }

    @Test func mergedPRCoverage() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        try await t.commit(in: wt, file: "a.txt")
        let older = try await t.git(wt, ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let w1 = try await worktree(t, path: wt, branch: "feat")
        #expect(await collector(FakePRLookup(shas: [older])).facts(for: w1).coveredByMergedPR == true)
        #expect(await collector(FakePRLookup(shas: [])).facts(for: w1).coveredByMergedPR == false)

        try await t.commit(in: wt, file: "b.txt")
        let w2 = try await worktree(t, path: wt, branch: "feat")
        #expect(await collector(FakePRLookup(shas: [older])).facts(for: w2).coveredByMergedPR == false)
        #expect(await collector(FakePRLookup(shas: nil)).facts(for: w2).coveredByMergedPR == nil)
    }

    @Test func runningProcessInsideCountsAsActivity() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        let inner = wt.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let now = Date()
        let c = collector(processes: [ProcessCwd(pid: 42, name: "node", path: inner)], now: now)
        let facts = await c.facts(for: try await worktree(t, path: wt, branch: "feat"))
        #expect(facts.runningProcess == ProcessRef(name: "node", pid: 42))
        #expect(facts.lastActivity == now)
    }

    @Test func preciousIgnoredFilesAreListed() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        try t.write(".gitignore", ".env\nnode_modules/\nmystery.dat\n", in: wt)
        try t.write(".env", in: wt)
        try t.write("node_modules/x/index.js", in: wt)
        try t.write("mystery.dat", in: wt)
        let collected = await collector().collect(for: try await worktree(t, path: wt, branch: "feat"))
        #expect(collected.precious.contains(".env"))
        #expect(collected.precious.contains("mystery.dat"))
        #expect(!collected.precious.contains { $0.hasPrefix("node_modules") })
        #expect(collected.facts.preciousIgnoredCount == collected.precious.count)
        #expect(collected.untracked == [".gitignore"])
    }

    @Test func commitAfterDiscoveryIsSeenLive() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        try await t.git(wt, ["push", "origin", "feat"])
        let stale = try await worktree(t, path: wt, branch: "feat")
        try await t.commit(in: wt, file: "late.txt")
        let facts = await collector().facts(for: stale)
        #expect(facts.unpreservedCommitCount == 1)
        #expect(!facts.inDefaultBranch)
        #expect(VerdictEngine.assess(facts, now: Date()).verdict == .keep)
    }

    @Test func unreadableHeadIsConservative() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        let w = try await worktree(t, path: wt, branch: "feat")
        try FileManager.default.removeItem(at: wt)
        let facts = await collector().facts(for: w)
        #expect(!facts.inDefaultBranch)
        #expect(facts.unpreservedCommitCount == 1)
        #expect(facts.coveredByMergedPR == nil)
        #expect(facts.remoteBranchesContainingHead.isEmpty)
    }

    @Test func mergedIntoLocalMainWithoutRemoteIsPreserved() async throws {
        let t = try await TestRepo.make(withRemote: false)
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        try await t.commit(in: wt, file: "a.txt")
        try await t.git(t.main, ["merge", "--ff-only", "feat"])
        let facts = await collector().facts(for: try await worktree(t, path: wt, branch: "feat"))
        #expect(facts.unpreservedCommitCount == 0)
        #expect(facts.inDefaultBranch)
    }

    @Test func pushedWithoutUpstreamStillCountsAsPushed() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        try await t.commit(in: wt, file: "a.txt")
        try await t.git(wt, ["push", "origin", "feat"])
        let facts = await collector().facts(for: try await worktree(t, path: wt, branch: "feat"))
        #expect(facts.branchPushed)
    }

    @Test func statusReadableReportsWhetherGitStatusWorked() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        let w = try await worktree(t, path: wt, branch: "feat")
        #expect(await collector().collect(for: w).statusReadable)
        let index = try await t.git(wt, ["rev-parse", "--git-path", "index"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let indexURL = index.hasPrefix("/") ? URL(fileURLWithPath: index) : wt.appendingPathComponent(index)
        try "garbage".write(to: indexURL, atomically: true, encoding: .utf8)
        let c = await collector().collect(for: w)
        #expect(!c.statusReadable)
        #expect(c.facts.changedCount == 1)
    }
}
