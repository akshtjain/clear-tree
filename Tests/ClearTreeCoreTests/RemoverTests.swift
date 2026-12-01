import Testing
import Foundation
@testable import ClearTreeCore

@Suite struct RemoverTests {
    /// A report as the scanner would build it, from the live state of the worktree.
    func report(_ t: TestRepo, path: URL, branch: String?, isMain: Bool = false) async throws -> WorktreeReport {
        let record = try #require(try await Git(repo: t.main).worktreeList().first {
            Discovery.key($0.path) == Discovery.key(path)
        })
        let wt = Worktree(path: record.path, repo: Repo(url: t.main), branch: branch, head: record.head,
                          isMain: isMain, isLocked: record.isLocked, isPrunable: false, agent: .other)
        let c = await FactCollector(prLookup: FakePRLookup(shas: nil), processes: [], now: Date()).collect(for: wt)
        return WorktreeReport(worktree: wt, facts: c.facts, assessment: VerdictEngine.assess(c.facts, now: Date()),
                              untracked: c.untracked, changed: c.changed, precious: c.precious)
    }

    func remover(home: URL, processes: [ProcessCwd]? = [], gitPath: String = "git",
                 trash: @escaping @Sendable (URL) throws -> Void = { _ in }) -> Remover {
        Remover(home: home, gitPath: gitPath, prLookup: FakePRLookup(shas: nil),
                processProvider: { processes }, trash: trash)
    }

    func options(rescue: Bool = false, override: Bool = false, deleteBranch: Bool = false,
                 unlock: Bool = false) -> RemovalOptions {
        RemovalOptions(rescueUntracked: rescue, allowOverride: override,
                       deleteMergedBranch: deleteBranch, unlock: unlock)
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func listed(_ t: TestRepo, _ path: URL) async throws -> Bool {
        try await Git(repo: t.main).worktreeList().contains { Discovery.key($0.path) == Discovery.key(path) }
    }

    /// A worktree whose branch is merged into origin/main.
    func mergedWorktree(_ t: TestRepo, name: String = "wt", branch: String = "feature") async throws -> URL {
        let wt = try await t.addWorktree(name: name, branch: branch)
        try await t.commit(in: wt, file: "a.txt")
        try await t.push(branch: branch, from: wt)
        try await t.git(t.main, ["merge", "--ff-only", branch])
        try await t.git(t.main, ["push", "origin", "main"])
        return wt
    }

    func home(_ t: TestRepo) throws -> URL {
        let h = t.root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: h, withIntermediateDirectories: true)
        return h
    }

    @Test func removesSafeWorktreeAndKeepsBranch() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        let r = try await report(t, path: wt, branch: "feature")
        let outcome = try await remover(home: try home(t)).remove(r, options: options())
        #expect(!exists(wt))
        #expect(try await !listed(t, wt))
        #expect(!(try await t.git(t.main, ["branch", "--list", "feature"])).isEmpty)
        #expect(outcome.branchDeleted == false)
        #expect(outcome.rescuedTo == nil)
    }

    @Test func removingAWorktreeLeavesOtherMissingEntriesAlone() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        // Another worktree whose folder is missing, for example on a drive that isn't connected.
        let away = try await t.addWorktree(name: "away", branch: "away")
        try FileManager.default.removeItem(at: away)
        let r = try await report(t, path: wt, branch: "feature")
        _ = try await remover(home: try home(t)).remove(r, options: options())
        #expect(try await !listed(t, wt))
        #expect(try await listed(t, away))
    }

    @Test func refusesMainWorktree() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let r = try await report(t, path: t.main, branch: "main", isMain: true)
        await #expect(throws: RemovalError.hardBlocked(.mainWorktree)) {
            try await remover(home: try home(t)).remove(r, options: options(override: true, unlock: true))
        }
        #expect(exists(t.main))
    }

    @Test func refusesFirstListedWorktreeEvenIfReportSaysOtherwise() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let r = try await report(t, path: t.main, branch: "main", isMain: false)
        await #expect(throws: RemovalError.hardBlocked(.mainWorktree)) {
            try await remover(home: try home(t)).remove(r, options: options(override: true))
        }
        #expect(exists(t.main))
    }

    @Test func refusesRunningProcess() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try FileManager.default.createDirectory(at: wt.appendingPathComponent("src"), withIntermediateDirectories: true)
        let r = try await report(t, path: wt, branch: "feature")
        let live = [ProcessCwd(pid: 4242, name: "claude", path: wt.appendingPathComponent("src"))]
        await #expect(throws: RemovalError.hardBlocked(.runningProcess(name: "claude", pid: 4242))) {
            try await remover(home: try home(t), processes: live)
                .remove(r, options: options(override: true, unlock: true))
        }
        #expect(exists(wt))
    }

    @Test func refusesWhenProcessesCannotBeChecked() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        let r = try await report(t, path: wt, branch: "feature")
        await #expect(throws: RemovalError.cannotCheckProcesses) {
            try await remover(home: try home(t), processes: nil).remove(r, options: options(override: true))
        }
        #expect(exists(wt))
    }

    @Test func keepNeedsOverride() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try t.write("a.txt", "edited\n", in: wt)
        let r = try await report(t, path: wt, branch: "feature")
        await #expect(throws: RemovalError.needsOverride([.uncommittedChanges(count: 1)])) {
            try await remover(home: try home(t)).remove(r, options: options())
        }
        #expect(exists(wt))
        _ = try await remover(home: try home(t)).remove(r, options: options(override: true))
        #expect(!exists(wt))
    }

    @Test func freshFactsDecideNotThePassedReport() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        let r = try await report(t, path: wt, branch: "feature")
        try await t.commit(in: wt, file: "late.txt")  // work added after the scan
        await #expect(throws: RemovalError.needsOverride([.unpreservedCommits(count: 1)])) {
            try await remover(home: try home(t)).remove(r, options: options())
        }
        #expect(exists(wt))
    }

    @Test func lockedNeedsUnlock() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try await t.git(t.main, ["worktree", "lock", wt.path])
        let r = try await report(t, path: wt, branch: "feature")
        await #expect(throws: RemovalError.needsOverride([.locked])) {
            try await remover(home: try home(t)).remove(r, options: options())
        }
        await #expect(throws: RemovalError.locked) {
            try await remover(home: try home(t)).remove(r, options: options(override: true))
        }
        #expect(exists(wt))
        _ = try await remover(home: try home(t)).remove(r, options: options(override: true, unlock: true))
        #expect(!exists(wt))
        #expect(try await !listed(t, wt))
    }

    @Test func untrackedFilesNeedRescueOrOverride() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try t.write("scratch.md", in: wt)
        let r = try await report(t, path: wt, branch: "feature")
        #expect(r.assessment.verdict == .review)
        await #expect(throws: RemovalError.needsOverride([.untrackedFiles(count: 1)])) {
            try await remover(home: try home(t)).remove(r, options: options())
        }
        #expect(exists(wt.appendingPathComponent("scratch.md")))
    }

    @Test func rescueCopiesFilesWithSpaces() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t, name: "my wt")
        let exclude = try await t.git(t.main, ["rev-parse", "--git-path", "info/exclude"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try ".env\n".write(to: t.main.appendingPathComponent(exclude), atomically: true, encoding: .utf8)
        try t.write("my notes/a b.md", "notes\n", in: wt)
        try t.write(".env", "SECRET=1\n", in: wt)
        let h = try home(t)
        // An earlier rescue of the same worktree is never overwritten.
        let first = h.appendingPathComponent("ClearTree Rescue/main/my wt")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)

        let r = try await report(t, path: wt, branch: "feature")
        let outcome = try await remover(home: h).remove(r, options: options(rescue: true))
        let dest = h.appendingPathComponent("ClearTree Rescue/main/my wt 2")
        #expect(outcome.rescuedTo?.standardizedFileURL.path == dest.standardizedFileURL.path)
        #expect(try String(contentsOf: dest.appendingPathComponent("my notes/a b.md"), encoding: .utf8) == "notes\n")
        #expect(try String(contentsOf: dest.appendingPathComponent(".env"), encoding: .utf8) == "SECRET=1\n")
        #expect(!exists(wt))
        #expect(try await !listed(t, wt))
    }

    @Test func rescueCopiesIgnoredDirectories() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        let exclude = try await t.git(t.main, ["rev-parse", "--git-path", "info/exclude"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try ".claude/\n".write(to: t.main.appendingPathComponent(exclude), atomically: true, encoding: .utf8)
        try t.write(".claude/plans/p.md", "plan\n", in: wt)
        let h = try home(t)
        let r = try await report(t, path: wt, branch: "feature")
        let outcome = try await remover(home: h).remove(r, options: options(rescue: true))
        let dest = try #require(outcome.rescuedTo)
        #expect(try String(contentsOf: dest.appendingPathComponent(".claude/plans/p.md"), encoding: .utf8) == "plan\n")
        #expect(!exists(wt))
    }

    @Test func failedRescueRemovesNothing() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try t.write("scratch.md", in: wt)
        let h = try home(t)
        // A plain file where the rescue folder must go makes every copy fail.
        try "x".write(to: h.appendingPathComponent("ClearTree Rescue"), atomically: true, encoding: .utf8)
        let r = try await report(t, path: wt, branch: "feature")
        await #expect(throws: (any Error).self) {
            try await remover(home: h).remove(r, options: options(rescue: true))
        }
        #expect(exists(wt.appendingPathComponent("scratch.md")))
        #expect(try await listed(t, wt))
    }

    @Test func deletesMergedBranchWhenAsked() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        let r = try await report(t, path: wt, branch: "feature")
        let outcome = try await remover(home: try home(t)).remove(r, options: options(deleteBranch: true))
        #expect(outcome.branchDeleted)
        #expect(try await t.git(t.main, ["branch", "--list", "feature"]).isEmpty)
    }

    @Test func keepsUnmergedBranchEvenWhenAsked() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feature")
        try await t.commit(in: wt, file: "a.txt")
        try await t.push(branch: "feature", from: wt)
        let r = try await report(t, path: wt, branch: "feature")
        let outcome = try await remover(home: try home(t)).remove(r, options: options(deleteBranch: true))
        #expect(!outcome.branchDeleted)
        #expect(!exists(wt))
        #expect(!(try await t.git(t.main, ["branch", "--list", "feature"])).isEmpty)
    }

    @Test func orphanFolderGoesToTrash() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let folder = t.root.appendingPathComponent("leftover")
        try t.write("notes.txt", in: folder)
        let bin = t.root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let r = remover(home: try home(t)) { url in
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        try await r.remove(Orphan(path: folder, kind: .unregisteredFolder, agent: .claudeCode, repo: nil))
        #expect(!exists(folder))
        #expect(exists(bin.appendingPathComponent("leftover/notes.txt")))
    }

    @Test func orphanWithNestedRepoIsRefused() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let folder = t.root.appendingPathComponent("leftover")
        try t.write("a/b/.git", "gitdir: /elsewhere\n", in: folder)
        let r = remover(home: try home(t)) { _ in Issue.record("must not trash") }
        await #expect(throws: RemovalError.notAnOrphan) {
            try await r.remove(Orphan(path: folder, kind: .emptyShell, agent: .claudeCode, repo: nil))
        }
        await #expect(throws: RemovalError.notAnOrphan) {
            try await r.remove(Orphan(path: t.main, kind: .unregisteredFolder, agent: .other, repo: nil))
        }
        #expect(exists(folder))
    }

    @Test func orphanWithRunningProcessIsRefused() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let folder = t.root.appendingPathComponent("leftover")
        try t.write("x.txt", in: folder)
        let live = [ProcessCwd(pid: 7, name: "zsh", path: folder)]
        let r = remover(home: try home(t), processes: live) { _ in Issue.record("must not trash") }
        await #expect(throws: RemovalError.hardBlocked(.runningProcess(name: "zsh", pid: 7))) {
            try await r.remove(Orphan(path: folder, kind: .unregisteredFolder, agent: .other, repo: nil))
        }
    }

    @Test func prunableEntryIsPruned() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "gone", branch: "gone")
        try FileManager.default.removeItem(at: wt)
        let r = remover(home: try home(t))
        await #expect(throws: RemovalError.notAnOrphan) {
            try await r.remove(Orphan(path: wt, kind: .prunableEntry, agent: .other, repo: nil))
        }
        try await r.remove(Orphan(path: wt, kind: .prunableEntry, agent: .other, repo: Repo(url: t.main)))
        #expect(try await !listed(t, wt))
    }

    // MARK: Fix round 1

    @Test func unreadableStatusIsRefused() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        let r = try await report(t, path: wt, branch: "feature")
        let index = try await t.git(wt, ["rev-parse", "--git-path", "index"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let indexURL = index.hasPrefix("/") ? URL(fileURLWithPath: index) : wt.appendingPathComponent(index)
        try "garbage".write(to: indexURL, atomically: true, encoding: .utf8)
        try t.write("unlisted.txt", in: wt)
        await #expect(throws: RemovalError.gitFailed("Couldn't read this worktree's status")) {
            try await remover(home: try home(t)).remove(r, options: options(rescue: true, override: true))
        }
        #expect(exists(wt.appendingPathComponent("unlisted.txt")))
    }

    @Test func overrideDoesNotCoverANewCommit() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try t.write("a.txt", "edited\n", in: wt)
        let r = try await report(t, path: wt, branch: "feature")
        try await t.commit(in: wt, file: "late.txt")
        await #expect(throws: RemovalError.needsOverride([.uncommittedChanges(count: 1), .unpreservedCommits(count: 1)])) {
            try await remover(home: try home(t)).remove(r, options: options(override: true))
        }
        #expect(exists(wt))
    }

    @Test func overrideDoesNotCoverAReplacedCommitWithTheSameCount() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feature")
        try await t.commit(in: wt, file: "first.txt")
        let r = try await report(t, path: wt, branch: "feature")
        #expect(r.assessment.reasons.contains(.unpreservedCommits(count: 1)))
        try await t.git(wt, ["reset", "--hard", "HEAD~1"])
        try await t.commit(in: wt, file: "second.txt")  // still one commit, a different one
        await #expect(throws: RemovalError.needsOverride([.unpreservedCommits(count: 1)])) {
            try await remover(home: try home(t)).remove(r, options: options(override: true))
        }
        #expect(exists(wt.appendingPathComponent("second.txt")))
    }

    @Test func overrideDoesNotCoverANewUntrackedFile() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try t.write("scratch.md", in: wt)
        let r = try await report(t, path: wt, branch: "feature")
        try t.write("later.md", in: wt)
        await #expect(throws: RemovalError.needsOverride([.untrackedFiles(count: 2)])) {
            try await remover(home: try home(t)).remove(r, options: options(override: true))
        }
        #expect(exists(wt.appendingPathComponent("later.md")))
    }

    @Test func overrideDoesNotCoverADifferentChangedFile() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try t.write("a.txt", "edited\n", in: wt)
        let r = try await report(t, path: wt, branch: "feature")
        try await t.git(wt, ["checkout", "--", "a.txt"])
        try t.write("README.md", "edited\n", in: wt)  // same count, different file
        await #expect(throws: RemovalError.needsOverride([.uncommittedChanges(count: 1)])) {
            try await remover(home: try home(t)).remove(r, options: options(override: true))
        }
        #expect(exists(wt))
    }

    @Test func overrideWorksWhenNothingChanged() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try t.write("scratch.md", in: wt)
        try t.write("a.txt", "edited\n", in: wt)
        let r = try await report(t, path: wt, branch: "feature")
        _ = try await remover(home: try home(t)).remove(r, options: options(override: true))
        #expect(!exists(wt))
        #expect(try await !listed(t, wt))
    }

    @Test func failedRemoveRelocksWorktree() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        try await t.git(t.main, ["worktree", "lock", wt.path])
        let r = try await report(t, path: wt, branch: "feature")
        // A git that refuses `worktree remove` and passes everything else through.
        let fake = t.root.appendingPathComponent("fakegit")
        try """
        #!/bin/sh
        for a in "$@"; do [ "$a" = remove ] && { echo "refused" >&2; exit 1; }; done
        exec git "$@"
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        await #expect(throws: RemovalError.self) {
            try await remover(home: try home(t), gitPath: fake.path)
                .remove(r, options: options(override: true, unlock: true))
        }
        let record = try #require(try await Git(repo: t.main).worktreeList().first {
            Discovery.key($0.path) == Discovery.key(wt)
        })
        #expect(record.isLocked)
    }

    @Test func slowGitRemoveReportsCalmly() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await mergedWorktree(t)
        let r = try await report(t, path: wt, branch: "feature")
        // A git that hangs on `worktree remove` and passes everything else through.
        let fake = t.root.appendingPathComponent("slowgit")
        try """
        #!/bin/sh
        for a in "$@"; do [ "$a" = remove ] && exec sleep 30; done
        exec git "$@"
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let slow = Remover(home: try home(t), gitPath: fake.path, prLookup: FakePRLookup(shas: nil),
                           processProvider: { [] }, gitTimeout: .milliseconds(500))
        await #expect(throws: RemovalError.gitFailed(Remover.gitTookTooLong)) {
            try await slow.remove(r, options: options())
        }
    }

    @Test func gitTimeoutDefaultsToThirtyMinutes() {
        #expect(Git.longTimeout == .seconds(30 * 60))
        #expect(Remover.gitTookTooLong == "git took too long to remove this worktree. Nothing else was changed; check it in Finder.")
    }

    @Test func worktreeWithPopulatedSubmoduleIsRefused() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        _ = try await t.addSubmodule()
        try await t.git(t.main, ["push", "origin", "main"])
        let wt = try await mergedWorktree(t)
        try await t.git(wt, ["-c", "protocol.file.allow=always", "submodule", "update", "--init"])
        let r = try await report(t, path: wt, branch: "feature")
        await #expect(throws: RemovalError.gitFailed(Remover.hasSubmodules)) {
            try await remover(home: try home(t)).remove(r, options: options(override: true))
        }
        #expect(exists(wt.appendingPathComponent("sub/lib.txt")))
        #expect(Remover.hasSubmodules == "This worktree has submodules. Clear Tree leaves it for you to remove by hand so no submodule work is lost.")
    }

    @Test func staleGitlinkFolderIsTrashed() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let folder = t.root.appendingPathComponent("stale")
        try t.write(".git", "gitdir: \(t.root.path)/gone/.git/worktrees/stale\n", in: folder)
        try t.write("notes.txt", in: folder)
        let bin = t.root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let r = remover(home: try home(t)) { url in
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        try await r.remove(Orphan(path: folder, kind: .unregisteredFolder, agent: .claudeCode, repo: nil))
        #expect(!exists(folder))
    }

    @Test func liveGitlinkFolderIsRefused() async throws {
        let t = try await TestRepo.make()
        defer { t.cleanup() }
        let wt = try await t.addWorktree(name: "wt", branch: "feature")
        let r = remover(home: try home(t)) { _ in Issue.record("must not trash") }
        await #expect(throws: RemovalError.notAnOrphan) {
            try await r.remove(Orphan(path: wt, kind: .unregisteredFolder, agent: .other, repo: nil))
        }
    }
}
