import Foundation
@testable import ClearTreeCore

/// A throwaway repo with a bare origin, for tests. Never touches the machine's git config.
struct TestRepo {
    let root: URL
    let origin: URL
    let main: URL

    static func make(withRemote: Bool = true) async throws -> TestRepo {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("cleartree-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        // realpath keeps /private/var, which is what git reports (resolvingSymlinksInPath strips it).
        let root = URL(fileURLWithPath: String(cString: realpath(base.path, nil)))
        let origin = root.appendingPathComponent("origin.git")
        let main = root.appendingPathComponent("main")
        let repo = TestRepo(root: root, origin: origin, main: main)
        if withRemote {
            try await repo.git(root, ["init", "--bare", "-b", "main", origin.path])
            try await repo.git(root, ["clone", origin.path, main.path])
        } else {
            try await repo.git(root, ["init", "-b", "main", main.path])
        }
        try repo.write("README.md", "hello\n", in: main)
        try await repo.git(main, ["add", "README.md"])
        try await repo.git(main, ["commit", "-m", "initial"])
        try await repo.git(main, ["branch", "-M", "main"])
        if withRemote {
            try await repo.git(main, ["push", "-u", "origin", "main"])
            try await repo.git(main, ["remote", "set-head", "origin", "main"])
        }
        return repo
    }

    @discardableResult
    func git(_ dir: URL, _ args: [String]) async throws -> String {
        let base = ["-C", dir.path,
                    "-c", "user.name=Test", "-c", "user.email=test@example.com",
                    "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false"]
        let r = try await Shell.run("git", base + args)
        guard r.status == 0 else {
            throw GitError(command: args.joined(separator: " "), status: r.status, stderr: r.stderr)
        }
        return r.stdout
    }

    func write(_ relPath: String, _ contents: String = "x\n", in dir: URL) throws {
        let url = dir.appendingPathComponent(relPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    func addWorktree(name: String, branch: String) async throws -> URL {
        let url = root.appendingPathComponent(name)
        try await git(main, ["worktree", "add", "-b", branch, url.path])
        return url
    }

    func commit(in dir: URL, file: String) async throws {
        try write(file, "content of \(file) \(UUID().uuidString)\n", in: dir)
        try await git(dir, ["add", file])
        try await git(dir, ["commit", "-m", "add \(file)"])
    }

    func push(branch: String, from dir: URL) async throws {
        try await git(dir, ["push", "-u", "origin", branch])
    }

    /// Adds a submodule named `sub` (its own small repository) to `main` and commits it.
    func addSubmodule() async throws -> URL {
        let source = root.appendingPathComponent("subsource")
        try await git(root, ["init", "-b", "main", source.path])
        try write("lib.txt", "lib\n", in: source)
        try await git(source, ["add", "lib.txt"])
        try await git(source, ["commit", "-m", "lib"])
        try await git(main, ["-c", "protocol.file.allow=always", "submodule", "add", source.path, "sub"])
        try await git(main, ["commit", "-m", "add submodule"])
        return main.appendingPathComponent("sub")
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}
