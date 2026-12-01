import Testing
import Foundation
@testable import ClearTreeCore

@Suite struct ScannerTests {
    func emptyHome() throws -> URL {
        let h = FileManager.default.temporaryDirectory.appendingPathComponent("cleartree-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: h, withIntermediateDirectories: true)
        return h
    }

    @Test func scanProducesSafeAndKeep() async throws {
        let t = try await TestRepo.make()
        let home = try emptyHome()
        defer { t.cleanup(); try? FileManager.default.removeItem(at: home) }
        let clean = try await t.addWorktree(name: "clean", branch: "done")
        try await t.commit(in: clean, file: "a.txt")
        try await t.push(branch: "done", from: clean)
        try await t.git(t.main, ["merge", "--ff-only", "done"])
        try await t.git(t.main, ["push", "origin", "main"])
        let dirty = try await t.addWorktree(name: "dirty", branch: "wip")
        try t.write("README.md", "changed\n", in: dirty)
        try await t.git(t.main, ["fetch", "origin"])

        let later = Date().addingTimeInterval(3 * 24 * 3600)
        let report = await Scanner(options: ScanOptions(home: home, roots: [t.root], useGitHub: false),
                                   clock: { later }).scan()
        #expect(report.gitAvailable)
        let byName = Dictionary(uniqueKeysWithValues: report.reports.map { ($0.worktree.path.lastPathComponent, $0) })
        #expect(byName["clean"]?.assessment.verdict == .safe,
                "\(String(describing: byName["clean"]?.assessment.reasons))")
        #expect(byName["dirty"]?.assessment.verdict == .keep)
        #expect(byName["dirty"]?.changed == ["README.md"])
        #expect(byName["main"]?.assessment.verdict == .keep)
    }

    @Test func scanReturnsBeforeSizes() async throws {
        let t = try await TestRepo.make()
        let home = try emptyHome()
        defer { t.cleanup(); try? FileManager.default.removeItem(at: home) }
        let wt = try await t.addWorktree(name: "wt", branch: "feat")
        let scanner = Scanner(options: ScanOptions(home: home, roots: [t.root], useGitHub: false))
        let report = await scanner.scan()
        let paths = report.reports.map(\.worktree.path)
        #expect(paths.count == 2)
        var seen: [URL: Int64] = [:]
        for await (url, bytes) in scanner.sizes(for: paths) { seen[url] = bytes }
        #expect(seen.count == paths.count)
        #expect(seen.values.allSatisfy { $0 > 0 })
        #expect(seen[wt] != nil || seen.keys.contains { $0.lastPathComponent == "wt" })
    }

    @Test func gitMissingSetsFlag() async throws {
        let home = try emptyHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let report = await Scanner(options: ScanOptions(home: home, roots: [home], useGitHub: false,
                                                        gitPath: "/nonexistent/git")).scan()
        #expect(!report.gitAvailable)
        #expect(report.reports.isEmpty && report.orphans.isEmpty && report.repos.isEmpty)
    }

    @Test func sizerSkipsSymlinksAndCountsFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cleartree-size-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100_000).write(to: dir.appendingPathComponent("a"))
        let before = Sizer.allocatedBytes(of: dir)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"),
                                                   withDestinationURL: URL(fileURLWithPath: "/usr"))
        #expect(before >= 100_000)
        #expect(Sizer.allocatedBytes(of: dir) < before + 100_000)
    }

    @Test func diskSpaceReportsValues() {
        let tmp = FileManager.default.temporaryDirectory
        #expect(DiskSpace.freeBytes(for: tmp) > 0)
        #expect(DiskSpace.totalBytes(for: tmp) >= DiskSpace.freeBytes(for: tmp))
    }
}
