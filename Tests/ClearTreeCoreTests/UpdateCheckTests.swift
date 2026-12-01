import Foundation
import Testing
@testable import ClearTreeCore

@Test func newerPatchMinorMajor() {
    #expect(UpdateCheck.isNewer("v1.2.0", than: "1.1.9"))
    #expect(UpdateCheck.isNewer("1.10.0", than: "1.9.0"))
    #expect(UpdateCheck.isNewer("2.0.0", than: "1.99.99"))
}

@Test func sameOrOlderIsNotNewer() {
    #expect(!UpdateCheck.isNewer("1.0.0", than: "1.0.0"))
    #expect(!UpdateCheck.isNewer("1.0.0", than: "1.0.1"))
    #expect(!UpdateCheck.isNewer("v0.9.0", than: "0.10.0"))
}

@Test func missingComponentsCountAsZero() {
    #expect(!UpdateCheck.isNewer("1.2", than: "1.2.0"))
    #expect(!UpdateCheck.isNewer("1.2.0", than: "1.2"))
    #expect(UpdateCheck.isNewer("1.2.1", than: "1.2"))
}

@Test func preReleaseSuffixIsIgnored() {
    #expect(!UpdateCheck.isNewer("1.2.0-beta.1", than: "1.2.0"))
    #expect(UpdateCheck.isNewer("1.3.0-rc1", than: "1.2.0"))
}

@Test func parsesReleaseJSON() throws {
    let json = #"{"tag_name":"v0.2.0","html_url":"https://github.com/akshtjain/clear-tree/releases/tag/v0.2.0","name":"x"}"#
    let parsed = try #require(UpdateCheck.parse(Data(json.utf8)))
    #expect(parsed.version == "0.2.0")
    #expect(parsed.url.absoluteString == "https://github.com/akshtjain/clear-tree/releases/tag/v0.2.0")
}

@Test func parseRejectsBadBodies() {
    #expect(UpdateCheck.parse(Data("not json".utf8)) == nil)
    #expect(UpdateCheck.parse(Data(#"{"message":"Not Found"}"#.utf8)) == nil)
}
