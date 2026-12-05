import Foundation
import Observation

enum RunnerRemovalAction: String, CaseIterable {
    case service, github, files
}

struct RunnerRemovalJob: Equatable, Identifiable {
    let id: String
    let repository: String
    let workflow: String
    let name: String
}

struct RunnerRemovalWorker: Equatable {
    let pid: Int32
    let startedAt: Date
}

enum RunnerRemovalActivity: Equatable {
    case idle
    case busy([RunnerRemovalJob], worker: RunnerRemovalWorker? = nil)
    case unknown

    var requiresConfirmation: Bool { self != .idle }

    func verifyReview(_ reviewed: Self) throws {
        if requiresConfirmation, self != reviewed { throw RunnerRemovalNeedsReview(activity: self) }
        if case .busy(let jobs, nil) = self, jobs.isEmpty {
            throw RunnerRemovalError.jobIdentityUnavailable
        }
    }
}

struct RunnerRemovalNeedsReview: Error {
    let activity: RunnerRemovalActivity
}

@MainActor
@Observable
final class RunnerRemovalWorkflow {
    enum Result: Equatable {
        case review(RunnerRemovalActivity)
        case complete
    }

    private(set) var completed: Set<RunnerRemovalAction> = []
    private var running = false
    private let activity: @MainActor () async throws -> RunnerRemovalActivity
    private let validate: @MainActor (Set<RunnerRemovalAction>) async throws -> Void
    private let perform: @MainActor (RunnerRemovalAction, RunnerRemovalActivity) async throws -> Void
    private let removeEntry: @MainActor () async throws -> Void

    init(activity: @escaping @MainActor () async throws -> RunnerRemovalActivity,
         validate: @escaping @MainActor (Set<RunnerRemovalAction>) async throws -> Void = { _ in },
         perform: @escaping @MainActor (RunnerRemovalAction, RunnerRemovalActivity) async throws -> Void,
         removeEntry: @escaping @MainActor () async throws -> Void) {
        self.activity = activity
        self.validate = validate
        self.perform = perform
        self.removeEntry = removeEntry
    }

    func execute(_ selection: Set<RunnerRemovalAction>, confirmed: RunnerRemovalActivity) async throws -> Result {
        guard !running else { throw CocoaError(.userCancelled) }
        running = true
        defer { running = false }
        let remaining = selection.subtracting(completed)
        if !remaining.isEmpty {
            let fresh = try await activity()
            do {
                try fresh.verifyReview(confirmed)
            } catch let review as RunnerRemovalNeedsReview {
                return .review(review.activity)
            }
            try await validate(remaining)
            for action in RunnerRemovalAction.allCases where remaining.contains(action) {
                do {
                    try await perform(action, fresh)
                    completed.insert(action)
                } catch let review as RunnerRemovalNeedsReview {
                    return .review(review.activity)
                }
            }
        }
        try await removeEntry()
        return .complete
    }
}
