import Foundation
import Testing
@testable import ClearTreeCore

@Suite struct CachesTests {
    private func tempHome() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("caches-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Docker keeps its data inside its own app container. Reading another app's
    /// container makes macOS ask for permission, so Docker is found from the app
    /// itself and never measured.
    @Test func dockerIsFoundFromTheAppAndNeverMeasured() throws {
        let home = try tempHome()
        let apps = try tempHome()
        try FileManager.default.createDirectory(at: apps.appendingPathComponent("Docker.app"),
                                                withIntermediateDirectories: true)
        let docker = try #require(Caches.catalogue(home: home, applications: apps).first { $0.id == "docker" })
        #expect(docker.measurable == false)
        #expect(!docker.path.path.contains("Library/Containers"))
        #expect(Caches.catalogue(home: home, applications: home).allSatisfy { $0.id != "docker" })
    }

    @Test func catalogueOnlyListsExisting() throws {
        let home = try tempHome()
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".npm"), withIntermediateDirectories: true)
        let entries = Caches.catalogue(home: home, applications: home)
        #expect(entries.count == 1)
        #expect(entries[0].id == "npm")
        #expect(entries[0].action == .command(["npm", "cache", "clean", "--force"]))
    }

    @Test func doNotTouchHasNoCommand() throws {
        let home = try tempHome()
        let dir = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let e = try #require(Caches.catalogue(home: home, applications: home).first)
        #expect(e.doNotTouch)
        #expect(e.action == .none)
        #expect(e.explanation == "Holds Cursor's chat history.")
    }

    @Test func lockedCacheReportsHolders() async throws {
        let home = try tempHome()
        let uv = home.appendingPathComponent(".cache/uv")
        try FileManager.default.createDirectory(at: uv, withIntermediateDirectories: true)
        let e = try #require(Caches.catalogue(home: home, applications: home).first)
        let holder = ProcessCwd(pid: 42, name: "uvx", path: uv)
        do {
            try await Caches.clear(e, force: false, holders: { _ in [holder] })
            Issue.record("expected CacheLocked")
        } catch let locked as CacheLocked {
            #expect(locked.holders == [holder])
        }
    }

    @Test func trashContentsMovesEachChild() async throws {
        let home = try tempHome()
        let dd = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        try FileManager.default.createDirectory(at: dd.appendingPathComponent("A"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dd.appendingPathComponent("B"), withIntermediateDirectories: true)
        let e = try #require(Caches.catalogue(home: home, applications: home).first)
        let box = Box()
        try await Caches.clear(e, force: false, trash: { box.add($0.lastPathComponent) })
        #expect(box.items.sorted() == ["A", "B"])
    }

    @Test func manualIsNotClearable() async throws {
        let home = try tempHome()
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".cache/huggingface"), withIntermediateDirectories: true)
        let e = try #require(Caches.catalogue(home: home, applications: home).first)
        await #expect(throws: CacheNotClearable.self) { try await Caches.clear(e, force: false) }
    }

    @Test func failingAndMissingCommands() async throws {
        let p = URL(fileURLWithPath: "/tmp")
        func entry(_ cmd: [String]) -> CacheEntry {
            CacheEntry(id: "x", name: "x", path: p, explanation: "", action: .command(cmd))
        }
        do {
            try await Caches.clear(entry(["/bin/sh", "-c", "echo nope >&2; exit 3"]), force: false)
            Issue.record("expected failure")
        } catch let f as CacheClearFailed { #expect(f.stderr.contains("nope")) }
        do {
            try await Caches.clear(entry(["definitely-not-a-tool-xyz"]), force: false)
            Issue.record("expected missing")
        } catch let m as CacheToolMissing { #expect(m.name == "definitely-not-a-tool-xyz") }
    }

    @Test func pipPurgesWithPip3AndFallsBackToPip() throws {
        let home = try tempHome()
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Caches/pip"),
                                                withIntermediateDirectories: true)
        let pip = try #require(Caches.catalogue(home: home, applications: home).first { $0.id == "pip" })
        #expect(pip.action == .command(["pip3", "cache", "purge"]))
        #expect(Caches.commandLines(for: pip, force: false) == [["pip3", "cache", "purge"], ["pip", "cache", "purge"]])
    }

    @Test func missingToolCopy() {
        #expect(CacheToolMissing(name: "pnpm").message
                == "Clear Tree couldn't find pnpm. If it's installed somewhere unusual, you can delete the folder in Finder instead.")
    }

    @Test func forceFlagOnlyForUv() async throws {
        let e = CacheEntry(id: "uv", name: "uv", path: URL(fileURLWithPath: "/tmp"), explanation: "",
                           action: .command(["/bin/echo", "cache", "clean"]))
        #expect(Caches.commandLine(for: e, force: true) == ["/bin/echo", "cache", "clean", "--force"])
        let n = CacheEntry(id: "npm", name: "npm", path: URL(fileURLWithPath: "/tmp"), explanation: "",
                           action: .command(["npm", "cache", "clean", "--force"]))
        #expect(Caches.commandLine(for: n, force: true) == ["npm", "cache", "clean", "--force"])
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [String] = []
    var items: [String] { lock.lock(); defer { lock.unlock() }; return _items }
    func add(_ s: String) { lock.lock(); _items.append(s); lock.unlock() }
}
