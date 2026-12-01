import Foundation
import Observation
import ClearTreeCore

@Observable @MainActor
final class AppModel {
    var report: ScanReport?
    var sizes: [URL: Int64] = [:]
    var selection = Selection()
    var filterAgent: Agent?
    var filterVerdict: Verdict?
    var freeBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var isScanning = false
    /// Space freed by the last delete or clear, measured from the disk; nil when nothing was removed.
    var lastFreed: Int64?
    /// Rescue folders the last delete copied files into; empty after any other delete or clear.
    var lastRescued: [URL] = []
    /// The last action moved folders to the Trash, so the space comes back only once it is emptied.
    var lastMovedToTrash = false
    var lastErrors: [String] = []
    /// A newer release than this build, until the person dismisses it.
    var availableUpdate: AvailableUpdate?
    var checkForUpdates: Bool {
        didSet { defaults.set(checkForUpdates, forKey: "checkForUpdates") }
    }
    var useGitHub: Bool {
        didSet { defaults.set(useGitHub, forKey: "useGitHub") }
    }
    var roots: [URL] {
        didSet { if !rootsFromEnvironment { defaults.set(roots.map(\.path), forKey: "roots") } }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let rootsFromEnvironment: Bool
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var sizeTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.defaults = defaults
        self.home = home
        if let env = environment["CLEARTREE_ROOTS"], !env.isEmpty {
            roots = env.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
            rootsFromEnvironment = true
        } else if let saved = defaults.array(forKey: "roots") as? [String] {
            roots = saved.map { URL(fileURLWithPath: $0) }
            rootsFromEnvironment = false
        } else {
            roots = AgentLocations.existingDefaultRoots(home: home)
            rootsFromEnvironment = false
        }
        useGitHub = defaults.object(forKey: "useGitHub") as? Bool ?? true
        checkForUpdates = defaults.object(forKey: "checkForUpdates") as? Bool ?? true
        refreshFreeSpace()
    }

    /// Asks GitHub for the newest release at most once every 24 hours, and only when the setting is on.
    func checkForUpdatesIfDue(now: Date = Date()) async {
        guard checkForUpdates else { return }
        if let last = defaults.object(forKey: "lastUpdateCheck") as? Date,
           now.timeIntervalSince(last) < 24 * 60 * 60 { return }
        guard let latest = await UpdateCheck.latest() else { return }
        defaults.set(now, forKey: "lastUpdateCheck")
        guard UpdateCheck.isNewer(latest.version, than: ClearTreeVersion),
              defaults.string(forKey: "dismissedUpdateVersion") != latest.version else { return }
        availableUpdate = AvailableUpdate(version: latest.version, url: latest.url)
    }

    func dismissUpdate() {
        if let update = availableUpdate { defaults.set(update.version, forKey: "dismissedUpdateVersion") }
        availableUpdate = nil
    }

    private func scanOptions() -> ScanOptions {
        ScanOptions(home: home, roots: roots, useGitHub: useGitHub,
                    includeAgentFolders: true)
    }

    private func refreshFreeSpace() {
        freeBytes = DiskSpace.freeBytes(for: home)
        totalBytes = DiskSpace.totalBytes(for: home)
    }

    func scan() async {
        scanGeneration += 1
        let generation = scanGeneration
        sizeTask?.cancel()
        sizeTask = nil
        isScanning = true
        let scanner = Scanner(options: scanOptions())
        let result = await scanner.scan()
        guard generation == scanGeneration else { return }
        report = result
        sizes = [:]
        let existing = Set(result.reports.map { $0.worktree.path.standardizedFileURL })
        selection.paths = selection.paths.intersection(existing)
        refreshFreeSpace()
        isScanning = false
        let paths = result.reports.map(\.worktree.path)
        sizeTask = Task { [weak self] in
            for await (url, bytes) in scanner.sizes(for: paths) {
                guard !Task.isCancelled, let self, generation == self.scanGeneration else { return }
                self.sizes[url.standardizedFileURL] = bytes
            }
        }
    }

    func refreshFromRemote() async {
        lastErrors = []
        isScanning = true
        for repo in report?.repos ?? [] {
            do {
                try await Git(repo: repo.url).fetch()
            } catch let error as ShellError {
                lastErrors.append("\(repo.name): \(error.userMessage)")
            } catch {
                lastErrors.append("\(repo.name): \(error)")
            }
        }
        await scan()
    }

    private func remover() -> Remover {
        Remover(home: home)
    }

    func delete(_ reports: [WorktreeReport], options: RemovalOptions) async -> [Result<RemovalOutcome, Error>] {
        await delete(reports.map { ($0, options) })
    }

    /// Removes each worktree with its own options (Safe and Review items differ), then rescans once.
    func delete(_ items: [(WorktreeReport, RemovalOptions)]) async -> [Result<RemovalOutcome, Error>] {
        let before = DiskSpace.freeBytes(for: home)
        let remover = remover()
        var results: [Result<RemovalOutcome, Error>] = []
        for (r, options) in items {
            do { results.append(.success(try await remover.remove(r, options: options))) }
            catch { results.append(.failure(error)) }
        }
        let outcomes = results.compactMap { try? $0.get() }
        recordFreed(since: before, removedAny: !outcomes.isEmpty, rescued: outcomes.compactMap(\.rescuedTo),
                    movedToTrash: false)
        await scan()
        return results
    }

    func deleteOrphans(_ orphans: [Orphan]) async -> [Result<Void, Error>] {
        let before = DiskSpace.freeBytes(for: home)
        let remover = remover()
        var results: [Result<Void, Error>] = []
        for o in orphans {
            do { try await remover.remove(o); results.append(.success(())) }
            catch { results.append(.failure(error)) }
        }
        let trashed = zip(orphans, results).contains { orphan, result in
            orphan.kind != .prunableEntry && (try? result.get()) != nil
        }
        recordFreed(since: before, removedAny: results.contains { (try? $0.get()) != nil }, rescued: [],
                    movedToTrash: trashed)
        await scan()
        return results
    }

    func clear(_ cache: CacheEntry, force: Bool) async throws {
        defer { refreshFreeSpace() }
        let before = DiskSpace.freeBytes(for: home)
        try await Caches.clear(cache, force: force)
        let trashed: Bool
        switch cache.action {
        case .trashContents, .trashFolder: trashed = true
        default: trashed = false
        }
        recordFreed(since: before, removedAny: true, rescued: [], movedToTrash: trashed)
    }

    func dismissFreed() {
        lastFreed = nil
        lastRescued = []
        lastMovedToTrash = false
    }

    /// Every path that frees space reports through here, so the banner never shows
    /// another action's rescue note, and a run that removed nothing shows no banner.
    private func recordFreed(since before: Int64, removedAny: Bool, rescued: [URL], movedToTrash: Bool) {
        lastFreed = removedAny ? max(0, DiskSpace.freeBytes(for: home) - before) : nil
        lastRescued = rescued
        lastMovedToTrash = removedAny && movedToTrash
    }
}

struct AvailableUpdate: Equatable {
    let version: String
    let url: URL
}
