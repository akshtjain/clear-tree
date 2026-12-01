import Foundation

/// Finds the commits a merged pull request for a branch was opened from.
/// nil means "could not find out", which callers treat as unproven.
public protocol PullRequestLookup: Sendable {
    func mergedHeadSHAs(repo: URL, branch: String) async -> [String]?
}

private actor PullRequestCache {
    private var entries: [String: [String]?] = [:]
    func get(_ key: String) -> [String]?? { entries[key] }
    func set(_ key: String, _ value: [String]?) { entries[key] = .some(value) }
}

public struct GhPullRequestLookup: PullRequestLookup {
    private let ghPath: String
    private let cache = PullRequestCache()

    public init(ghPath: String = "gh") {
        self.ghPath = ghPath
    }

    public func mergedHeadSHAs(repo: URL, branch: String) async -> [String]? {
        var name = branch
        if name.hasPrefix("refs/heads/") { name = String(name.dropFirst("refs/heads/".count)) }
        let key = repo.path + "\u{0}" + name
        if let hit = await cache.get(key) { return hit }
        let result = await query(repo: repo, branch: name)
        await cache.set(key, result)
        return result
    }

    private func query(repo: URL, branch: String) async -> [String]? {
        do {
            let r = try await Shell.run(
                ghPath,
                ["pr", "list", "--head", branch, "--state", "merged",
                 "--json", "headRefOid", "--limit", "20"],
                in: repo, timeout: .seconds(15))
            guard r.status == 0 else { return nil }
            return Self.parse(r.stdout)
        } catch {
            return nil
        }
    }

    public static func parse(_ json: String) -> [String]? {
        guard let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }
        var shas: [String] = []
        for element in array {
            guard let sha = element["headRefOid"] as? String else { return nil }
            shas.append(sha)
        }
        return shas
    }
}
