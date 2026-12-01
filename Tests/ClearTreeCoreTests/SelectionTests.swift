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
