import Foundation
import GitHubAPI
import Observation

/// Shared for the application lifetime, independent of any history view.
@MainActor
@Observable
public final class WorkflowHistoryRateBudget {
    private var retryDeadlines: [Int64: Date] = [:]
    private var rateFailures: [Int64: Int] = [:]
    private var observations: [Int64: GitHubRateLimitSnapshot] = [:]

    // A verified, bounded in-memory cache avoids repeatedly requesting job and
    // PR details for completed attempts discarded by local retention.
    @ObservationIgnored private var expiredSnapshots: [WorkflowHistorySelection: [String: Date]] = [:]
    @ObservationIgnored private var expiredSnapshotPolicy: Int?

    /// When any poller last read a repository. Pollers share it so that two of them do not ask twice.
    @ObservationIgnored private var responses: [WorkflowHistorySelection: Date] = [:]

    public init() {}

    func lastResponse(for selection: WorkflowHistorySelection) -> Date? { responses[selection] }
    func recordResponse(at date: Date, for selection: WorkflowHistorySelection) { responses[selection] = date }

    func expiredAttempts(for selection: WorkflowHistorySelection, retentionDays: Int?) -> [String: Date] {
        if expiredSnapshotPolicy != retentionDays {
            expiredSnapshots.removeAll()
            expiredSnapshotPolicy = retentionDays
        }
        return expiredSnapshots[selection] ?? [:]
    }

    func rememberExpiredAttempts(_ attempts: [String: Date], for selection: WorkflowHistorySelection, retentionDays: Int?) {
        guard !attempts.isEmpty else { return }
        var snapshots = expiredAttempts(for: selection, retentionDays: retentionDays)
        if expiredSnapshots.count >= 32 && expiredSnapshots[selection] == nil { expiredSnapshots.removeAll() }
        if snapshots.count + attempts.count > 256 { snapshots.removeAll() }
        snapshots.merge(attempts) { _, latest in latest }
        expiredSnapshots[selection] = snapshots
    }
    public func deadline(for accountID: Int64) -> Date? { retryDeadlines[accountID] }
    public func snapshot(for accountID: Int64) -> GitHubRateLimitSnapshot? { observations[accountID] }

    func observe(_ snapshot: GitHubRateLimitSnapshot?, accountID: Int64) {
        guard let snapshot, snapshot.observedAt >= (observations[accountID]?.observedAt ?? .distantPast) else { return }
        observations[accountID] = snapshot
    }

    func recordLimit(until deadline: Date?, accountID: Int64, now: Date) {
        let failures = min((rateFailures[accountID] ?? 0) + 1, 7)
        rateFailures[accountID] = failures
        let fallback = now.addingTimeInterval(min(3_600, 60 * pow(2, Double(failures - 1))))
        let proposed = deadline.flatMap { $0 > now ? $0 : nil } ?? fallback
        retryDeadlines[accountID] = max(retryDeadlines[accountID] ?? .distantPast, proposed)
    }

    func clearExpired(for accountID: Int64, now: Date) {
        guard (retryDeadlines[accountID] ?? .distantPast) <= now else { return }
        retryDeadlines.removeValue(forKey: accountID)
        rateFailures.removeValue(forKey: accountID)
    }
}
