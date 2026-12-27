import Foundation

public protocol WorkflowHistoryLoading: Sendable {
    func page(selection: WorkflowHistorySelection, nextPage: URL?, completedAttempts: Set<String>) async throws -> WorkflowHistoryPage
    func page(selection: WorkflowHistorySelection, nextPage: URL?, completedAttempts: Set<String>,
              expiredAttempts: [String: Date]) async throws -> WorkflowHistoryPage
    /// `unfinishedRuns` are stored attempts without a result. A run that ends outside of the newest
    /// page is in no list any more, so a loader asks for those that its lists do not contain.
    func page(selection: WorkflowHistorySelection, nextPage: URL?, completedAttempts: Set<String>,
              expiredAttempts: [String: Date], unfinishedRuns: [WorkflowRunAttempt]) async throws -> WorkflowHistoryPage
}

public struct WorkflowRunAttempt: Sendable, Hashable {
    public let runID: Int64
    public let attempt: Int
}

public extension WorkflowHistoryLoading {
    func page(selection: WorkflowHistorySelection, nextPage: URL?, completedAttempts: Set<String>,
              expiredAttempts: [String: Date]) async throws -> WorkflowHistoryPage {
        try await page(selection: selection, nextPage: nextPage, completedAttempts: completedAttempts)
    }

    func page(selection: WorkflowHistorySelection, nextPage: URL?, completedAttempts: Set<String>,
              expiredAttempts: [String: Date], unfinishedRuns: [WorkflowRunAttempt]) async throws -> WorkflowHistoryPage {
        try await page(selection: selection, nextPage: nextPage, completedAttempts: completedAttempts, expiredAttempts: expiredAttempts)
    }
}
