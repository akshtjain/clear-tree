import Foundation
import Testing
@testable import ClearTreeCore

@Test func jsonHasPlainPathsAndInlineSizes() throws {
    let repo = Repo(url: URL(fileURLWithPath: "/tmp/r"))
    let wt = Worktree(path: URL(fileURLWithPath: "/tmp/r/.claude/worktrees/a"), repo: repo, branch: "a",
                      head: "abc", isMain: false, isLocked: false, isPrunable: false, agent: .claudeCode)
    let facts = WorktreeFacts(isMain: false, isLocked: false, changedCount: 0, untrackedCount: 0,
                              preciousIgnoredCount: 0, hasRemote: false, defaultBranch: nil,
                              inDefaultBranch: true, remoteBranchesContainingHead: [], coveredByMergedPR: nil,
                              unpreservedCommitCount: 0, branchPushed: false, lastActivity: nil,
                              lastFetch: nil, runningProcess: nil)
    let report = WorktreeReport(worktree: wt, facts: facts,
                                assessment: Assessment(verdict: .review, reasons: [.noRemote]),
                                untracked: [], changed: [], precious: [])
    let orphan = Orphan(path: URL(fileURLWithPath: "/tmp/o"), kind: .emptyShell, agent: .codex, repo: nil)
    let scan = ScanReport(reports: [report], orphans: [orphan], repos: [repo], gitAvailable: true,
                          scannedAt: Date(timeIntervalSince1970: 0))
    let data = try CLIJSON.encode(scan, sizes: [wt.path.path: 4096])
    let text = String(decoding: data, as: UTF8.self)
    #expect(!text.contains("file://"))
    let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let w = try #require((obj["worktrees"] as? [[String: Any]])?.first)
    #expect(w["path"] as? String == "/tmp/r/.claude/worktrees/a")
    #expect(w["sizeBytes"] as? Int == 4096)
    #expect(w["verdict"] as? String == "review")
    #expect((w["reasons"] as? [String])?.first == Reason.noRemote.text)
    #expect((w["repo"] as? [String: Any])?["path"] as? String == "/tmp/r")
    let o = try #require((obj["orphans"] as? [[String: Any]])?.first)
    #expect(o["path"] as? String == "/tmp/o")
    #expect(o["kind"] as? String == "emptyShell")
    #expect(obj["scannedAt"] as? String == "1970-01-01T00:00:00Z")
}

@Test func jsonWithoutGit() throws {
    let scan = ScanReport(reports: [], orphans: [], repos: [], gitAvailable: false, scannedAt: Date(timeIntervalSince1970: 0))
    let obj = try #require(try JSONSerialization.jsonObject(with: CLIJSON.encode(scan, sizes: [:])) as? [String: Any])
    #expect(obj["gitAvailable"] as? Bool == false)
    #expect((obj["worktrees"] as? [Any])?.isEmpty == true)
}
