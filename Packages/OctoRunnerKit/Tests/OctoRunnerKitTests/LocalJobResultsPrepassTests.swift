@testable import AppShellFeature
import CoreModels
import Foundation
import SwiftData
import Testing

/// The entity-based initializer converts only rows that can influence the result. It must never differ from
/// converting every row first.
@MainActor
struct LocalJobResultsPrepassTests {
    private static var containers: [ModelContainer] = []
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Randomized histories give the same results as converting every row", arguments: Array(1...25))
    func matchesFullConversion(seed: Int) throws {
        var random = SeededGenerator(seed: UInt64(seed))
        let context = try makeContext()
        let runners = makeRunners(in: context)
        let jobs = (0..<300).map { _ in randomJob(&random, runners: runners, in: context) }
        try context.save()

        for accountID: Int64? in [7, 8, nil] {
            let expected = LocalJobResults(entries: jobs.map(WorkflowHistoryEntry.init), runners: runners,
                                           accountID: accountID, reviewed: [], now: now)
            let actual = LocalJobResults(jobs: jobs, runners: runners, accountID: accountID, reviewed: [], now: now)
            assertEqual(actual, expected, runners: runners, jobs: jobs)

            let reviewed = Set(expected.unreviewedFailures.enumerated().filter { $0.offset.isMultiple(of: 2) }
                .map { LocalJobResults.reviewKey($0.element) })
            let expectedReviewed = LocalJobResults(entries: jobs.map(WorkflowHistoryEntry.init), runners: runners,
                                                   accountID: accountID, reviewed: reviewed, now: now)
            let actualReviewed = LocalJobResults(jobs: jobs, runners: runners, accountID: accountID, reviewed: reviewed, now: now)
            assertEqual(actualReviewed, expectedReviewed, runners: runners, jobs: jobs)
        }
    }

    @Test("A re-run on a foreign runner still supersedes an older local failure")
    func foreignRerunSupersedesFailure() throws {
        let context = try makeContext()
        let runners = makeRunners(in: context)
        let failed = job(run: 5, attempt: 1, kind: "job", status: "completed", conclusion: "failure", runnerID: 31, in: context)
        let foreignRerun = job(run: 5, attempt: 2, kind: "job", status: "completed", conclusion: "success", runnerID: 99, in: context)
        let results = LocalJobResults(jobs: [failed, foreignRerun], runners: runners, accountID: 7, reviewed: [], now: now)
        #expect(results.unreviewedFailures.isEmpty)
        let full = LocalJobResults(entries: [failed, foreignRerun].map(WorkflowHistoryEntry.init), runners: runners,
                                   accountID: 7, reviewed: [], now: now)
        #expect(full.unreviewedFailures.isEmpty)
    }

    @Test("A completed newer workflow attempt still supersedes an older local failure")
    func completedWorkflowSupersedesFailure() throws {
        let context = try makeContext()
        let runners = makeRunners(in: context)
        let failed = job(run: 6, attempt: 1, kind: "job", status: "completed", conclusion: "failure", runnerID: 31, in: context)
        let newerWorkflow = job(run: 6, attempt: 2, kind: "workflow", status: "completed", conclusion: "success", runnerID: nil, in: context)
        let results = LocalJobResults(jobs: [failed, newerWorkflow], runners: runners, accountID: 7, reviewed: [], now: now)
        #expect(results.unreviewedFailures.isEmpty)
    }

    @Test("A local failure of the latest attempt is still reported")
    func latestFailureIsReported() throws {
        let context = try makeContext()
        let runners = makeRunners(in: context)
        let failed = job(run: 7, attempt: 1, kind: "job", status: "completed", conclusion: "failure", runnerID: 31, in: context)
        let results = LocalJobResults(jobs: [failed], runners: runners, accountID: 7, reviewed: [], now: now)
        #expect(results.unreviewedFailures.map(\.githubRunID) == [7])
    }

    // MARK: - Helpers

    private func assertEqual(_ actual: LocalJobResults, _ expected: LocalJobResults, runners: [RunnerEntity], jobs: [JobRunEntity]) {
        #expect(actual.unreviewedFailures.map(\.id) == expected.unreviewedFailures.map(\.id))
        #expect(actual.latestByRunner.mapValues(\.id) == expected.latestByRunner.mapValues(\.id))
        for runner in runners {
            #expect(actual.runningJob(for: runner.id, at: now)?.id == expected.runningJob(for: runner.id, at: now)?.id)
        }
        #expect(actual.runningWorkflowCount(at: now) == expected.runningWorkflowCount(at: now))
        #expect(actual.runningWorkflowCount(at: now, repositories: ["acme/app"]) == expected.runningWorkflowCount(at: now, repositories: ["acme/app"]))
        for entry in jobs.map(WorkflowHistoryEntry.init) {
            #expect(actual.workflow(for: entry)?.id == expected.workflow(for: entry)?.id)
        }
    }

    private func makeContext() throws -> ModelContext {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        Self.containers.append(container)
        return container.mainContext
    }

    private func makeRunners(in context: ModelContext) -> [RunnerEntity] {
        let specs: [(String, RunnerScopeType, String, Int64?)] = [
            ("app-runner", .repository, "https://github.com/acme/app", 31),
            ("lib-runner", .repository, "https://github.com/acme/lib", 31),
            ("org-runner", .organization, "https://github.com/acme", 32),
            ("unregistered", .repository, "https://github.com/acme/app", nil)
        ]
        return specs.map { name, scope, url, id in
            let runner = RunnerEntity(name: name, scopeType: scope, scopeUrl: URL(string: url)!, workDirectory: URL(fileURLWithPath: "/tmp/unused"))
            runner.githubRunnerId = id
            context.insert(runner)
            return runner
        }
    }

    private func job(run: Int64, attempt: Int?, kind: String, status: String, conclusion: String?, runnerID: Int64?,
                     in context: ModelContext) -> JobRunEntity {
        let entity = JobRunEntity(githubRunId: run, workflowName: "CI", repositoryFullName: "acme/app", branchName: "main", commitSha: "abc")
        entity.sourceRaw = "github"; entity.recordKindRaw = kind; entity.statusRaw = status; entity.conclusion = conclusion
        entity.accountGitHubUserID = 7; entity.runAttempt = attempt
        entity.githubJobId = kind == "job" ? run * 10 + Int64(attempt ?? 0) : nil
        entity.githubRunnerIDSnapshot = runnerID
        entity.completedAt = status == "completed" ? now.addingTimeInterval(-60) : nil
        entity.observedAt = now
        context.insert(entity)
        return entity
    }

    private func randomJob(_ random: inout SeededGenerator, runners: [RunnerEntity], in context: ModelContext) -> JobRunEntity {
        let repos = ["acme/app", "Acme/App", "acme/lib", "other/x"]
        let statuses = ["queued", "in_progress", "completed", "completed", "completed"]
        let conclusions: [String?] = ["success", "failure", "cancelled", "timed_out", nil]
        let status = statuses.randomElement(using: &random)!
        let entity = JobRunEntity(githubRunId: Int64.random(in: 1...25, using: &random), workflowName: "CI",
                                  repositoryFullName: repos.randomElement(using: &random)!, branchName: "main", commitSha: "abc")
        entity.sourceRaw = "github"
        entity.recordKindRaw = Bool.random(using: &random) ? "job" : "workflow"
        entity.statusRaw = status
        entity.conclusion = status == "completed" ? conclusions.randomElement(using: &random)! : nil
        entity.accountGitHubUserID = [7, 7, 7, 8, nil].randomElement(using: &random)!
        entity.runAttempt = [nil, 1, 1, 2, 3].randomElement(using: &random)!
        entity.githubJobId = entity.recordKindRaw == "job" && Int.random(in: 0..<10, using: &random) > 0 ? Int64.random(in: 1...400, using: &random) : nil
        entity.githubRunnerIDSnapshot = [nil, 31, 31, 32, 99, 0].randomElement(using: &random)!
        if entity.githubRunnerIDSnapshot == nil, Bool.random(using: &random) { entity.runner = runners.randomElement(using: &random) }
        let offset = Double(Int.random(in: -600...20, using: &random))
        entity.completedAt = status == "completed" ? now.addingTimeInterval(offset) : nil
        entity.observedAt = Bool.random(using: &random) ? now.addingTimeInterval(offset + Double(Int.random(in: -10...30, using: &random))) : nil
        context.insert(entity)
        return entity
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
