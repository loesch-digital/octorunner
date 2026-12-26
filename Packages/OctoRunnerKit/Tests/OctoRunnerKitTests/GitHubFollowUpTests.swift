@testable import AppShellFeature
import CoreModels
import Foundation
@testable import GitHubAPI
import SecurityKit
import SwiftData
import SyncKit
import Testing

@MainActor
struct GitHubFollowUpTests {
    private static var containers: [ModelContainer] = []
    private let selection = WorkflowHistorySelection(accountID: 7, keychainAccountKey: "fixture", repository: "example/repo")

    private struct Secrets: SecretReading {
        func readSecret(account: String, category: String) async throws -> String? { "synthetic" }
    }

    private func context() throws -> ModelContext {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        Self.containers.append(container)
        return container.mainContext
    }

    @Test("A run that ends outside of the newest page is asked for, stored and no longer pending")
    func finishedOutsideOfTheList() async throws {
        let context = try context()
        let active = try JSONDecoder().decode(GitHubWorkflowRunDTO.self, from: Data(#"{"id":1,"run_attempt":1,"status":"in_progress"}"#.utf8))
        let gone = try JSONDecoder().decode(GitHubWorkflowRunDTO.self, from: Data(#"{"id":2,"run_attempt":1,"status":"in_progress"}"#.utf8))
        for run in [active, gone] {
            try WorkflowHistoryStore.upsert(run: run, jobs: [], repository: "example/repo", accountID: 7,
                observedAt: .now.addingTimeInterval(-60), in: context)
        }
        let transport = CountingTransport { request in
            let path = request.url!.path
            if path.hasSuffix("/runs/1/attempts/1") { return .json(#"{"id":1,"run_attempt":1,"status":"completed","conclusion":"failure"}"#) }
            if path.hasSuffix("/runs/2/attempts/1") { return .json("{}", status: 404) }
            if path.hasSuffix("/runs/1/attempts/1/jobs") {
                return .json(#"{"total_count":1,"jobs":[{"id":100,"run_id":1,"name":"Build","status":"completed","conclusion":"failure"}]}"#)
            }
            if request.url!.query!.contains("status=in_progress") { return .json(#"{"total_count":0,"workflow_runs":[]}"#) }
            return .json(#"{"total_count":40,"workflow_runs":[{"id":50,"status":"queued"}]}"#)
        }
        let loader = GitHubWorkflowHistoryLoader(client: GitHubActionsClient(transport: transport), secrets: Secrets(), includesActiveRuns: true)
        let model = WorkflowHistoryViewModel(loader: loader)
        await model.refreshRepositories([selection], in: context)
        #expect(model.error == nil && model.repositoryFailures.isEmpty)
        let stored = model.entries.filter { $0.recordKind == "workflow" }
        #expect(stored.first { $0.githubRunID == 1 }?.conclusion == "failure")
        #expect(stored.first { $0.githubRunID == 2 }?.status == "unknown")
        #expect(model.entries.contains { $0.recordKind == "job" && $0.githubJobID == 100 })
        let first = await transport.paths.count
        await model.refreshRepositories([selection], in: context)
        // Neither run is pending any more: only the two lists are read again.
        #expect(await transport.paths.count - first == 2)
    }

    @Test("Pull requests of a stored finished run are not looked up again")
    func noRepeatedPullRequestLookup() async throws {
        let sha = String(repeating: "a", count: 40)
        let transport = CountingTransport { _ in
            .json("{\"total_count\":1,\"workflow_runs\":[{\"id\":42,\"run_attempt\":1,\"event\":\"pull_request\",\"status\":\"completed\",\"head_sha\":\"\(sha)\",\"pull_requests\":[]}]}")
        }
        let loader = GitHubWorkflowHistoryLoader(client: GitHubActionsClient(transport: transport), secrets: Secrets())
        _ = try await loader.page(selection: selection, nextPage: nil, completedAttempts: ["42/1"])
        #expect(await transport.paths.count == 1)
    }

    @Test("Importing the same finished run again changes nothing")
    func unchangedImport() throws {
        let context = try context()
        let run = try JSONDecoder().decode(GitHubWorkflowRunDTO.self, from: Data(#"{"id":42,"run_attempt":1,"status":"completed","conclusion":"success","pull_requests":[]}"#.utf8))
        func stage(complete: Bool) throws {
            try WorkflowHistoryStore.stage(run: run, jobs: [], repository: "example/repo", accountID: 7, jobsComplete: complete,
                observedAt: .now, in: context)
        }
        try stage(complete: true)
        try context.save()
        try stage(complete: false)
        #expect(!context.hasChanges)
    }

    @Test("A batch converts the history once, and pollers share recent responses")
    func sharedPolling() async throws {
        let context = try context()
        let transport = CountingTransport { _ in .json(#"{"total_count":1,"workflow_runs":[{"id":42,"status":"queued"}]}"#) }
        let budget = WorkflowHistoryRateBudget()
        let loader = GitHubWorkflowHistoryLoader(client: GitHubActionsClient(transport: transport), secrets: Secrets())
        let background = WorkflowHistoryViewModel(loader: loader, rateBudget: budget)
        await background.refreshRepositories([selection], in: context, loadsEntries: false)
        #expect(background.entries.isEmpty)
        #expect(await transport.paths.count == 1)
        let page = WorkflowHistoryViewModel(loader: loader, rateBudget: budget)
        await page.refreshRepositories([selection], in: context, minimumAge: 55)
        #expect(await transport.paths.count == 1)
        #expect(page.entries.map(\.githubRunID) == [42] && page.lastRefresh == background.lastRefresh)
        await page.refreshRepositories([selection], in: context)
        #expect(await transport.paths.count == 2)
    }

    @Test("A secondary rate limit without headers pauses requests instead of looking like a missing permission")
    func secondaryLimit() async throws {
        let body = #"{"message":"You have exceeded a secondary rate limit. Please wait."}"#
        let transport = CountingTransport { _ in .json(body, status: 403, headers: ["x-ratelimit-remaining": "100"]) }
        let loader = GitHubWorkflowHistoryLoader(client: GitHubActionsClient(transport: transport), secrets: Secrets())
        await #expect {
            _ = try await loader.page(selection: selection, nextPage: nil, completedAttempts: [])
        } throws: { error in
            guard case WorkflowHistoryLoadError.rateLimited(let until?) = error else { return false }
            return until.timeIntervalSinceNow > 50
        }
        let denied = GitHubRateLimitSnapshot(response: .json(#"{"message":"Resource not accessible"}"#, status: 403))
        #expect(denied.retryAfterSeconds == nil)
    }

    @Test("Reads follow a renamed repository only to GitHub's API and only once", arguments: [
        ("https://api.github.com/repositories/1/actions/runners/7", "GET", true),
        ("https://api.github.com/repositories/1/actions/runners/7", "DELETE", false),
        ("https://evil.example/repositories/1", "GET", false),
        ("http://api.github.com/repositories/1", "GET", false),
        ("https://user@api.github.com/repositories/1", "GET", false),
        ("/repositories/1", "GET", false)
    ])
    func redirect(location: String, method: String, follows: Bool) throws {
        var request = URLRequest(url: try #require(URL(string: "https://api.github.com/repos/example/old/actions/runners/7")))
        request.httpMethod = method
        request.setValue("Bearer synthetic", forHTTPHeaderField: "Authorization")
        let next = GitHubActionsRedirectDelegate.followUp(to: .json("", status: 301, headers: ["Location": location]), for: request)
        #expect((next?.url?.absoluteString == location) == follows)
        #expect(next?.value(forHTTPHeaderField: "Authorization") == (follows ? "Bearer synthetic" : nil))
    }

    @Test("An offline runner that GitHub still reports as busy counts as offline")
    func offlineAndBusy() throws {
        let runner = try JSONDecoder().decode(GitHubRemoteRunnerDTO.self, from: Data(#"{"id":7,"name":"mac","os":"macOS","status":"offline","busy":true,"labels":[]}"#.utf8))
        let result = RunnerReconciler.compare(expectedID: 7, expectedName: "mac", localStatus: .busy, localLabels: [], result: .found(runner, eTag: nil))
        #expect(result.presence == .reported(.offline) && result.hasStatusConflict)
    }

    @Test("All repository pages are loaded")
    func repositoryPages() async throws {
        let transport = CountingTransport { request in
            let page = request.url!.query!.contains("&page=2") ? 1 : 0
            let ids = page == 0 ? Array(1...100) : [100, 101]
            return .json("[" + ids.map { #"{"id":\#($0),"name":"r","full_name":"o/r\#($0)","html_url":"https://github.com/o/r","private":true}"# }.joined(separator: ",") + "]")
        }
        let client = GitHubRunnerProvisioningClient(keychain: InMemoryKeychain.vault(), transport: transport)
        #expect(try await client.fetchUserRepositories(token: "synthetic").count == 101)
        #expect(await transport.paths.count == 2)
    }
}
