import Foundation
import GitHubAPI

public struct WorkflowHistoryPage: Sendable {
    public let runs: [WorkflowRunDetails]
    public let nextPage: URL?
    public let rateLimit: GitHubRateLimitSnapshot?
    public let observedAt: Date
    /// Requested attempts that no longer exist on GitHub.
    public let missingRuns: [WorkflowRunAttempt]

    public init(runs: [WorkflowRunDetails], nextPage: URL?, rateLimit: GitHubRateLimitSnapshot?, observedAt: Date,
                missingRuns: [WorkflowRunAttempt] = []) {
        self.runs = runs
        self.nextPage = nextPage
        self.rateLimit = rateLimit
        self.observedAt = observedAt
        self.missingRuns = missingRuns
    }
}
