@testable import CoreModels
import Foundation
import Testing

@MainActor
struct WorkflowHistoryEntryLazyDetailsTests {
    @Test("Step and pull request details are decoded on first use, not when the entry is created")
    func decodesOnDemandAndOnlyOnce() throws {
        let entity = JobRunEntity(githubRunId: 42, workflowName: "CI", repositoryFullName: "owner/repo",
                                  branchName: "main", commitSha: "abc")
        let step = try #require(WorkflowJobStep.fixture(number: 1, name: "Build"))
        entity.jobStepsData = try JSONEncoder().encode([step])
        entity.pullRequestReferencesData = try JSONEncoder().encode([
            try #require(WorkflowPullRequestReference(number: 7, repository: "owner/repo"))
        ])

        let entry = WorkflowHistoryEntry(entity)
        #expect(entry.detailDecodeCount == 0)

        #expect(entry.steps?.map(\.name) == ["Build"])
        #expect(entry.steps?.map(\.name) == ["Build"])
        #expect(entry.pullRequests?.map(\.number) == [7])
        #expect(entry.pullRequests?.map(\.number) == [7])
        #expect(entry.detailDecodeCount == 2)
    }

    @Test("Pull requests of another repository are still filtered out")
    func filtersForeignPullRequests() throws {
        let entity = JobRunEntity(githubRunId: 1, workflowName: "CI", repositoryFullName: "owner/repo",
                                  branchName: "main", commitSha: "abc")
        entity.pullRequestReferencesData = try JSONEncoder().encode([
            try #require(WorkflowPullRequestReference(number: 1, repository: "owner/repo")),
            try #require(WorkflowPullRequestReference(number: 2, repository: "other/repo"))
        ])
        #expect(WorkflowHistoryEntry(entity).pullRequests?.map(\.number) == [1])
    }

    @Test("Missing or corrupt details stay nil")
    func missingDetails() {
        let entity = JobRunEntity(githubRunId: 1, workflowName: "CI", repositoryFullName: "owner/repo",
                                  branchName: "main", commitSha: "abc")
        #expect(WorkflowHistoryEntry(entity).steps == nil)
        entity.jobStepsData = Data("not json".utf8)
        entity.pullRequestReferencesData = Data("not json".utf8)
        let entry = WorkflowHistoryEntry(entity)
        #expect(entry.steps == nil)
        #expect(entry.pullRequests == nil)
    }
}

private extension WorkflowJobStep {
    static func fixture(number: Int, name: String) -> WorkflowJobStep? {
        let json = #"{"number":\#(number),"name":"\#(name)","status":"completed","conclusion":"success"}"#
        return try? JSONDecoder().decode(WorkflowJobStep.self, from: Data(json.utf8))
    }
}
