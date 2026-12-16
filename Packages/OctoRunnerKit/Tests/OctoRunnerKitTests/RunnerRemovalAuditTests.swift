@testable import AppShellFeature
import CoreModels
import Foundation
import Testing

struct RunnerRemovalAuditTests {
    @Test("Removing a runner is recorded without claiming it belonged to a pool")
    func removalEntryDoesNotMentionPools() {
        let id = UUID()
        let entry = RunnerRemovalAudit.removedEntry(name: "build-1", id: id, actorLogin: "fixture")
        #expect(entry.title == "Runner Removed")
        #expect(entry.summary == "Removed runner build-1 (\(id.uuidString)) from OctoRunner")
        #expect(!entry.title.localizedCaseInsensitiveContains("pool"))
        #expect(!entry.summary.localizedCaseInsensitiveContains("pool"))
        #expect(entry.targetRunnerName == "build-1")
        #expect(entry.actorAccountLogin == "fixture")
    }
}
