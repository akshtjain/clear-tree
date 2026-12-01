import Foundation

/// The JSON `cleartree scan --json` prints: plain paths, sizes inline.
public enum CLIJSON {
    struct RepoDTO: Encodable { let name: String; let path: String }

    struct WorktreeDTO: Encodable {
        let path: String
        let repo: RepoDTO
        let branch: String?
        let head: String
        let agent: String
        let isMain: Bool
        let isLocked: Bool
        let verdict: String
        let reasons: [String]
        let changed: [String]
        let untracked: [String]
        let precious: [String]
        let lastActivity: Date?
        let sizeBytes: Int64?

        // Keep null keys in the output so the shape is stable.
        enum CodingKeys: String, CodingKey {
            case path, repo, branch, head, agent, isMain, isLocked, verdict, reasons
            case changed, untracked, precious, lastActivity, sizeBytes
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(path, forKey: .path)
            try c.encode(repo, forKey: .repo)
            try c.encode(branch, forKey: .branch)
            try c.encode(head, forKey: .head)
            try c.encode(agent, forKey: .agent)
            try c.encode(isMain, forKey: .isMain)
            try c.encode(isLocked, forKey: .isLocked)
            try c.encode(verdict, forKey: .verdict)
            try c.encode(reasons, forKey: .reasons)
            try c.encode(changed, forKey: .changed)
            try c.encode(untracked, forKey: .untracked)
            try c.encode(precious, forKey: .precious)
            try c.encode(lastActivity, forKey: .lastActivity)
            try c.encode(sizeBytes, forKey: .sizeBytes)
        }
    }

    struct OrphanDTO: Encodable {
        let path: String
        let kind: String
        let agent: String
        let repoPath: String?

        enum CodingKeys: String, CodingKey { case path, kind, agent, repoPath }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(path, forKey: .path)
            try c.encode(kind, forKey: .kind)
            try c.encode(agent, forKey: .agent)
            try c.encode(repoPath, forKey: .repoPath)
        }
    }

    struct Root: Encodable {
        let scannedAt: Date
        let gitAvailable: Bool
        let worktrees: [WorktreeDTO]
        let orphans: [OrphanDTO]
    }

    /// `sizes` is keyed by plain path.
    public static func encode(_ scan: ScanReport, sizes: [String: Int64]) throws -> Data {
        let worktrees = scan.reports.map { r in
            WorktreeDTO(
                path: r.worktree.path.path,
                repo: RepoDTO(name: r.worktree.repo.name, path: r.worktree.repo.url.path),
                branch: r.worktree.branch, head: r.worktree.head, agent: r.worktree.agent.rawValue,
                isMain: r.worktree.isMain, isLocked: r.worktree.isLocked,
                verdict: r.assessment.verdict.rawValue, reasons: r.assessment.reasons.map(\.text),
                changed: r.changed, untracked: r.untracked, precious: r.precious,
                lastActivity: r.facts.lastActivity, sizeBytes: sizes[r.worktree.path.path])
        }
        let orphans = scan.orphans.map {
            OrphanDTO(path: $0.path.path, kind: $0.kind.rawValue, agent: $0.agent.rawValue,
                      repoPath: $0.repo?.url.path)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(Root(scannedAt: scan.scannedAt, gitAvailable: scan.gitAvailable,
                                       worktrees: worktrees, orphans: orphans))
    }
}
