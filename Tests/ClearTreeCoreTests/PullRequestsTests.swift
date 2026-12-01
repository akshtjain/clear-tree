import Foundation
import Testing
@testable import ClearTreeCore

@Suite struct PullRequestsTests {
    @Test func parsesGhJson() {
        #expect(GhPullRequestLookup.parse(#"[{"headRefOid":"abc"}]"#) == ["abc"])
    }
    @Test func parsesEmptyGhJson() {
        #expect(GhPullRequestLookup.parse("[]") == [])
    }
    @Test func parseRejectsGarbage() {
        #expect(GhPullRequestLookup.parse("not json") == nil)
    }
    @Test func parseRejectsElementsWithoutHeadRefOid() {
        #expect(GhPullRequestLookup.parse(#"[{"number":1}]"#) == nil)
    }
    @Test func ghMissingReturnsNil() async {
        let lookup = GhPullRequestLookup(ghPath: "/nonexistent/gh-binary")
        let r = await lookup.mergedHeadSHAs(repo: URL(fileURLWithPath: "/tmp"), branch: "refs/heads/x")
        #expect(r == nil)
    }
}
