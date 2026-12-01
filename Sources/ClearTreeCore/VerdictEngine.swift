import Foundation

/// Pure function from collected facts to a verdict with reasons.
/// Reasons are ordered: Keep, then Review, then the positive Safe reasons.
public enum VerdictEngine {
    static let recentWindow: TimeInterval = 48 * 3600
    static let staleWindow: TimeInterval = 7 * 24 * 3600

    public static func assess(_ f: WorktreeFacts, now: Date) -> Assessment {
        let preserved = f.inDefaultBranch
            || !f.remoteBranchesContainingHead.isEmpty
            || f.coveredByMergedPR == true

        var keep: [Reason] = []
        if f.isMain { keep.append(.mainWorktree) }
        if let p = f.runningProcess { keep.append(.runningProcess(name: p.name, pid: p.pid)) }
        if f.changedCount > 0 { keep.append(.uncommittedChanges(count: f.changedCount)) }
        if !preserved && f.unpreservedCommitCount > 0 {
            keep.append(.unpreservedCommits(count: f.unpreservedCommitCount))
        }
        if f.isLocked { keep.append(.locked) }

        var review: [Reason] = []
        if f.untrackedCount > 0 { review.append(.untrackedFiles(count: f.untrackedCount)) }
        if f.preciousIgnoredCount > 0 { review.append(.preciousIgnoredFiles(count: f.preciousIgnoredCount)) }
        if f.branchPushed && !f.inDefaultBranch && f.coveredByMergedPR != true {
            review.append(f.coveredByMergedPR == nil ? .mergeNotConfirmed : .pushedNotMerged)
        }
        if let last = f.lastActivity, now.timeIntervalSince(last) < recentWindow {
            review.append(.recentActivity(last))
        }
        if f.hasRemote {
            if f.lastFetch == nil || now.timeIntervalSince(f.lastFetch!) > staleWindow {
                review.append(.staleRemote(lastFetch: f.lastFetch))
            }
        } else {
            review.append(.noRemote)
        }

        if !keep.isEmpty { return Assessment(verdict: .keep, reasons: keep + review) }
        if !review.isEmpty { return Assessment(verdict: .review, reasons: review) }

        var positive: [Reason] = []
        if f.inDefaultBranch { positive.append(.mergedIntoDefault(branch: f.defaultBranch ?? "main")) }
        if f.coveredByMergedPR == true { positive.append(.mergedPullRequest) }
        if let first = f.remoteBranchesContainingHead.first { positive.append(.onRemoteBranch(first)) }
        return Assessment(verdict: .safe, reasons: positive)
    }
}
