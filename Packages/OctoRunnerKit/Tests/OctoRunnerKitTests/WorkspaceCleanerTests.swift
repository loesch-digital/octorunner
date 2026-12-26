import Foundation
import Darwin
@testable import RunnerEngine
import Testing
import SyncKit

struct WorkspaceCleanerTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test("Cleaner measures real bytes and removes old stopped workspaces while retaining tools, configuration and newest log")
    func cleanup() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(snapshot.logicalBytesByCategory["workspaces"] == 8)
        #expect(Set(snapshot.candidates.map(\.relativePath)) == ["_work/repo", "_diag/Runner_old.log"])
        let report = try await cleaner.clean(snapshot.candidates, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: true), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(report.removedCount == 2)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "_work/repo").path()))
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "_work/_tool/cache").path()))
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "_diag/Runner_newest.log").path()))
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: ".credentials").path()))
    }

    @Test("Old build slots and package caches in a recently used workspace expire independently")
    func nestedBuildCaches() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let repo = fixture.root.appending(path: "_work/repo")
        let old = now.addingTimeInterval(-15 * 86_400)
        let recent = now.addingTimeInterval(-13 * 86_400)
        for (path, date) in [("DerivedData/old-slot", old), ("DerivedData/recent-slot", recent), ("SPMCache", old), ("checkout/DerivedData/keep", old)] {
            let directory = repo.appending(path: path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: "build")
            try Data([1]).write(to: file)
            for url in [file, directory] {
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path())
            }
        }
        try FileManager.default.setAttributes([.modificationDate: recent], ofItemAtPath: repo.path())
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 14, logRetentionDays: 14, now: now)
        let caches = snapshot.candidates.filter { $0.relativePath.hasPrefix("_work/") }
        #expect(Set(caches.map(\.relativePath)) == ["_work/repo/DerivedData/old-slot", "_work/repo/SPMCache"])
        let busy = try await cleaner.clean(caches, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: false), workspaceAgeDays: 14, logRetentionDays: 14, now: now)
        #expect(busy.removedCount == 0)
        let report = try await cleaner.clean(caches, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: true), workspaceAgeDays: 14, logRetentionDays: 14, now: now)
        #expect(report.removedCount == 2)
        #expect(report.removedLogicalBytes == 2)
        for path in ["DerivedData/old-slot", "SPMCache"] {
            #expect(!FileManager.default.fileExists(atPath: repo.appending(path: path).path()))
        }
        for path in ["DerivedData/recent-slot/build", "checkout/DerivedData/keep/build", "data"] {
            #expect(FileManager.default.fileExists(atPath: repo.appending(path: path).path()))
        }
    }

    @Test("A workspace outside the installation is measured and pruned while the runner is stopped")
    func separateWorkspace() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let workspaceBase = fixture.base.appending(path: "workspaces")
        let workspace = try RunnerWorkspaceDirectory.reserve(for: fixture.root, in: workspaceBase).url
        let legacy = fixture.root.appending(path: "_work")
        for entry in try FileManager.default.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil) {
            try FileManager.default.moveItem(at: entry, to: workspace.appending(path: entry.lastPathComponent))
        }
        let config = LocalDotRunnerConfig(agentId: 1, agentName: "runner",
            gitHubUrl: URL(string: "https://github.com/example/repo")!, workFolder: LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: workspace))
        try JSONEncoder().encode(config).write(to: fixture.root.appending(path: ".runner"))

        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base, baseWorkspacesDirectory: workspaceBase)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(snapshot.logicalBytesByCategory["workspaces"] == 8)
        #expect(snapshot.candidates.contains { $0.relativePath == "_work/repo" })
        let report = try await cleaner.clean(snapshot.candidates, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: true), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(report.removedCount == 2)
        #expect(!FileManager.default.fileExists(atPath: workspace.appending(path: "repo").path()))
        #expect(FileManager.default.fileExists(atPath: workspace.appending(path: "_tool/cache").path()))
    }

    @Test("Workspace allocation isolates runner names with spaces and rejects an existing workspace")
    func dedicatedWorkspacePaths() throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let base = fixture.base.appending(path: "workspaces")
        let first = fixture.base.appending(path: "My Runner")
        let second = fixture.base.appending(path: "My-Runner")
        let firstWorkspace = try RunnerWorkspaceDirectory.reserve(for: first, in: base).url
        let secondWorkspace = try RunnerWorkspaceDirectory.reserve(for: second, in: base).url
        #expect(firstWorkspace != secondWorkspace)
        #expect(firstWorkspace.path().hasPrefix("/"))
        let containsWhitespace = firstWorkspace.path().contains(where: \.isWhitespace)
        #expect(!containsWhitespace)
        #expect(throws: RunnerEngineError.self) {
            try RunnerWorkspaceDirectory.reserve(for: first, in: base)
        }
        #expect(throws: RunnerEngineError.self) {
            try RunnerWorkspaceDirectory.reserve(for: first, in: fixture.base.appending(path: "work spaces"))
        }
        let link = fixture.base.appending(path: "linked-workspaces")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base)
        #expect(throws: RunnerEngineError.self) {
            try RunnerWorkspaceDirectory.reserve(for: first, in: link)
        }
    }

    @Test("Loaded or unknown runner state never authorizes deletion")
    func activeRunner() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        let report = try await cleaner.clean(snapshot.candidates, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: false), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(report.removedCount == 0)
        #expect(report.skippedCount == snapshot.candidates.count)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "_work/repo/data").path()))
    }

    @Test("Symlink targets outside the managed roots are never measured or deleted")
    func symlinks() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let outside = fixture.base.deletingLastPathComponent().appending(path: "outside-\(UUID())")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data(repeating: 1, count: 100).write(to: outside.appending(path: "keep"))
        try FileManager.default.createSymbolicLink(at: fixture.root.appending(path: "_work/linked"), withDestinationURL: outside)
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(!snapshot.candidates.contains { $0.relativePath.contains("linked") })
        #expect(snapshot.logicalBytesByCategory["workspaces"] == 8)
        _ = try await cleaner.clean(snapshot.candidates, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: true), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(try Data(contentsOf: outside.appending(path: "keep")).count == 100)
    }

    @Test("A symlink ancestor above the managed base is rejected before measuring or deleting")
    func symlinkAncestor() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let link = fixture.base.deletingLastPathComponent().appending(path: "storage-link-\(UUID())")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.base)
        defer { try? FileManager.default.removeItem(at: link) }
        let nestedBase = link.appending(path: "nested/runners")
        let root = nestedBase.appending(path: "runner")
        try FileManager.default.createDirectory(at: root.appending(path: "_work"), withIntermediateDirectories: true)
        let linkedRunner = ManagedStorageRunner(id: UUID(), root: root, serviceLabel: "io.octorunner.agent.fixture")
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: nestedBase)
        let snapshot = try await cleaner.inspect(runners: [linkedRunner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(snapshot.candidates.isEmpty && snapshot.logicalBytesByCategory.isEmpty)
        #expect(snapshot.incompleteRunnerIDs == [linkedRunner.id])
    }

    @Test("One huge or broken runner does not stop measuring and cleaning the others")
    func incompleteRunner() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let large = fixture.base.appending(path: "large")
        let old = [FileAttributeKey.modificationDate: now.addingTimeInterval(-3_000_000)]
        for index in 0..<20 {
            let file = large.appending(path: "_work/huge/file-\(index)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: file)
            try FileManager.default.setAttributes(old, ofItemAtPath: file.path)
        }
        try FileManager.default.setAttributes(old, ofItemAtPath: large.appending(path: "_work/huge").path)
        let largeRunner = ManagedStorageRunner(id: UUID(), root: large, serviceLabel: "fixture")
        let missing = ManagedStorageRunner(id: UUID(), root: fixture.base.appending(path: "missing"), serviceLabel: "fixture")
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base, maximumEntries: 10)
        let snapshot = try await cleaner.inspect(runners: [largeRunner, missing, fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(snapshot.incompleteRunnerIDs == [largeRunner.id, missing.id])
        #expect(Set(snapshot.candidates.map(\.runnerID)) == [fixture.runner.id])
        #expect(snapshot.candidates.count == 2)
    }

    @Test("Cleaning one item measures only that item again")
    func boundedRevalidation() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        for index in 0..<50 {
            try Data([1]).write(to: fixture.root.appending(path: "_work/_tool/file-\(index)"))
        }
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        let before = await cleaner.measuredEntries
        let report = try await cleaner.clean(snapshot.candidates, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: true), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(report.removedCount == 2)
        // The log and the workspace with its one file, each twice.
        #expect(await cleaner.measuredEntries - before == 6)
    }

    @Test("An item that cannot be removed is skipped and later items are still cleaned")
    func failingItem() async throws {
        let fixture = try StorageFixture(now: now)
        let locked = fixture.root.appending(path: "_work/repo")
        defer {
            _ = chmod(locked.path, 0o700)
            fixture.remove()
        }
        let old = [FileAttributeKey.modificationDate: now.addingTimeInterval(-4_000_000)]
        for path in ["_work/repo/data", "_work/repo"] {
            try FileManager.default.setAttributes(old, ofItemAtPath: fixture.root.appending(path: path).path)
        }
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(snapshot.candidates.first?.relativePath == "_work/repo")
        try #require(chmod(locked.path, 0o500) == 0)
        let report = try await cleaner.clean(snapshot.candidates, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: true), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(report.removedCount == 1 && report.skippedCount == 1)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "_diag/Runner_old.log").path))
    }

    /// Creates its own small disk image, so it needs hdiutil and stays off machines where that is unwanted.
    @Test("Files on a volume mounted inside a workspace are never deleted",
          .enabled(if: ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"))
    func mountedVolume() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let mount = fixture.root.appending(path: "_work/repo/mounted")
        let image = fixture.base.appending(path: "volume.dmg")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        func hdiutil(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/hdiutil")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        try hdiutil(["create", "-size", "5m", "-fs", "HFS+", "-volname", "OctoFixture", image.path])
        try hdiutil(["attach", image.path, "-mountpoint", mount.path, "-nobrowse"])
        defer { try? hdiutil(["detach", mount.path, "-force"]) }
        let kept = mount.appending(path: "keep")
        try Data([1]).write(to: kept)
        let old = [FileAttributeKey.modificationDate: now.addingTimeInterval(-4_000_000)]
        for url in [kept, mount, fixture.root.appending(path: "_work/repo")] {
            try FileManager.default.setAttributes(old, ofItemAtPath: url.path)
        }
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(snapshot.candidates.map(\.relativePath) == ["_diag/Runner_old.log"])
        #expect(snapshot.incompleteRunnerIDs == [fixture.runner.id])
        let parent = RunnerDirectoryFiles.openDirectory(fixture.root.appending(path: "_work"))
        defer { close(parent) }
        let workspace = try #require(RunnerDirectoryFiles.info("repo", in: parent))
        #expect(throws: POSIXError.self) { try RunnerDirectoryFiles.remove("repo", in: parent, expected: workspace) }
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test("A change during the final asynchronous runner check is revalidated")
    func changedDuringStateCheck() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        let report = try await cleaner.clean(snapshot.candidates.filter { $0.relativePath == "_work/repo" }, runners: [fixture.runner], checker: StorageChangingChecker(file: fixture.root.appending(path: "_work/repo/data"), now: now), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(report.removedCount == 0)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "_work/repo/data").path()))
    }

    @Test("Unknown state, duplicate identities and a reached capacity target retain every item")
    func conservativeSkips() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        let unknown = try await cleaner.clean(snapshot.candidates, runners: [fixture.runner], checker: StorageUnknownChecker(), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(unknown.removedCount == 0 && unknown.skippedCount == snapshot.candidates.count)
        let duplicate = try await cleaner.clean(snapshot.candidates, runners: [fixture.runner, fixture.runner], checker: StorageStoppedChecker(stopped: true), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(duplicate.removedCount == 0)
        let capacity = try await cleaner.clean(snapshot.candidates, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: true), workspaceAgeDays: 7, logRetentionDays: 14, now: now, stopWhenAvailableBytes: 0)
        #expect(capacity.removedCount == 0)
    }

    @Test("A workspace changed after preview is revalidated rather than removed")
    func changedSincePreview() async throws {
        let fixture = try StorageFixture(now: now)
        defer { fixture.remove() }
        let cleaner = WorkspaceCleanerActor(baseRunnersDirectory: fixture.base)
        let snapshot = try await cleaner.inspect(runners: [fixture.runner], workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        let candidates = snapshot.candidates.filter { $0.relativePath == "_work/repo" }
        #expect(candidates.count == 1)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: fixture.root.appending(path: "_work/repo/data").path())
        let report = try await cleaner.clean(candidates, runners: [fixture.runner], checker: StorageStoppedChecker(stopped: true), workspaceAgeDays: 7, logRetentionDays: 14, now: now)
        #expect(report.removedCount == 0)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "_work/repo/data").path()))
    }
}

private actor StorageStoppedChecker: StorageRunnerStateChecking {
    let stopped: Bool
    init(stopped: Bool) { self.stopped = stopped }
    func isStopped(_ runner: ManagedStorageRunner) -> Bool { stopped }
}

struct StorageFixture {
    let base: URL
    let root: URL
    let runner: ManagedStorageRunner

    init(now: Date) throws {
        guard let canonical = realpath(FileManager.default.temporaryDirectory.path(), nil) else { throw CocoaError(.fileReadUnknown) }
        defer { free(canonical) }
        base = URL(fileURLWithPath: String(cString: canonical)).appending(path: "storage-fixture-\(UUID())")
        root = base.appending(path: "runner")
        runner = ManagedStorageRunner(id: UUID(), root: root, serviceLabel: "io.octorunner.agent.fixture")
        for (path, bytes) in [("_work/repo/data", 3), ("_work/_tool/cache", 5), ("_diag/Runner_old.log", 7), ("_diag/Runner_newest.log", 11), (".credentials", 13)] {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: bytes).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(path.contains("newest") ? -1_000 : -3_000_000)], ofItemAtPath: url.path())
        }
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3_000_000)], ofItemAtPath: root.appending(path: "_work/repo").path())
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}

private actor StorageChangingChecker: StorageRunnerStateChecking {
    let file: URL
    let now: Date
    var calls = 0
    init(file: URL, now: Date) { self.file = file; self.now = now }
    func isStopped(_ runner: ManagedStorageRunner) throws -> Bool {
        calls += 1
        if calls == 2 { try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path()) }
        return true
    }
}
private actor StorageUnknownChecker: StorageRunnerStateChecking {
    func isStopped(_ runner: ManagedStorageRunner) throws -> Bool { throw CocoaError(.fileReadUnknown) }
}
