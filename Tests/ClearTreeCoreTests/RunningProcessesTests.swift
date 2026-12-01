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

    @Test func holderMatchesInsideNotSibling() {
        func cwd(_ p: String) -> ProcessCwd { ProcessCwd(pid: 1, name: "a", path: URL(fileURLWithPath: p)) }
        let wt = URL(fileURLWithPath: "/a/wt")
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/a/wt")]) != nil)
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/a/wt/sub/dir")]) != nil)
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/a/wt2")]) == nil)
        #expect(RunningProcesses.holder(of: wt, in: [cwd("/a")]) == nil)
    }

    @Test func unavailableLsofReturnsNil() async {
        let r = await RunningProcesses.cwdsIfAvailable(lsofPath: "/nonexistent/lsof")
        #expect(r == nil)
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
