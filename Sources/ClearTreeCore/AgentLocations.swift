import Foundation

public enum AgentLocations {
    /// Folders under the home folder searched for repositories by default.
    public static let defaultRoots: [String] = ["dev", "Developer", "code", "projects", "src", "GitHub"]

    public static func agent(for path: URL, home: URL) -> Agent {
        let parts = components(path)
        if contains(parts, [".claude", "worktrees"]) { return .claudeCode }
        for (agent, folder) in scanFolders(home: home) {
            let prefix = components(folder)
            if parts.count > prefix.count, Array(parts.prefix(prefix.count)) == prefix {
                return agent
            }
        }
        return .other
    }

    public static func scanFolders(home: URL) -> [(Agent, URL)] {
        [
            (.cursor, home.appendingPathComponent(".cursor/worktrees", isDirectory: true)),
            (.codex, home.appendingPathComponent(".codex/worktrees", isDirectory: true)),
        ]
    }

    private static func components(_ url: URL) -> [String] {
        url.standardizedFileURL.pathComponents.filter { $0 != "/" }
    }

    private static func contains(_ parts: [String], _ needle: [String]) -> Bool {
        guard parts.count >= needle.count else { return false }
        for i in 0...(parts.count - needle.count) where Array(parts[i..<(i + needle.count)]) == needle {
            return true
        }
        return false
    }
}
