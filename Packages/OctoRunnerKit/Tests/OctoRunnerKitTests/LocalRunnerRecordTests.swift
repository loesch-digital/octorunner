@testable import AppShellFeature
import CoreModels
import Foundation
import RunnerEngine
import SwiftData
@testable import SyncKit
import Testing

@MainActor
struct LocalRunnerRecordTests {
    private static var containers: [ModelContainer] = []

    private func context() throws -> ModelContext {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        Self.containers.append(container)
        return container.mainContext
    }

    private func discovered(version: String? = nil) throws -> DiscoveredLocalRunner {
        let root = URL(filePath: "/tmp/managed/Mac-1")
        return .init(rootDirectory: root, config: .init(agentId: 21, agentName: "Mac-1",
            gitHubUrl: try #require(URL(string: "https://github.com/example/repo"))),
            workDirectory: root.appending(path: "_work"), runnerVersion: version, listenerPID: nil, isWorkerActive: false)
    }

    @Test("A runner in the managed folder without a record stays managed", arguments: [RunnerExecutionMode.launchAgent, .direct])
    func managedRunner(mode: RunnerExecutionMode) throws {
        let context = try context()
        let preferences = try TestDefaults.make()
        // An earlier version imported it as a foreign runner.
        _ = try LocalRunnerImportStore.upsert([discovered()], into: context, preferences: preferences)
        let runner = try #require(try context.fetch(FetchDescriptor<RunnerEntity>()).first)
        #expect(runner.executionMode == .external)
        _ = try LocalRunnerImportStore.upsert([discovered()], into: context, preferences: preferences,
            managedModes: ["/tmp/managed/Mac-1": mode])
        #expect(!runner.isImportedLocal && runner.executionMode == mode)
        #expect(runner.serviceLabel == RunnerServiceLabel.forRunner(named: "Mac-1"))
    }

    @Test("Looking at the folder again keeps a version that cannot be read there")
    func keepsVersion() throws {
        let context = try context()
        let preferences = try TestDefaults.make()
        _ = try LocalRunnerImportStore.upsert([discovered(version: "2.330.0")], into: context, preferences: preferences)
        _ = try LocalRunnerImportStore.upsert([discovered()], into: context, preferences: preferences)
        #expect(try context.fetch(FetchDescriptor<RunnerEntity>()).first?.runnerVersion == "2.330.0")
    }

    @Test("A failed save is an error and not an empty result")
    func failedSave() throws {
        let context = try context()
        #expect(throws: CocoaError.self) {
            try LocalRunnerImportStore.upsert([discovered()], into: context, preferences: TestDefaults.make(),
                save: { _ in throw CocoaError(.fileWriteOutOfSpace) })
        }
    }

    @Test("The version is found in a folder with a space in its path")
    func versionBelowSpace() async throws {
        let home = canonicalTemporaryDirectory().appending(path: "home \(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appending(path: AppIdentity.managedRunnersPath + "/one")
        try FileManager.default.createDirectory(at: root.appending(path: "bin.2.330.0"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root.appending(path: "bin").path, withDestinationPath: "bin.2.330.0")
        try JSONEncoder().encode(discovered().config).write(to: root.appending(path: ".runner"))
        let runners = try await LocalRunnerDiscoveryActor(homeDirectory: home, sampler: NoProcesses()).discoverAllLocalRunners()
        #expect(runners.first?.runnerVersion == "2.330.0")
    }

    @Test("Opening the store creates only its own folder and ignores databases of other apps")
    func ownStore() throws {
        let support = canonicalTemporaryDirectory().appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let foreign = support.appending(path: "default.store")
        try Data("another app".utf8).write(to: foreign)
        let store = support.appending(path: "octorunner/octorunner.store")
        let container = try OctoRunnerPersistence.makeSharedContainer(storeURL: store)
        #expect(try container.mainContext.fetchCount(FetchDescriptor<RunnerEntity>()) == 0)
        #expect(try Data(contentsOf: foreign) == Data("another app".utf8))
        // Asking for the location has no side effects.
        let before = FileManager.default.fileExists(atPath: AppIdentity.supportDirectory.path)
        _ = OctoRunnerPersistence.defaultStoreURL
        #expect(FileManager.default.fileExists(atPath: AppIdentity.supportDirectory.path) == before)
    }

    @Test("An unchanged check writes nothing, and a full disk does not hide the runner state")
    func healthWithoutWrites() async throws {
        let context = try context()
        let runner = RunnerEntity(name: "Mac", scopeUrl: try #require(URL(string: "https://github.com/example/repo")), status: .offline,
            workDirectory: URL(filePath: "/tmp/mac/_work"), rootDirectoryPath: "/tmp/mac")
        context.insert(runner)
        try context.save()
        let preferences = AppPreferencesStore(defaults: try TestDefaults.make())
        final class Disk { var saves = 0, isFull = true }
        let disk = Disk()
        let monitor = RunnerHealthMonitor(notifications: AppNotificationsController(preferences: preferences, client: SilentNotifications()),
            sampler: OneListener(), save: { context in
                disk.saves += 1
                if disk.isFull { throw CocoaError(.fileWriteOutOfSpace) }
                try context.save()
            })
        await monitor.refresh(in: context)
        #expect(monitor.health(at: .now) == .healthy && !monitor.isStatusUnknown)
        disk.isFull = false
        await monitor.refresh(in: context)
        #expect(disk.saves == 2 && !context.hasChanges)
        await monitor.refresh(in: context)
        #expect(disk.saves == 2 && !context.hasChanges)
        #expect(monitor.lastObserved(runner.id) != nil)
    }

    @Test("After history cleanup a removed failure is no longer listed as reviewed")
    func removedReviewKeys() throws {
        let context = try context()
        let job = JobRunEntity(githubRunId: 42, workflowName: "CI", repositoryFullName: "example/repo", branchName: "main", commitSha: "")
        job.sourceRaw = "github"; job.recordKindRaw = "job"; job.githubJobId = 100; job.runAttempt = 1
        job.accountGitHubUserID = 7; job.conclusion = "failure"; job.completedAt = .now.addingTimeInterval(-900 * 86_400)
        context.insert(job)
        let key = LocalJobResults.reviewKey(WorkflowHistoryEntry(job))
        try context.save()
        #expect(try HistoryRetentionStore.prune(policy: HistoryRetentionPolicy(), reviewed: [key], in: context) == [key])
    }

    @Test("The update check repeats daily and sooner after a failure")
    func updateSchedule() async {
        var results = [false, true]
        var delays: [Duration] = []
        await MainShellView.repeatUpdateCheck(sleep: {
            delays.append($0)
            if delays.count == 2 { throw CancellationError() }
        }, check: { results.removeFirst() })
        #expect(delays == [.seconds(900), .seconds(86_400)])
    }

    @Test("A hidden dashboard takes no host samples")
    func hiddenDashboard() async {
        let sampler = DashboardHostSampler()
        await sampler.run(isVisible: false)
        #expect(sampler.snapshot == nil)
    }
}

private struct NoProcesses: RunnerProcessSampling {
    func sample() async throws -> [String: RunnerProcessPresence] { [:] }
}

private struct OneListener: RunnerProcessSampling {
    func sample() async throws -> [String: RunnerProcessPresence] { ["/tmp/mac": RunnerProcessPresence(listenerPID: 42)] }
}

private struct SilentNotifications: AppNotificationClient {
    func authorizationStatus() async -> NotificationAuthorizationState { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func deliver(_ event: AppNotificationEvent, soundEnabled: Bool) async throws {}
}
