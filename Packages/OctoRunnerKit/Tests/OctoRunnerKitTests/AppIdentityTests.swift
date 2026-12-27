import CoreModels
import Foundation
@testable import RunnerEngine
import Testing

struct AppIdentityTests {
    @Test("Debug and test builds never use the data of an installed release")
    func isolatedFromRelease() {
        let support = URL.applicationSupportDirectory.path
        #expect(OctoRunnerPersistence.defaultStoreURL.path.hasPrefix(support + "/io.octorunner.macos.debug/"))
        #expect(WorkspaceCleanerActor.managedBaseDirectory.path == support + "/io.octorunner.macos.debug/runners")
        #expect(RunnerWorkspaceDirectory.base.lastPathComponent != "OctoRunnerWorkspaces")
        #expect(!RunnerServiceLabel.forRunner(named: "Mac 1").hasPrefix("io.octorunner.agent."))
    }

    @Test("The Debug bundle has the identity that the package uses for its data")
    func debugBundleIdentifier() throws {
        let project = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../project.yml").standardizedFileURL
        let text = try String(contentsOf: project, encoding: .utf8)
        #expect(text.contains("PRODUCT_BUNDLE_IDENTIFIER: \(AppIdentity.identifier)\n"))
    }
}
