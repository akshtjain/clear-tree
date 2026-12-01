import Testing
import Foundation
@testable import ClearTreeCore

@Suite struct AgentLocationsTests {
    let home = URL(fileURLWithPath: "/Users/u")

    @Test func claudePath() {
        #expect(AgentLocations.agent(for: URL(fileURLWithPath: "/u/dev/mono/.claude/worktrees/x"), home: home) == .claudeCode)
    }
    @Test func cursorPath() {
        #expect(AgentLocations.agent(for: home.appendingPathComponent(".cursor/worktrees/mono/1oer"), home: home) == .cursor)
    }
    @Test func codexPath() {
        #expect(AgentLocations.agent(for: home.appendingPathComponent(".codex/worktrees/f221/mono"), home: home) == .codex)
    }
    @Test func otherPath() {
        #expect(AgentLocations.agent(for: URL(fileURLWithPath: "/Users/u/dev/mono-wt"), home: home) == .other)
    }
    @Test func matchesComponentsNotSubstrings() {
        #expect(AgentLocations.agent(for: URL(fileURLWithPath: "/x/my.claude/worktrees/a"), home: home) == .other)
        #expect(AgentLocations.agent(for: home.appendingPathComponent(".cursor/worktrees-old/a"), home: home) == .other)
        #expect(AgentLocations.agent(for: home.appendingPathComponent(".cursor/worktrees"), home: home) == .other)
    }
    @Test func scanFoldersAndRoots() {
        let f = AgentLocations.scanFolders(home: home)
        #expect(f.map { $0.0 } == [.cursor, .codex])
        #expect(f.map { $0.1.path } == ["/Users/u/.cursor/worktrees", "/Users/u/.codex/worktrees"])
        #expect(AgentLocations.defaultRoots == ["dev", "Developer", "code", "projects", "src", "GitHub"])
    }
}
