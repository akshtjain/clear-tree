import Foundation
import Testing
@testable import ClearTreeCore

@Test func bytesFormatting() {
    #expect(CLIFormat.bytes(1_503_238_553) == "1.4 GB")
    #expect(CLIFormat.bytes(512) == "512 B")
    #expect(CLIFormat.bytes(0) == "0 B")
    #expect(CLIFormat.bytes(1536) == "1.5 KB")
    #expect(CLIFormat.bytes(1_048_575) == "1.0 MB")
    #expect(CLIFormat.bytes(1_048_575 * 1024) == "1.0 GB")
    #expect(CLIFormat.bytes(5 * 1024 * 1024) == "5.0 MB")
}

@Test func agoFormatting() {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    #expect(CLIFormat.ago(now.addingTimeInterval(-3 * 86_400), now: now) == "3d")
    #expect(CLIFormat.ago(now.addingTimeInterval(-5 * 3_600), now: now) == "5h")
    #expect(CLIFormat.ago(now.addingTimeInterval(-30), now: now) == "now")
    #expect(CLIFormat.ago(now.addingTimeInterval(-10 * 60), now: now) == "10m")
}

@Test func versionIsPinned() {
    #expect(ClearTreeVersion == "0.1.0")
}
