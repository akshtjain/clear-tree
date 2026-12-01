import Foundation

/// Looks up the newest GitHub release. Any failure reads as "no update": it never throws and never retries.
public enum UpdateCheck {
    public static func latest(owner: String = "akshtjain", repo: String = "clear-tree") async -> (version: String, url: URL)? {
        guard let endpoint = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else { return nil }
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ClearTree", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parse(data)
    }

    /// Reads `tag_name` and `html_url` from a GitHub release body; the version has no leading `v`.
    public static func parse(_ data: Data) -> (version: String, url: URL)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String, !tag.isEmpty,
              let link = object["html_url"] as? String, let url = URL(string: link) else { return nil }
        return (stripV(tag), url)
    }

    /// Compares numeric components; pre-release suffixes after `-` are ignored and missing components count as 0.
    public static func isNewer(_ remote: String, than local: String) -> Bool {
        let a = components(remote), b = components(local)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func stripV(_ s: String) -> String {
        s.hasPrefix("v") || s.hasPrefix("V") ? String(s.dropFirst()) : s
    }

    private static func components(_ s: String) -> [Int] {
        let core = stripV(s).split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        return core.split(separator: ".").map { Int($0) ?? 0 }
    }
}
