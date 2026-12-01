import Foundation
import Testing
@testable import ClearTreeCore

@Test func verdictOrdering() {
    #expect(Verdict.safe < .review && Verdict.review < .keep)
}

@Test func hardBlocks() {
    #expect(Reason.mainWorktree.isHardBlock)
    #expect(Reason.runningProcess(name: "claude", pid: 1).isHardBlock)
    #expect(!Reason.locked.isHardBlock)
}

@Test func reasonText() {
    #expect(Reason.uncommittedChanges(count: 2).text == "2 changed files not committed")
    #expect(Reason.uncommittedChanges(count: 1).text == "1 changed file not committed")
}

@Test func preservationUnconfirmedReason() {
    #expect(!Reason.preservationUnconfirmed.isHardBlock)
    #expect(Reason.preservationUnconfirmed.text == "Clear Tree couldn't confirm this work exists anywhere else")
}

@Test func recentActivityText() {
    #expect(Reason.recentActivity(Date()).text == "Used in the last two days")
}
