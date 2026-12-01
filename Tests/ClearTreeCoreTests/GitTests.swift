import Foundation
import Testing
@testable import ClearTreeCore

@Test func worktreeListIncludesNewWorktree() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    let wt = try await t.addWorktree(name: "feature-wt", branch: "feature")
    let list = try await Git(repo: t.main).worktreeList()
    #expect(list.count == 2)
    let rec = try #require(list.first { $0.path.path == wt.path })
    #expect(rec.branch == "feature")
    #expect(!rec.isLocked && !rec.isPrunable && !rec.isBare)
}

@Test func statusCountsChangedUntrackedIgnored() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    try t.write(".gitignore", ".env\nnode_modules/\n", in: t.main)
    try await t.git(t.main, ["add", ".gitignore"])
    try await t.git(t.main, ["commit", "-m", "ignore"])
    try t.write("README.md", "changed\n", in: t.main)
    try t.write("notes.md", in: t.main)
    try t.write(".env", in: t.main)
    try t.write("node_modules/a/b.js", in: t.main)
    let s = try await Git(repo: t.main).status(at: t.main)
    #expect(s.changed.count == 1)
    #expect(s.untracked == ["notes.md"])
    #expect(s.ignored.contains(".env"))
    #expect(s.ignored.contains("node_modules/"))
}

@Test func defaultBranchIsOriginMain() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    #expect(await Git(repo: t.main).defaultBranch() == "origin/main")
}

@Test func defaultBranchWithoutRemoteFallsBackToMain() async throws {
    let t = try await TestRepo.make(withRemote: false); defer { t.cleanup() }
    #expect(await Git(repo: t.main).defaultBranch() == "main")
}

@Test func isAncestorAfterMerge() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    let wt = try await t.addWorktree(name: "feat", branch: "feat")
    try await t.commit(in: wt, file: "f.txt")
    let g = Git(repo: t.main)
    #expect(await g.isAncestor("feat", of: "main") == false)
    try await t.git(t.main, ["merge", "--no-ff", "feat", "-m", "merge"])
    #expect(await g.isAncestor("feat", of: "main") == true)
}

@Test func remoteBranchesContainingPushedCommit() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    let wt = try await t.addWorktree(name: "feat", branch: "feat")
    try await t.commit(in: wt, file: "f.txt")
    let sha = try await t.git(wt, ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
    let g = Git(repo: t.main)
    #expect(await g.remoteBranchesContaining(sha).isEmpty)
    try await t.push(branch: "feat", from: wt)
    #expect(await g.remoteBranchesContaining(sha).contains("origin/feat"))
    #expect(await g.remotes() == ["origin"])
    #expect(await g.lastCommitDate(at: wt) != nil)
}

@Test func gitHandlesPathWithSpaces() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    let wt = try await t.addWorktree(name: "my wt", branch: "spacey")
    try t.write("new.txt", in: wt)
    let g = Git(repo: t.main)
    let s = try await g.status(at: wt)
    #expect(s.untracked == ["new.txt"])
    let list = try await g.worktreeList()
    #expect(list.contains { $0.path.lastPathComponent == "my wt" })
}

@Test func removeWorktreePruneAndDeleteBranch() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    let wt = try await t.addWorktree(name: "gone", branch: "gone")
    let g = Git(repo: t.main)
    try await g.removeWorktree(wt, force: false)
    try await g.prune()
    try await g.deleteBranch("gone")
    #expect(try await g.worktreeList().count == 1)
}

@Test func shellReportsMissingExecutable() async {
    await #expect(throws: ShellError.executableNotFound("definitely-not-a-binary")) {
        try await Shell.run("definitely-not-a-binary", [])
    }
}

@Test func shellTimesOut() async {
    let start = ContinuousClock.now
    await #expect(throws: ShellError.self) {
        do { _ = try await Shell.run("sleep", ["5"], timeout: .milliseconds(200)) }
        catch let e as ShellError {
            guard case .timedOut = e else { Issue.record("wrong error \(e)"); throw e }
            throw e
        }
    }
    #expect(ContinuousClock.now - start < .seconds(3))
}

@Test func lockedWorktreeParsesIsLocked() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    let wt = try await t.addWorktree(name: "lk", branch: "lk")
    try await t.git(t.main, ["worktree", "lock", "--reason", "x", wt.path])
    let rec = try #require(try await Git(repo: t.main).worktreeList().first { $0.path.path == wt.path })
    #expect(rec.isLocked)
}

@Test func prunableWorktreeParsesIsPrunable() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    let wt = try await t.addWorktree(name: "pr", branch: "pr")
    try FileManager.default.removeItem(at: wt)
    let rec = try #require(try await Git(repo: t.main).worktreeList().first { $0.path.path == wt.path })
    #expect(rec.isPrunable)
}

@Test func renamedTrackedFileCountsAsOneChange() async throws {
    let t = try await TestRepo.make(); defer { t.cleanup() }
    try await t.git(t.main, ["mv", "README.md", "RENAMED.md"])
    let s = try await Git(repo: t.main).status(at: t.main)
    #expect(s.changed.count == 1)
}

@Test func shellHandlesLargeOutput() async throws {
    let r = try await Shell.run("sh", ["-c", "yes abcdefghij | head -c 300000"])
    #expect(r.stdout.count == 300000)
}

@Test func shellErrorsHaveCalmMessages() {
    #expect(ShellError.timedOut("git fetch --all --prune").userMessage
            == "This took too long, so Clear Tree stopped waiting. Nothing else was changed.")
    #expect(ShellError.executableNotFound("gh").userMessage == "Clear Tree couldn't find gh.")
}

@Test func dirtySubmoduleCountsEvenWhenConfiguredToBeIgnored() async throws {
    let t = try await TestRepo.make(withRemote: false)
    defer { t.cleanup() }
    let sub = try await t.addSubmodule()
    try await t.git(t.main, ["config", "submodule.sub.ignore", "all"])
    try t.write("lib.txt", "edited\n", in: sub)
    let status = try await Git(repo: t.main).status(at: t.main)
    #expect(status.changed == ["sub"])
}

@Test func populatedSubmodulesAreListed() async throws {
    let t = try await TestRepo.make(withRemote: false)
    defer { t.cleanup() }
    #expect(try await Git(repo: t.main).populatedSubmodules(at: t.main).isEmpty)
    _ = try await t.addSubmodule()
    #expect(try await Git(repo: t.main).populatedSubmodules(at: t.main) == ["sub"])
    let wt = try await t.addWorktree(name: "wt", branch: "feature")
    #expect(try await Git(repo: t.main).populatedSubmodules(at: wt).isEmpty)  // not initialised there
}
