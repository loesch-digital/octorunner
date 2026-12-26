import CoreModels
import Foundation
import GitHubAPI
import SwiftData

/// Models stay on their context's executor; network actors only supply values.
@MainActor
public enum WorkflowHistoryStore {
    @discardableResult
    public static func upsert(run: GitHubWorkflowRunDTO, jobs: [GitHubWorkflowJobDTO],
        repository: String, accountID: Int64, jobsComplete: Bool = false, observedAt: Date = .now,
        in context: ModelContext) throws -> JobRunEntity {
        let workflow = try stage(run: run, jobs: jobs, repository: repository, accountID: accountID,
                                 jobsComplete: jobsComplete, observedAt: observedAt, in: context)
        try context.save()
        return workflow
    }

    @discardableResult
    static func stage(run: GitHubWorkflowRunDTO, jobs: [GitHubWorkflowJobDTO], repository: String,
                      accountID: Int64, jobsComplete: Bool, observedAt: Date, in context: ModelContext) throws -> JobRunEntity {
        try Task.checkCancellation()
        guard let slug = GitHubRepositorySlug(slug: repository) else { throw WorkflowHistoryError.invalidRepository }
        let repository = slug.rawValue
        guard accountID > 0, run.id > 0, run.runAttempt.map({ $0 > 0 }) ?? true,
              jobs.allSatisfy({ $0.runID == run.id && ($0.runAttempt == nil || $0.runAttempt == run.runAttempt) && $0.id > 0 && $0.hasValidStepIdentities }),
              Set(jobs.map(\.id)).count == jobs.count,
              jobs.isEmpty || run.runAttempt != nil else { throw WorkflowHistoryError.inconsistentPayload }

        let runID = run.id
        let records = try context.fetch(FetchDescriptor<JobRunEntity>(predicate: #Predicate {
            $0.accountGitHubUserID == accountID && $0.repositoryFullName == repository && $0.githubRunId == runID
        }))
        let workflow = record(jobID: nil, attempt: run.runAttempt, from: records, in: context)
        guard (workflow.observedAt ?? .distantPast) <= observedAt else { return workflow }
        // A stored result does not change any more. Writing it again would save, and redraw every history view, at each poll.
        if !jobsComplete, jobs.isEmpty, workflow.jobDetailsComplete, workflow.statusRaw == "completed", run.status == "completed",
           workflow.conclusion == run.conclusion, hasStoredPullRequests(of: run, repository: repository, in: workflow) { return workflow }
        update(workflow, run: run, repository: repository, accountID: accountID)
        workflow.observedAt = observedAt
        if run.status != "completed" { workflow.jobDetailsComplete = false }
        // updated_at is not a completion timestamp. Only a complete job response
        // can establish the end of a completed workflow's execution interval.
        if jobsComplete {
            workflow.jobDetailsComplete = true
            workflow.completedAt = run.status == "completed" && !jobs.isEmpty && jobs.allSatisfy({ $0.status == "completed" && $0.completedAt != nil })
                ? jobs.compactMap(\.completedAt).max() : nil
        }
        for job in jobs {
            let entity = record(jobID: job.id, attempt: run.runAttempt, from: records, in: context)
            guard (entity.observedAt ?? .distantPast) <= observedAt else { continue }
            update(entity, run: run, repository: repository, accountID: accountID)
            entity.observedAt = observedAt
            entity.recordKindRaw = "job"
            entity.githubJobId = job.id
            entity.jobName = job.name
            entity.jobStepsData = try job.steps.map { try JSONEncoder().encode($0.map(\.snapshot)) }
            entity.statusRaw = job.status
            entity.conclusion = job.conclusion
            entity.createdAt = job.createdAt
            entity.actualStartedAt = job.startedAt
            entity.completedAt = job.completedAt
            entity.htmlURLString = job.htmlURL?.absoluteString
            entity.githubRunnerIDSnapshot = job.runnerID.flatMap { $0 > 0 ? $0 : nil }
            entity.runnerNameSnapshot = job.runnerName.flatMap { $0.isEmpty ? nil : $0 }
            // Keep remote history independent of deleting a local runner. The
            // existing cascade relationship still applies to legacy local jobs.
        }
        return workflow
    }

    private static func record(jobID: Int64?, attempt: Int?, from records: [JobRunEntity], in context: ModelContext) -> JobRunEntity {
        if let entity = records.first(where: {
            $0.sourceRaw == "github" && $0.runAttempt == attempt && $0.githubJobId == jobID && $0.recordKindRaw == (jobID == nil ? "workflow" : "job")
        }) { return entity }
        let entity = JobRunEntity(githubRunId: 0, workflowName: "", repositoryFullName: "", branchName: "", commitSha: "", statusRaw: "unknown")
        context.insert(entity)
        return entity
    }

    private static func update(_ entity: JobRunEntity, run: GitHubWorkflowRunDTO, repository: String, accountID: Int64) {
        entity.sourceRaw = "github"
        entity.accountGitHubUserID = accountID
        entity.githubRunId = run.id
        entity.runAttempt = run.runAttempt
        entity.workflowName = run.name ?? ""
        entity.repositoryFullName = repository
        entity.branchName = run.headBranch ?? ""
        entity.commitSha = run.headSHA ?? ""
        entity.statusRaw = run.status ?? "unknown"
        entity.conclusion = run.conclusion
        entity.createdAt = run.createdAt
        entity.actualStartedAt = run.startedAt
        entity.event = run.event
        entity.htmlURLString = run.htmlURL?.absoluteString
        if run.pullRequests != nil {
            let references = pullRequestReferences(of: run, repository: repository)
            // Empty/missing PR metadata on an Actions refresh is not proof that
            // a previously confirmed association disappeared.
            if !references.isEmpty || entity.pullRequestReferencesData == nil {
                entity.pullRequestReferencesData = try? JSONEncoder().encode(references)
            }
        }
    }

    private static func hasStoredPullRequests(of run: GitHubWorkflowRunDTO, repository: String, in entity: JobRunEntity) -> Bool {
        let references = pullRequestReferences(of: run, repository: repository)
        guard !references.isEmpty else { return true }
        let stored = entity.pullRequestReferencesData.flatMap { try? JSONDecoder().decode([WorkflowPullRequestReference].self, from: $0) }
        return stored?.map(\.id) == references.map(\.id)
    }

    private static func pullRequestReferences(of run: GitHubWorkflowRunDTO, repository: String) -> [WorkflowPullRequestReference] {
        var seen = Set<String>()
        return (run.pullRequests ?? []).compactMap { request -> WorkflowPullRequestReference? in
            guard let url = request.base?.repo?.url,
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  parts.scheme == "https", parts.host == "api.github.com",
                  parts.port == nil || parts.port == 443, parts.user == nil, parts.password == nil,
                  parts.query == nil, parts.fragment == nil,
                  parts.percentEncodedPath.lowercased() == "/repos/\(repository)" else { return nil }
            return WorkflowPullRequestReference(number: request.number, repository: repository)
        }.filter { seen.insert($0.id).inserted }
    }

    /// GitHub no longer knows these attempts, so their result stays unknown.
    static func markMissing(_ runs: [WorkflowRunAttempt], repository: String, accountID: Int64, in context: ModelContext) throws {
        for run in runs {
            let runID = run.runID, attempt = run.attempt
            let records = try context.fetch(FetchDescriptor<JobRunEntity>(predicate: #Predicate {
                $0.accountGitHubUserID == accountID && $0.repositoryFullName == repository
                    && $0.githubRunId == runID && $0.runAttempt == attempt && $0.statusRaw != "completed"
            }))
            for record in records { record.statusRaw = "unknown" }
        }
    }
}
