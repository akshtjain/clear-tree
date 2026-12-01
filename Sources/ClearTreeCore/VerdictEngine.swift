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
        let onRemote = f.branchPushed || !f.remoteBranchesContainingHead.isEmpty
        if onRemote && !f.inDefaultBranch && f.coveredByMergedPR != true {
            review.append(f.coveredByMergedPR == nil ? .mergeNotConfirmed : .pushedNotMerged)
        }
        if let last = f.lastActivity, now.timeIntervalSince(last) < recentWindow {
            review.append(.recentActivity(last))
        }
        if f.hasRemote {
            if let fetched = f.lastFetch {
                if now.timeIntervalSince(fetched) > staleWindow { review.append(.staleRemote(lastFetch: fetched)) }
            } else {
                review.append(.staleRemote(lastFetch: nil))
            }
        } else {
            review.append(.noRemote)
        }

        var positive: [Reason] = []
        if f.inDefaultBranch { positive.append(.mergedIntoDefault(branch: f.defaultBranch ?? "main")) }
        if f.coveredByMergedPR == true { positive.append(.mergedPullRequest) }
        if let first = f.remoteBranchesContainingHead.first { positive.append(.onRemoteBranch(first)) }

        // Safe needs proof the work is merged; a remote branch alone is not proof.
        let proven = f.inDefaultBranch || f.coveredByMergedPR == true
        if keep.isEmpty && review.isEmpty && !proven { review.append(.preservationUnconfirmed) }

        let verdict: Verdict = !keep.isEmpty ? .keep : (!review.isEmpty ? .review : .safe)
        return Assessment(verdict: verdict, reasons: keep + review + positive)
    }
}
