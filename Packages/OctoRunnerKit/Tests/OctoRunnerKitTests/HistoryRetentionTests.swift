import CoreModels
import Foundation
import GitHubAPI
import SwiftData
import Testing
@testable import AppShellFeature

@MainActor
struct HistoryRetentionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func preferencesPersistIndependently() throws {
        let suite = "history-retention-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferencesStore(defaults: defaults)
        #expect(preferences.historyRetention.jobDays == 90)
        #expect(preferences.historyRetention.auditDays == 365)
        preferences.historyRetention.jobDays = nil
        preferences.historyRetention.auditDays = 30
        let restored = AppPreferencesStore(defaults: defaults)
        #expect(restored.historyRetention.jobDays == nil)
        #expect(restored.historyRetention.auditDays == 30)
    }

    @Test func prunePreservesActiveAndUnreviewedAttempts() throws {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        let context = container.mainContext
        let runner = RunnerEntity(name: "local", scopeUrl: try #require(URL(string: "https://github.com/example/project")),
                                  workDirectory: URL(fileURLWithPath: "/tmp/example"))
        runner.githubRunnerId = 42
        context.insert(runner)
        let expired = record(1, daysAgo: 91)
        let boundary = record(2, daysAgo: 90)
        let active = record(3, daysAgo: 200, status: "in_progress")
        let workflow = record(4, daysAgo: 200)
        let failure = record(4, daysAgo: 200)
        failure.recordKindRaw = "job"
        failure.githubJobId = 44
        failure.githubRunnerIDSnapshot = 42
        failure.runnerNameSnapshot = runner.name
        failure.conclusion = "failure"
        failure.observedAt = now
        let legacy = JobRunEntity(githubRunId: 99, workflowName: "Legacy", repositoryFullName: "example/project",
                                  branchName: "main", commitSha: "", startedAt: daysAgo(100), runner: runner)
        let oldAudit = AuditLogEntity(timestamp: daysAgo(366), title: "expired", summary: "")
        let newAudit = AuditLogEntity(timestamp: daysAgo(365), title: "keep", summary: "")
        [expired, boundary, active, workflow, failure, legacy].forEach { context.insert($0) }
        [oldAudit, newAudit].forEach { context.insert($0) }
        try context.save()

        try HistoryRetentionStore.prune(policy: HistoryRetentionPolicy(), reviewed: [], now: now, in: context)
        #expect(Set(try context.fetch(FetchDescriptor<JobRunEntity>()).map(\.id)) == Set([boundary, active, workflow, failure].map(\.id)))
        #expect(try context.fetch(FetchDescriptor<AuditLogEntity>()).map(\.title) == ["keep"])

        #expect(LocalJobResults(entries: [workflow, failure].map(WorkflowHistoryEntry.init), runners: [runner],
                                accountID: 5, reviewed: [], now: now).unreviewedFailures.map(\.id) == [failure.id])
        let key = LocalJobResults.reviewKey(WorkflowHistoryEntry(failure))
        try HistoryRetentionStore.prune(policy: HistoryRetentionPolicy(), reviewed: [key], now: now, in: context)
        #expect(Set(try context.fetch(FetchDescriptor<JobRunEntity>()).map(\.id)) == Set([boundary, active].map(\.id)))
    }

    @Test func anExpiredRetryCannotResurfaceAnOlderFailure() throws {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        let context = container.mainContext
        let runner = RunnerEntity(name: "local", scopeUrl: try #require(URL(string: "https://github.com/example/project")),
                                  workDirectory: URL(fileURLWithPath: "/tmp/example"))
        runner.githubRunnerId = 42
        context.insert(runner)
        let original = record(1, daysAgo: 100)
        let failure = record(1, daysAgo: 100)
        failure.recordKindRaw = "job"
        failure.githubJobId = 10
        failure.githubRunnerIDSnapshot = 42
        failure.conclusion = "failure"
        failure.observedAt = now
        let retry = record(1, daysAgo: 99)
        retry.runAttempt = 2
        let unknownCompletion = record(2, daysAgo: 300)
        unknownCompletion.completedAt = nil
        unknownCompletion.createdAt = daysAgo(300)
        [original, failure, retry, unknownCompletion].forEach { context.insert($0) }
        try context.save()
        try HistoryRetentionStore.prune(policy: HistoryRetentionPolicy(), reviewed: [], now: now, in: context)
        let remaining = try context.fetch(FetchDescriptor<JobRunEntity>())
        #expect(remaining.map(\.id) == [unknownCompletion.id])
    }

    @Test func unlimitedJobsStillAllowsAuditCleanup() throws {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(record(1, daysAgo: 500))
        context.insert(AuditLogEntity(timestamp: daysAgo(500), title: "expired", summary: ""))
        try context.save()
        var policy = HistoryRetentionPolicy()
        policy.jobDays = nil
        try HistoryRetentionStore.prune(policy: policy, reviewed: [], now: now, in: context)
        #expect(try context.fetchCount(FetchDescriptor<JobRunEntity>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<AuditLogEntity>()) == 0)
    }

    @Test func refreshingAnOldGitHubPageDoesNotRestoreExpiredRecords() async throws {
        let suite = "history-refresh-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferencesStore(defaults: defaults)
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        let context = container.mainContext
        let date = ISO8601DateFormatter().string(from: daysAgo(100))
        let payload = """
            {"id":42,"status":"completed","conclusion":"success","run_attempt":1,"created_at":"\(date)"}
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let run = try decoder.decode(GitHubWorkflowRunDTO.self, from: Data(payload.utf8))
        let page = WorkflowHistoryPage(runs: [WorkflowRunDetails(run: run, jobs: [])], nextPage: nil,
                                       rateLimit: nil, observedAt: now)
        let model = WorkflowHistoryViewModel(loader: FixedRetentionHistoryPage(page: page))
        let selection = WorkflowHistorySelection(accountID: 5, keychainAccountKey: "fixture-account", repository: "example/project")
        try model.select(selection, in: context)

        await model.load(in: context, now: now, preferences: preferences)
        #expect(model.error == nil)
        #expect(model.entries.isEmpty)
        #expect(try context.fetchCount(FetchDescriptor<JobRunEntity>()) == 0)

        preferences.historyRetention.jobDays = nil
        await model.load(in: context, refresh: true, now: now, preferences: preferences)
        #expect(model.error == nil)
        #expect(model.entries.map(\.githubRunID) == [42])
        #expect(try context.fetchCount(FetchDescriptor<JobRunEntity>()) == 1)
    }

    @Test func maintenancePrunesHistoryEvenInManualFileCleanupMode() async throws {
        let suite = "history-maintenance-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferencesStore(defaults: defaults)
        #expect(preferences.storagePolicy.pruningMode == .manual)
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(AuditLogEntity(timestamp: Date.now.addingTimeInterval(-400 * 86_400), title: "expired", summary: ""))
        try context.save()
        let controller = StorageMaintenanceController(preferences: preferences)
        controller.start(container: container)
        defer { controller.stop() }
        let deadline = ContinuousClock.now + .seconds(2)
        while try context.fetchCount(FetchDescriptor<AuditLogEntity>()) > 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try context.fetchCount(FetchDescriptor<AuditLogEntity>()) == 0)
    }

    private func record(_ run: Int64, daysAgo: Double, status: String = "completed") -> JobRunEntity {
        let record = JobRunEntity(githubRunId: run, workflowName: "Build", repositoryFullName: "example/project",
                                  branchName: "main", commitSha: "", statusRaw: status, startedAt: self.daysAgo(daysAgo))
        record.accountGitHubUserID = 5
        record.runAttempt = 1
        record.sourceRaw = "github"
        record.completedAt = status == "completed" ? self.daysAgo(daysAgo) : nil
        return record
    }

    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
}

private struct FixedRetentionHistoryPage: WorkflowHistoryLoading {
    let page: WorkflowHistoryPage

    func page(selection: WorkflowHistorySelection, nextPage: URL?, completedAttempts: Set<String>) async throws -> WorkflowHistoryPage {
        page
    }
}
