import Foundation

/// Immutable history data can leave the model context without carrying models.
public struct WorkflowHistoryEntry: Sendable, Identifiable {
    public let id: UUID
    public let githubRunID: Int64
    public let githubJobID: Int64?
    public let accountID: Int64?
    public let repository: String
    public let attempt: Int?
    public let recordKind: String
    public let workflowName: String
    public let jobName: String?
    public let branch: String
    public let commitSHA: String
    public let status: String
    public let conclusion: String?
    public let createdAt: Date?
    public let startedAt: Date?
    public let completedAt: Date?
    public let durationSeconds: Double?
    public let runnerID: Int64?
    public let runnerName: String?
    public let event: String?
    public let htmlURL: URL?
    public let observedAt: Date?
    private let lazySteps: LazyDecodedValue<[WorkflowJobStep]>?
    private let lazyPullRequests: LazyDecodedValue<[WorkflowPullRequestReference]>?

    public var steps: [WorkflowJobStep]? { lazySteps?.value }
    public var pullRequests: [WorkflowPullRequestReference]? { lazyPullRequests?.value }
    /// How many stored blobs this entry has decoded so far; each is decoded at most once, on first use.
    package var detailDecodeCount: Int { (lazySteps?.decodeCount ?? 0) + (lazyPullRequests?.decodeCount ?? 0) }

    @MainActor
    public init(_ entity: JobRunEntity) {
        id = entity.id
        githubRunID = entity.githubRunId
        githubJobID = entity.githubJobId
        accountID = entity.accountGitHubUserID
        repository = entity.repositoryFullName
        attempt = entity.runAttempt
        recordKind = entity.recordKindRaw
        workflowName = entity.workflowName
        jobName = entity.jobName
        branch = entity.branchName
        commitSHA = entity.commitSha
        status = entity.statusRaw
        conclusion = entity.conclusion
        createdAt = entity.createdAt
        startedAt = entity.sourceRaw == "legacy" ? entity.startedAt : entity.actualStartedAt
        completedAt = entity.completedAt
        durationSeconds = entity.measuredDurationSeconds
        runnerID = entity.githubRunnerIDSnapshot ?? entity.runner?.githubRunnerId
        runnerName = entity.runnerNameSnapshot ?? entity.runner?.name
        event = entity.event
        htmlURL = entity.htmlURLString.flatMap(URL.init(string:))
        observedAt = entity.observedAt
        lazySteps = entity.jobStepsData.map { data in
            LazyDecodedValue { try? JSONDecoder().decode([WorkflowJobStep].self, from: data) }
        }
        let repositoryFullName = entity.repositoryFullName
        lazyPullRequests = entity.pullRequestReferencesData.map { data in
            LazyDecodedValue {
                (try? JSONDecoder().decode([WorkflowPullRequestReference].self, from: data))
                    .map { references in references.compactMap { $0.validated(repository: repositoryFullName) } }
            }
        }
    }

    public func elapsedDuration(at now: Date, maxAge: TimeInterval = 90) -> Double? {
        if let durationSeconds { return durationSeconds }
        guard status == "in_progress", isFresh(at: now, maxAge: maxAge) else { return nil }
        return WorkflowExecutionDuration.elapsedSeconds(since: startedAt, at: now)
    }

    public func isFresh(at now: Date, maxAge: TimeInterval = 90) -> Bool {
        guard let observedAt else { return false }
        let age = now.timeIntervalSince(observedAt)
        return age >= -5 && age <= maxAge
    }

    @MainActor
    package func matchesRunner(_ runner: RunnerEntity) -> Bool {
        guard let id = runner.githubRunnerId, id > 0, runnerID == id else { return false }
        switch runner.scopeType {
        case .repository, .personalMultiRepo:
            return GitHubRepositorySlug(input: runner.scopeUrlString)?.rawValue == repository.lowercased()
        case .organization:
            guard let url = URLComponents(string: runner.scopeUrlString), url.scheme == "https", url.host?.lowercased() == "github.com",
                  url.port == nil || url.port == 443, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  !url.percentEncodedPath.contains("%") else { return false }
            let parts = url.path.split(separator: "/")
            guard parts.count == 1, let owner = parts.first,
                  url.percentEncodedPath == "/\(owner)" || url.percentEncodedPath == "/\(owner)/" else { return false }
            return owner.lowercased() == repository.split(separator: "/").first?.lowercased()
        }
    }

    package struct AttemptKey: Hashable, Sendable {
        let run: String
        let attempt: Int?
    }
    package var attemptKey: AttemptKey { AttemptKey(run: runKey, attempt: attempt) }

    package var runKey: String { Self.runKey(accountID: accountID, repository: repository, runID: githubRunID) }

    package static func runKey(accountID: Int64?, repository: String, runID: Int64) -> String {
        "\(accountID.map(String.init) ?? "legacy")|\(repository.lowercased())|\(runID)"
    }
}
