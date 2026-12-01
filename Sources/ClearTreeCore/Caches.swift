import Foundation

public enum ClearAction: Sendable, Hashable, Codable {
    case command([String])
    case trashContents
    case trashFolder
    case manual(String)
    case none
}

public struct CacheEntry: Sendable, Hashable, Codable {
    public let id: String
    public let name: String
    public let path: URL
    public let explanation: String
    public let action: ClearAction
    public let lockFile: URL?
    public let doNotTouch: Bool
    /// False when measuring `path` would mean reading another app's private data.
    public let measurable: Bool

    public init(id: String, name: String, path: URL, explanation: String,
                action: ClearAction, lockFile: URL? = nil, doNotTouch: Bool = false,
                measurable: Bool = true) {
        self.id = id
        self.name = name
        self.path = path
        self.explanation = explanation
        self.action = action
        self.lockFile = lockFile
        self.doNotTouch = doNotTouch
        self.measurable = measurable
    }
}

/// Programs hold the cache lock; name them instead of waiting on it.
public struct CacheLocked: Error { public let holders: [ProcessCwd] }
public struct CacheClearFailed: Error { public let stderr: String }
public struct CacheToolMissing: Error {
    public let name: String
    public var message: String {
        "Clear Tree couldn't find \(name). If it's installed somewhere unusual, you can delete the folder in Finder instead."
    }
}
public struct CacheNotClearable: Error { public let id: String }

public enum Caches {
    public static func catalogue(home: URL,
                                 applications: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)) -> [CacheEntry] {
        func at(_ rel: String) -> URL { home.appendingPathComponent(rel) }
        let all: [CacheEntry] = [
            CacheEntry(id: "uv", name: "uv", path: at(".cache/uv"),
                       explanation: "Python packages uv downloaded. Clearing it means they download again the next time a project needs them.",
                       action: .command(["uv", "cache", "clean"]), lockFile: at(".cache/uv/.lock")),
            CacheEntry(id: "npm", name: "npm", path: at(".npm"),
                       explanation: "Packages npm downloaded. Clearing it means they download again the next time an install needs them.",
                       action: .command(["npm", "cache", "clean", "--force"])),
            CacheEntry(id: "pnpm", name: "pnpm", path: at("Library/pnpm/store"),
                       explanation: "Packages pnpm keeps for all your projects. Pruning removes the ones no project uses, and those download again if a project needs them.",
                       action: .command(["pnpm", "store", "prune"])),
            CacheEntry(id: "homebrew", name: "Homebrew", path: at("Library/Caches/Homebrew"),
                       explanation: "Downloads and old versions Homebrew keeps. Clearing it means they download again if you reinstall or roll back.",
                       action: .command(["brew", "cleanup", "-s"])),
            CacheEntry(id: "pip", name: "pip", path: at("Library/Caches/pip"),
                       explanation: "Python packages pip downloaded. Clearing it means they download again the next time an install needs them.",
                       action: .command(["pip3", "cache", "purge"])),
            CacheEntry(id: "xcode-derived", name: "Xcode build files", path: at("Library/Developer/Xcode/DerivedData"),
                       explanation: "Build results Xcode keeps for your projects. Clearing it means the next build of each project takes longer.",
                       action: .trashContents),
            CacheEntry(id: "puppeteer", name: "Puppeteer browsers", path: at(".cache/puppeteer"),
                       explanation: "Browsers Puppeteer downloaded for testing. Clearing it means a browser downloads again the next time a script needs one.",
                       action: .trashFolder),
            CacheEntry(id: "huggingface", name: "Hugging Face models", path: at(".cache/huggingface"),
                       explanation: "Models and datasets downloaded from Hugging Face. Clearing it by hand is up to you, since they can be large to download again.",
                       action: .manual("Delete the models you no longer need from ~/.cache/huggingface.")),
            CacheEntry(id: "whisper", name: "Whisper models", path: at(".cache/whisper"),
                       explanation: "Speech models Whisper downloaded. Clearing it means a model downloads again the next time you transcribe.",
                       action: .trashFolder),
            // Docker's data lives in its own app container; reading it would make macOS ask
            // for access to another app's data, so Docker is found from the app and not measured.
            CacheEntry(id: "docker", name: "Docker", path: applications.appendingPathComponent("Docker.app"),
                       explanation: "Images, containers and build layers Docker keeps. Run docker system df to see how much space they use. Clearing it with the command below means images download or build again when needed.",
                       action: .manual("docker system prune -a (add --volumes only if you don't need local database data)"),
                       measurable: false),
            CacheEntry(id: "claude-vm", name: "Claude desktop app", path: at("Library/Application Support/Claude/vm_bundles"),
                       explanation: "Used by the Claude desktop app; it downloads it again if removed.",
                       action: .none, doNotTouch: true),
            CacheEntry(id: "cursor-state", name: "Cursor", path: at("Library/Application Support/Cursor/User/globalStorage"),
                       explanation: "Holds Cursor's chat history.",
                       action: .none, doNotTouch: true),
        ]
        return all.filter { FileManager.default.fileExists(atPath: $0.path.path) }
    }

    /// The command to run; `--force` is only meaningful to uv.
    static func commandLine(for entry: CacheEntry, force: Bool) -> [String]? {
        guard case .command(let cmd) = entry.action else { return nil }
        return force && entry.id == "uv" ? cmd + ["--force"] : cmd
    }

    /// Tools tried in turn when the first is not installed.
    private static let fallbackTools = ["pip3": "pip"]

    /// The command, then the same command with each fallback tool.
    static func commandLines(for entry: CacheEntry, force: Bool) -> [[String]] {
        guard let cmd = commandLine(for: entry, force: force), let tool = cmd.first else { return [] }
        var lines = [cmd]
        if let fallback = fallbackTools[tool] { lines.append([fallback] + cmd.dropFirst()) }
        return lines
    }

    public static func clear(
        _ entry: CacheEntry,
        force: Bool,
        holders: @Sendable (URL) async -> [ProcessCwd] = { await RunningProcesses.holders(ofFile: $0) },
        trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) async throws {
        if entry.doNotTouch { throw CacheNotClearable(id: entry.id) }
        if !force, let lock = entry.lockFile {
            let held = await holders(lock)
            if !held.isEmpty { throw CacheLocked(holders: held) }
        }
        switch entry.action {
        case .command:
            let lines = commandLines(for: entry, force: force)
            guard let first = lines.first?.first else { throw CacheNotClearable(id: entry.id) }
            var result: ShellResult?
            for cmd in lines {
                do {
                    result = try await Shell.run(cmd[0], Array(cmd.dropFirst()), timeout: .seconds(600))
                    break
                } catch ShellError.executableNotFound {
                    continue
                }
            }
            guard let result else { throw CacheToolMissing(name: first) }
            if result.status != 0 { throw CacheClearFailed(stderr: result.stderr) }
        case .trashContents:
            let children = try FileManager.default.contentsOfDirectory(
                at: entry.path, includingPropertiesForKeys: nil)
            for child in children { try trash(child) }
        case .trashFolder:
            try trash(entry.path)
        case .manual, .none:
            throw CacheNotClearable(id: entry.id)
        }
    }
}
