import Foundation
import Testing
@testable import ClearTreeCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func hours(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }

private func clean(_ edit: (inout WorktreeFacts) -> Void = { _ in }) -> WorktreeFacts {
    var f = WorktreeFacts(
        isMain: false, isLocked: false, changedCount: 0, untrackedCount: 0,
        preciousIgnoredCount: 0, hasRemote: true, defaultBranch: "origin/main",
        inDefaultBranch: true, remoteBranchesContainingHead: [], coveredByMergedPR: nil,
        unpreservedCommitCount: 0, branchPushed: false, lastActivity: hours(240),
        lastFetch: hours(24), runningProcess: nil)
    edit(&f)
    return f
}

private func assess(_ edit: (inout WorktreeFacts) -> Void = { _ in }) -> Assessment {
    VerdictEngine.assess(clean(edit), now: now)
}

@Test func cleanMergedIsSafe() {
    let a = assess()
    #expect(a.verdict == .safe)
    #expect(a.reasons.contains(.mergedIntoDefault(branch: "origin/main")))
}

@Test func squashMergedDeletedBranchIsSafe() {
    let a = assess { $0.inDefaultBranch = false; $0.coveredByMergedPR = true; $0.unpreservedCommitCount = 3 }
    #expect(a.verdict == .safe)
    #expect(a.reasons == [.mergedPullRequest])
}

@Test func commitAfterMergedPRIsKeep() {
    let a = assess { $0.inDefaultBranch = false; $0.coveredByMergedPR = false; $0.unpreservedCommitCount = 1 }
    #expect(a.verdict == .keep)
    #expect(a.reasons.contains(.unpreservedCommits(count: 1)))
}

@Test func remoteBranchPreservesAndIsListed() {
    let a = assess { $0.inDefaultBranch = false; $0.remoteBranchesContainingHead = ["origin/feat"]; $0.unpreservedCommitCount = 2 }
    #expect(a.verdict == .safe)
    #expect(a.reasons == [.onRemoteBranch("origin/feat")])
}

@Test func uncommittedIsKeep() {
    #expect(assess { $0.changedCount = 2 }.verdict == .keep)
}

@Test func lockedIsKeep() {
    let a = assess { $0.isLocked = true }
    #expect(a.verdict == .keep)
    #expect(a.reasons.contains(.locked))
}

@Test func mainIsKeepAndHardBlock() {
    let a = assess { $0.isMain = true }
    #expect(a.verdict == .keep)
    #expect(a.reasons.contains { $0.isHardBlock })
}

@Test func runningProcessIsKeepAndHardBlock() {
    let a = assess { $0.runningProcess = ProcessRef(name: "claude", pid: 42) }
    #expect(a.verdict == .keep)
    #expect(a.reasons.contains(.runningProcess(name: "claude", pid: 42)))
    #expect(a.reasons.contains { $0.isHardBlock })
}

@Test func untrackedIsReview() {
    #expect(assess { $0.untrackedCount = 1 }.verdict == .review)
}

@Test func preciousIgnoredIsReview() {
    let a = assess { $0.preciousIgnoredCount = 1 }
    #expect(a.verdict == .review)
    #expect(a.reasons.contains(.preciousIgnoredFiles(count: 1)))
}

@Test func pushedButNotMergedIsReview() {
    let a = assess { $0.inDefaultBranch = false; $0.branchPushed = true; $0.coveredByMergedPR = false
        $0.remoteBranchesContainingHead = ["origin/feat"] }
    #expect(a.verdict == .review)
    #expect(a.reasons.contains(.pushedNotMerged))
}

@Test func ghUnavailableIsMergeNotConfirmed() {
    let a = assess { $0.inDefaultBranch = false; $0.branchPushed = true; $0.coveredByMergedPR = nil
        $0.remoteBranchesContainingHead = ["origin/feat"] }
    #expect(a.verdict == .review)
    #expect(a.reasons.contains(.mergeNotConfirmed))
}

@Test func recentIsReview() {
    let a = assess { $0.lastActivity = hours(47) }
    #expect(a.verdict == .review)
    #expect(a.reasons.contains(.recentActivity(hours(47))))
}

@Test func fortyNineHoursIsNotRecent() {
    #expect(assess { $0.lastActivity = hours(49) }.verdict == .safe)
}

@Test func staleFetchIsReview() {
    let a = assess { $0.lastFetch = hours(8 * 24) }
    #expect(a.verdict == .review)
    #expect(a.reasons.contains(.staleRemote(lastFetch: hours(8 * 24))))
}

@Test func neverFetchedIsStale() {
    #expect(assess { $0.lastFetch = nil }.reasons.contains(.staleRemote(lastFetch: nil)))
}

@Test func noRemoteIsReview() {
    let a = assess { $0.hasRemote = false; $0.lastFetch = nil }
    #expect(a.verdict == .review)
    #expect(a.reasons == [.noRemote])
}

@Test func keepWinsOverReview() {
    let a = assess { $0.changedCount = 1; $0.untrackedCount = 2 }
    #expect(a.verdict == .keep)
    #expect(a.reasons == [.uncommittedChanges(count: 1), .untrackedFiles(count: 2)])
}

@Test func safeDefaultsBranchNameToMain() {
    let a = assess { $0.defaultBranch = nil }
    #expect(a.reasons == [.mergedIntoDefault(branch: "main")])
}
