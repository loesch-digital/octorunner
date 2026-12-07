import Foundation

public protocol WorkflowHistoryLoading: Sendable {
    func page(selection: WorkflowHistorySelection, nextPage: URL?, completedAttempts: Set<String>) async throws -> WorkflowHistoryPage
    func page(selection: WorkflowHistorySelection, nextPage: URL?, completedAttempts: Set<String>,
              expiredAttempts: [String: Date]) async throws -> WorkflowHistoryPage
}

public extension WorkflowHistoryLoading {
    func page(selection: WorkflowHistorySelection, nextPage: URL?, completedAttempts: Set<String>,
              expiredAttempts: [String: Date]) async throws -> WorkflowHistoryPage {
        try await page(selection: selection, nextPage: nextPage, completedAttempts: completedAttempts)
    }
}
