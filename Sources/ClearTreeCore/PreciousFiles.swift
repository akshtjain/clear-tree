import Foundation

public enum FileClass: Sendable, Hashable {
    case precious, regenerable, unknown
}

/// Classifies ignored paths, as git prints them (relative, `/`-separated,
/// a trailing `/` for a wholly ignored directory). Consumers treat `.unknown` as precious.
public enum PreciousFiles {
    /// Dependency and cache folders: regenerable wherever they appear.
    private static let dependencyFolders: Set<String> = ["node_modules", ".venv", "__pycache__", ".cache"]
    /// Build output: regenerable unless inside a precious folder or holding a precious file.
    private static let buildOutputFolders: Set<String> = [
        "dist", "build", ".next", "target", "coverage", "out", ".turbo", ".pytest_cache",
        ".mypy_cache", ".ruff_cache", ".gradle", ".parcel-cache", ".svelte-kit", ".nuxt",
        ".expo", ".build", ".swiftpm", "DerivedData",
    ]
    private static let preciousFolders: Set<String> = [".claude", ".cursor", ".codex", "notes"]
    private static let preciousExtensions: Set<String> = [
        "db", "sqlite", "sqlite3", "pem", "key", "p12", "pfx", "crt", "sql", "kdbx",
    ]

    public static func classify(_ relativePath: String) -> FileClass {
        let comps = relativePath.split(separator: "/").map(String.init)
        guard let last = comps.last else { return .unknown }
        if comps.contains(where: { dependencyFolders.contains($0) }) { return .regenerable }
        if comps.contains(where: { preciousFolders.contains($0) }) { return .precious }
        if !relativePath.hasSuffix("/") && hasPreciousName(last) { return .precious }
        if comps.contains(where: { buildOutputFolders.contains($0) }) || last == ".DS_Store" {
            return .regenerable
        }
        return .unknown
    }

    public static func isRegenerable(_ relativePath: String) -> Bool { classify(relativePath) == .regenerable }
    public static func isPrecious(_ relativePath: String) -> Bool { classify(relativePath) == .precious }

    private static func hasPreciousName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower == ".env" || lower == ".envrc" || lower.hasPrefix(".env.") { return true }
        if let dot = lower.lastIndex(of: "."), dot != lower.startIndex {
            return preciousExtensions.contains(String(lower[lower.index(after: dot)...]))
        }
        return false
    }
}
