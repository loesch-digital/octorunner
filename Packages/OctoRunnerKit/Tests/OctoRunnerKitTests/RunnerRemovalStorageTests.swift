import Foundation
@testable import RunnerEngine
import SyncKit
import Testing

struct RunnerRemovalStorageTests {
    @Test(arguments: [false, true])
    func visitsEachOwnedDirectoryOnce(separate: Bool) async throws {
        let fixture = try RemovalStorageFixture(separate: separate)
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let storage = fixture.storage
        let paths = try await storage.inspect(root: fixture.root, registration: fixture.config)
        #expect(paths.root == fixture.root)
        #expect(paths.work.path == fixture.work.path)
        try await storage.moveToTrash(paths)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.work.path))
        try await storage.moveToTrash(paths)
    }

    @Test func rejectsWorkspaceReplacedByALink() async throws {
        let fixture = try RemovalStorageFixture(separate: true)
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let storage = fixture.storage
        let paths = try await storage.inspect(root: fixture.root, registration: fixture.config)
        try FileManager.default.removeItem(at: fixture.work)
        let unrelated = fixture.base.appending(path: "unrelated")
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: fixture.work, withDestinationURL: unrelated)
        await #expect(throws: RunnerSupervisionError.notManaged) { try await storage.moveToTrash(paths) }
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(FileManager.default.fileExists(atPath: fixture.root.path))
    }
}

private struct RemovalStorageFixture {
    let base: URL
    let managed: URL
    let workspaceBase: URL
    let root: URL
    let work: URL
    let config: LocalDotRunnerConfig

    init(separate: Bool) throws {
        let realTemp = try #require(realpath(FileManager.default.temporaryDirectory.path(), nil))
        defer { free(realTemp) }
        base = URL(filePath: String(cString: realTemp)).appending(path: "Removal-\(UUID())")
        managed = base.appending(path: "runners")
        workspaceBase = base.appending(path: "workspaces")
        root = managed.appending(path: "example-runner")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if separate {
            work = try RunnerWorkspaceDirectory.reserve(for: root, in: workspaceBase).url
        } else {
            work = root.appending(path: "_work")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        }
        config = .init(agentId: 42, agentName: "example-runner", gitHubUrl: URL(string: "https://github.com/example/build")!,
            workFolder: separate ? LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: work) : "_work")
        try JSONEncoder().encode(config).write(to: root.appending(path: ".runner"))
        try Data("fixture".utf8).write(to: root.appending(path: ".credentials"))
        try Data("fixture".utf8).write(to: root.appending(path: "run.sh"))
    }

    var storage: RunnerRemovalStorage {
        .init(managedRoot: managed, workspaceBase: workspaceBase, trash: {
            try FileManager.default.removeItem(at: $0)
        })
    }
}
