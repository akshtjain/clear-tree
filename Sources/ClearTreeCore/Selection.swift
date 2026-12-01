import Foundation

/// Whether a worktree may be part of a bulk delete. `keep` never is.
public func isBulkSelectable(_ report: WorktreeReport) -> Bool {
    report.assessment.verdict != .keep
}

/// The set of worktrees (by standardized path) the user has ticked.
public struct Selection: Sendable, Hashable {
    public var paths: Set<URL>

    public init(paths: Set<URL> = []) {
        self.paths = paths
    }

    /// Paths of every worktree whose verdict is safe.
    public static func allSafe(_ reports: [WorktreeReport]) -> Set<URL> {
        Set(reports.filter { $0.assessment.verdict == .safe }.map { $0.worktree.path.standardizedFileURL })
    }

    /// Sum of the known sizes of selected paths; paths without a size count as zero.
    public func totalBytes(sizes: [URL: Int64]) -> Int64 {
        paths.reduce(into: Int64(0)) { $0 += sizes[$1] ?? 0 }
    }

    /// True when any selected worktree is a review (needs a second confirmation).
    public func requiresSecondConfirmation(_ reports: [WorktreeReport]) -> Bool {
        reports.contains { paths.contains($0.worktree.path.standardizedFileURL) && $0.assessment.verdict == .review }
    }

    /// The removal options a confirmed delete uses for one worktree, or nil when the
    /// worktree can't be deleted this way: the main checkout or a hard block always,
    /// and a Keep item unless it was confirmed on its own (`single`).
    ///
    /// - Safe: never an override.
    /// - Review with new or worth-keeping files: rescued when `rescue`, otherwise the
    ///   person's "Delete anyway" is the override.
    /// - Keep (single only): an override, unlocking a locked worktree.
    public static func options(for report: WorktreeReport, rescue: Bool,
                               deleteMergedBranch: Bool, single: Bool) -> RemovalOptions? {
        if report.worktree.isMain || report.assessment.reasons.contains(where: \.isHardBlock) { return nil }
        let loose = hasLooseFiles(report)
        switch report.assessment.verdict {
        case .safe:
            return RemovalOptions(deleteMergedBranch: deleteMergedBranch)
        case .review:
            return RemovalOptions(rescueUntracked: loose && rescue, allowOverride: loose && !rescue,
                                  deleteMergedBranch: deleteMergedBranch)
        case .keep:
            guard single else { return nil }
            return RemovalOptions(rescueUntracked: loose && rescue, allowOverride: true,
                                  deleteMergedBranch: deleteMergedBranch, unlock: report.worktree.isLocked)
        }
    }

    /// True when the worktree holds new or worth-keeping ignored files that a delete would lose.
    public static func hasLooseFiles(_ report: WorktreeReport) -> Bool {
        !report.untracked.isEmpty || !report.precious.isEmpty
            || report.facts.untrackedCount > 0 || report.facts.preciousIgnoredCount > 0
    }

    /// Selected worktrees marked keep: excluded from bulk delete.
    public func blocked(_ reports: [WorktreeReport]) -> [WorktreeReport] {
        reports.filter { paths.contains($0.worktree.path.standardizedFileURL) && $0.assessment.verdict == .keep }
    }
}
