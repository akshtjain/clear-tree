import Foundation
import Testing
@testable import ClearTreeCore

private func report(_ name: String, _ verdict: Verdict) -> WorktreeReport {
    let repo = Repo(url: URL(fileURLWithPath: "/tmp/repo"))
    let wt = Worktree(path: URL(fileURLWithPath: "/tmp/wt/\(name)"), repo: repo, branch: name, head: "abc",
                      isMain: false, isLocked: false, isPrunable: false, agent: .other)
    let facts = WorktreeFacts(
        isMain: false, isLocked: false, changedCount: 0, untrackedCount: 0,
        preciousIgnoredCount: 0, hasRemote: true, defaultBranch: "origin/main",
        inDefaultBranch: true, remoteBranchesContainingHead: [], coveredByMergedPR: nil,
        unpreservedCommitCount: 0, branchPushed: false, lastActivity: nil,
        lastFetch: nil, runningProcess: nil)
    return WorktreeReport(worktree: wt, facts: facts, assessment: Assessment(verdict: verdict, reasons: []),
                          untracked: [], changed: [], precious: [])
}

@Test func allSafeSelectsOnlySafe() {
    let rs = [report("a", .safe), report("b", .review), report("c", .keep), report("d", .safe)]
    let paths = Selection.allSafe(rs)
    #expect(paths == [rs[0].worktree.path.standardizedFileURL, rs[3].worktree.path.standardizedFileURL])
}

@Test func bulkExcludesKeep() {
    let rs = [report("a", .safe), report("b", .keep)]
    let sel = Selection(paths: Set(rs.map { $0.worktree.path.standardizedFileURL }))
    #expect(sel.blocked(rs).map(\.worktree.path) == [rs[1].worktree.path])
    #expect(isBulkSelectable(rs[0]))
    #expect(!isBulkSelectable(rs[1]))
}

@Test func reviewNeedsSecondConfirmation() {
    let rs = [report("a", .safe), report("b", .review)]
    let both = Selection(paths: Set(rs.map { $0.worktree.path.standardizedFileURL }))
    #expect(both.requiresSecondConfirmation(rs))
    #expect(!Selection(paths: [rs[0].worktree.path.standardizedFileURL]).requiresSecondConfirmation(rs))
}

@Test func totalBytesSumsKnownSizes() {
    let a = URL(fileURLWithPath: "/tmp/wt/a"), b = URL(fileURLWithPath: "/tmp/wt/b")
    let sel = Selection(paths: [a, b, URL(fileURLWithPath: "/tmp/wt/unknown")])
    #expect(sel.totalBytes(sizes: [a: 100, b: 50, URL(fileURLWithPath: "/tmp/other"): 999]) == 150)
}

@Test func reviewIsBulkSelectable() {
    #expect(isBulkSelectable(report("r", .review)))
}

@Test func blockedOnEmptySelectionIsEmpty() {
    #expect(Selection().blocked([report("k", .keep), report("s", .safe)]).isEmpty)
}

// MARK: Removal options

private func optionsReport(_ verdict: Verdict, untracked: [String] = [], locked: Bool = false,
                           main: Bool = false, reasons: [Reason] = []) -> WorktreeReport {
    let base = report("o", verdict)
    let wt = Worktree(path: base.worktree.path, repo: base.worktree.repo, branch: "o", head: "abc",
                      isMain: main, isLocked: locked, isPrunable: false, agent: .other)
    var facts = base.facts
    facts.untrackedCount = untracked.count
    facts.isLocked = locked
    facts.isMain = main
    return WorktreeReport(worktree: wt, facts: facts, assessment: Assessment(verdict: verdict, reasons: reasons),
                          untracked: untracked, changed: [], precious: [])
}

@Test(arguments: [true, false], [true, false])
func safeNeverGetsOverride(rescue: Bool, single: Bool) throws {
    let o = try #require(Selection.options(for: optionsReport(.safe), rescue: rescue,
                                           deleteMergedBranch: true, single: single))
    #expect(!o.allowOverride)
    #expect(!o.rescueUntracked)
    #expect(!o.unlock)
    #expect(o.deleteMergedBranch)
}

@Test func reviewWithRescueRescuesWithoutOverride() throws {
    let o = try #require(Selection.options(for: optionsReport(.review, untracked: ["notes.md"]),
                                           rescue: true, deleteMergedBranch: false, single: false))
    #expect(o.rescueUntracked)
    #expect(!o.allowOverride)
}

@Test func reviewWithoutRescueIsAnOverride() throws {
    let o = try #require(Selection.options(for: optionsReport(.review, untracked: ["notes.md"]),
                                           rescue: false, deleteMergedBranch: false, single: false))
    #expect(!o.rescueUntracked)
    #expect(o.allowOverride)
}

@Test func reviewWithNothingLooseNeedsNoOverride() throws {
    let o = try #require(Selection.options(for: optionsReport(.review, reasons: [.pushedNotMerged]),
                                           rescue: false, deleteMergedBranch: false, single: false))
    #expect(!o.allowOverride)
    #expect(!o.rescueUntracked)
}

@Test func keepInBulkHasNoOptions() {
    #expect(Selection.options(for: optionsReport(.keep, reasons: [.uncommittedChanges(count: 1)]),
                              rescue: true, deleteMergedBranch: false, single: false) == nil)
}

@Test func keepAloneOverridesAndUnlocks() throws {
    let o = try #require(Selection.options(for: optionsReport(.keep, locked: true, reasons: [.locked]),
                                           rescue: true, deleteMergedBranch: false, single: true))
    #expect(o.allowOverride)
    #expect(o.unlock)
    #expect(!o.rescueUntracked)
}

@Test func mainCheckoutAndHardBlocksHaveNoOptions() {
    #expect(Selection.options(for: optionsReport(.keep, main: true, reasons: [.mainWorktree]),
                              rescue: true, deleteMergedBranch: false, single: true) == nil)
    let running = optionsReport(.keep, reasons: [.runningProcess(name: "claude", pid: 42)])
    #expect(Selection.options(for: running, rescue: true, deleteMergedBranch: false, single: true) == nil)
}
