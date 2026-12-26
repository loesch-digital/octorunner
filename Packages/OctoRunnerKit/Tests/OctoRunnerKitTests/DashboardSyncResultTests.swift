@testable import AppShellFeature
import Foundation
import Testing

@MainActor
struct DashboardSyncResultTests {
    private static let english = Locale(identifier: "en")

    @Test("A folder without a runner is an error, even when other runners were refreshed", arguments: [0, 2])
    func wrongImportFolder(count: Int) {
        let folder = URL(filePath: "/tmp/not-a-runner", directoryHint: .isDirectory)
        let result = MainShellView.syncResult(count: count, importedFolder: folder, found: ["/tmp/other"], locale: Self.english)
        #expect(result.isError && result.message.contains("not-a-runner"))
        let imported = MainShellView.syncResult(count: count, importedFolder: folder, found: ["/tmp/not-a-runner"], locale: Self.english)
        #expect(!imported.isError)
    }

    @Test("A sync without a chosen folder is never an error")
    func sync() {
        #expect(!MainShellView.syncResult(count: 0, importedFolder: nil, found: [], locale: Self.english).isError)
    }
}
