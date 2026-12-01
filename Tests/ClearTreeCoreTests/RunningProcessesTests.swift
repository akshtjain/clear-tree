import Foundation
import Testing
@testable import ClearTreeCore

@Suite struct RunningProcessesTests {
    @Test func parsesLsofFields() {
        let out = "p123\ncclaude\nn/Users/x/wt one\np9\ncvim\nn/tmp\n"
        let r = RunningProcesses.parse(lsofOutput: out)
        #expect(r.count == 2)
        #expect(r[0].pid == 123 && r[0].name == "claude" && r[0].path.path == "/Users/x/wt one")
        #expect(r[1].pid == 9 && r[1].path.path == "/tmp")
    }

    /// Process folders are compared as text: resolving them on disk would
    /// touch other apps' private folders and make macOS ask for Music or
    /// Photos access on Clear Tree's behalf.
    @Test func holderComparesProcessPathsWithoutTouchingDisk() {
        func cwd(_ p: String) -> ProcessCwd { ProcessCwd(pid: 1, name: "a", path: URL(fileURLWithPath: p, isDirectory: true)) }
        let wt = URL(fileURLWithPath: "/var/clear-tree-missing/wt", isDirectory: true)
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/private/var/clear-tree-missing/wt/sub")]) != nil)
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/private/var/clear-tree-missing/wt2")]) == nil)
        let tmp = URL(fileURLWithPath: "/private/tmp/clear-tree-missing", isDirectory: true)
        #expect(RunningProcesses.holder(of: tmp, in: [cwd("/tmp/clear-tree-missing")]) != nil)
    }

    @Test func parsedPathsAreDirectoriesWithoutAsking() {
        let r = RunningProcesses.parse(lsofOutput: "p1\ncx\nn/Users/x/Library/Containers/com.apple.Music/Data\n")
        #expect(r.first?.path.hasDirectoryPath == true)
    }

    @Test func holderMatchesInsideNotSibling() {
        func cwd(_ p: String) -> ProcessCwd { ProcessCwd(pid: 1, name: "a", path: URL(fileURLWithPath: p)) }
        let wt = URL(fileURLWithPath: "/a/wt")
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/a/wt")]) != nil)
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/a/wt/sub/dir")]) != nil)
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/a/wt2")]) == nil)
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/a")]) == nil)
    }

    @Test func holderMatchesIgnoringCase() {
        let p = ProcessCwd(pid: 7, name: "zsh", path: URL(fileURLWithPath: "/x/dev/wt/sub"))
        #expect(RunningProcesses.holder(of: URL(fileURLWithPath: "/x/Dev/wt"), in: [p]) == p)
        #expect(RunningProcesses.holder(of: URL(fileURLWithPath: "/x/Dev/wt2"), in: [p]) == nil)
    }

    @Test func unavailableLsofReturnsNil() async {
        let r = await RunningProcesses.cwdsIfAvailable(lsofPath: "/nonexistent/lsof")
        #expect(r == nil)
    }

    /// A fake lsof that prints `output` and exits 0.
    func fakeLsof(_ output: String) throws -> (URL, String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ct-lsof-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("lsof")
        try "#!/bin/sh\nprintf '\(output)'\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (dir, script.path)
    }

    @Test func lsofWithNoProcessesCountsAsUnavailable() async throws {
        let (dir, path) = try fakeLsof("")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await RunningProcesses.cwdsIfAvailable(lsofPath: path) == nil)
    }

    @Test func lsofWithProcessesIsAvailable() async throws {
        let (dir, path) = try fakeLsof("p12\\nczsh\\nn/tmp\\n")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await RunningProcesses.cwdsIfAvailable(lsofPath: path)?.count == 1)
    }

    @Test func holdersOfMissingFileIsEmpty() async {
        let r = await RunningProcesses.holders(ofFile: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)"))
        #expect(r.isEmpty)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/sbin/lsof")))
    func findsLiveProcessCwd() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ct-proc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["5"]
        p.currentDirectoryURL = dir
        try p.run()
        defer { p.terminate() }
        try await Task.sleep(for: .milliseconds(300))
        let all = await RunningProcesses.cwds()
        let h = RunningProcesses.holder(of: dir, in: all)
        #expect(h?.pid == p.processIdentifier)
    }
}
