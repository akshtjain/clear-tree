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

    /// Selected worktrees marked keep: excluded from bulk delete.
    public func blocked(_ reports: [WorktreeReport]) -> [WorktreeReport] {
        reports.filter { paths.contains($0.worktree.path.standardizedFileURL) && $0.assessment.verdict == .keep }
    }
}
