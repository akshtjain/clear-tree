import Testing
@testable import ClearTreeCore

@Suite struct PreciousFilesTests {
    @Test func precious() {
        for p in [".env", ".env.local", "db/dev.sqlite", "data.db", "certs/a.pem", "id.key",
                  ".claude/notes.md", ".cursor/x", ".codex/y", "notes/todo.md",
                  "DATA.DB", "Key.PEM", ".claude/", "notes/"] {
            #expect(PreciousFiles.isPrecious(p), "\(p)")
        }
    }
    @Test func regenerable() {
        for p in ["node_modules/a/.env", ".venv/x", "dist/a", "build/a", ".next/a", "target/a",
                  "__pycache__/a.pyc", ".cache/a", "node_modules/", ".venv/"] {
            #expect(PreciousFiles.isRegenerable(p), "\(p)")
            #expect(!PreciousFiles.isPrecious(p), "\(p)")
        }
    }
    @Test func ordinaryIgnoredFile() {
        #expect(!PreciousFiles.isPrecious("app.log"))
        #expect(!PreciousFiles.isRegenerable("app.log"))
    }
    @Test func preciousInsideBuildOutputNames() {
        for p in ["notes/build/draft.md", ".claude/dist/plan.md", "certs/target/a.pem", "data/build/app.sqlite"] {
            #expect(PreciousFiles.classify(p) == .precious, "\(p)")
            #expect(!PreciousFiles.isRegenerable(p), "\(p)")
        }
    }
    @Test func unknownAndNewRegenerable() {
        #expect(PreciousFiles.classify("data/") == .unknown)
        #expect(PreciousFiles.classify("secrets/") == .unknown)
        #expect(PreciousFiles.classify("coverage/") == .regenerable)
        #expect(PreciousFiles.classify(".DS_Store") == .regenerable)
        #expect(PreciousFiles.classify("node_modules/a/.env") == .regenerable)
    }
    @Test func extraNamesAndExtensions() {
        for p in [".ENV", ".envrc", "a.p12", "a.pfx", "a.crt", "dump.sql", "x.kdbx"] {
            #expect(PreciousFiles.classify(p) == .precious, "\(p)")
        }
    }
}
