import Foundation

/// Classifies ignored paths, as git prints them (relative, `/`-separated,
/// a trailing `/` for a wholly ignored directory).
public enum PreciousFiles {
    private static let regenerableFolders: Set<String> = [
        "node_modules", ".venv", "dist", "build", ".next", "target", "__pycache__", ".cache",
    ]
    private static let preciousFolders: Set<String> = [".claude", ".cursor", ".codex", "notes"]
    private static let preciousExtensions: Set<String> = ["db", "sqlite", "sqlite3", "pem", "key"]

    public static func isRegenerable(_ relativePath: String) -> Bool {
        parts(relativePath).contains { regenerableFolders.contains($0) }
    }

    public static func isPrecious(_ relativePath: String) -> Bool {
        if isRegenerable(relativePath) { return false }
        let comps = parts(relativePath)
        guard let last = comps.last else { return false }
        let isDirectory = relativePath.hasSuffix("/")
        if comps.contains(where: { preciousFolders.contains($0) }) { return true }
        if isDirectory { return false }
        if last == ".env" || last.hasPrefix(".env.") { return true }
        if let dot = last.lastIndex(of: "."), dot != last.startIndex {
            return preciousExtensions.contains(last[last.index(after: dot)...].lowercased())
        }
        return false
    }

    private static func parts(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }
}
