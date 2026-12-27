import CoreModels
import Foundation
import SwiftData

@MainActor
enum HistoryRetentionStore {
    /// Returns the review keys of the removed jobs.
    @discardableResult
    static func prune(policy: HistoryRetentionPolicy, reviewed: Set<String>, now: Date = .now,
                      in context: ModelContext) throws -> Set<String> {
        let jobs = try policy.validJobDays.map { days in
            try expiredJobs(in: context.fetch(FetchDescriptor<JobRunEntity>()),
                            before: cutoff(days, now), reviewed: reviewed, context: context)
        } ?? []
        let audit: [AuditLogEntity] = try policy.validAuditDays.map { days in
            let limit = cutoff(days, now)
            return try context.fetch(FetchDescriptor<AuditLogEntity>(predicate: #Predicate { $0.timestamp < limit }))
        } ?? []
        let removedKeys = Set(jobs.filter { $0.recordKindRaw == "job" }.map { LocalJobResults.reviewKey(WorkflowHistoryEntry($0)) })
        try remove(jobs, audit: audit, in: context)
        return removedKeys
    }

    static func removeExpiredRefreshedJobs(accountID: Int64, repository: String, runIDs: [Int64],
                                           preferences: AppPreferencesStore, now: Date, in context: ModelContext) throws -> Set<String> {
        guard let days = preferences.historyRetention.validJobDays, !runIDs.isEmpty else { return [] }
        let records = try context.fetch(FetchDescriptor<JobRunEntity>(predicate: #Predicate {
            $0.accountGitHubUserID == accountID && $0.repositoryFullName == repository && runIDs.contains($0.githubRunId)
        }))
        let expired = try expiredJobs(in: records, before: cutoff(days, now), reviewed: preferences.reviewedJobFailures, context: context)
        let hydratedAttempts = Set(expired.compactMap { record -> String? in
            guard record.recordKindRaw == "workflow", record.jobDetailsComplete, let attempt = record.runAttempt else { return nil }
            return "\(record.githubRunId)/\(attempt)"
        })
        expired.forEach { context.delete($0) }
        return hydratedAttempts
    }

    private static func cutoff(_ days: Int, _ now: Date) -> Date {
        now.addingTimeInterval(-Double(days) * 86_400)
    }

    private static func expiredJobs(in records: [JobRunEntity], before cutoff: Date,
                                    reviewed: Set<String>, context: ModelContext) throws -> [JobRunEntity] {
        let childAttempts = Set(records.filter { $0.recordKindRaw == "job" }.map(attemptKey))
        let oldRecords = records.filter { isExpired($0, before: cutoff, childAttempts: childAttempts) }
        guard !oldRecords.isEmpty else { return [] }
        let remoteRuns = Dictionary(grouping: records.filter { $0.accountGitHubUserID != nil }) { record in
            "\(record.accountGitHubUserID ?? 0)|\(record.repositoryFullName.lowercased())|\(record.githubRunId)"
        }
        let latestAttempts = remoteRuns.mapValues { $0.compactMap(\.runAttempt).max() }
        let possibleFailures = oldRecords.filter {
            $0.recordKindRaw == "job" && ($0.githubJobId ?? 0) > 0 && LocalJobResults.isFailure(conclusion: $0.conclusion)
        }
        let runners = possibleFailures.isEmpty ? [] : try context.fetch(FetchDescriptor<RunnerEntity>())
        let protectedFailures = Set(possibleFailures.compactMap { record -> UUID? in
            let entry = WorkflowHistoryEntry(record)
            guard let attempt = entry.attempt, latestAttempts[entry.runKey] == attempt,
                  !reviewed.contains(LocalJobResults.reviewKey(entry)),
                  runners.contains(where: { entry.matchesRunner($0) }) else { return nil }
            return record.id
        })

        // Keep the entire attempt when its workflow or any child still needs to
        // be shown. Keep the latest attempt if an older attempt remains, so an
        // expired rerun cannot make an older failure appear newly unreviewed.
        let expiredIDs = Set(oldRecords.map(\.id)).subtracting(protectedFailures)
        let expiredRemote = remoteRuns.values.flatMap { run -> [JobRunEntity] in
            let attempts = Dictionary(grouping: run, by: \.runAttempt)
            let expired = attempts.filter { $0.value.allSatisfy { expiredIDs.contains($0.id) } }
            if expired.count == attempts.count { return run }
            let latest = attempts.keys.compactMap { $0 }.max()
            return expired.filter { $0.key != latest }.values.flatMap { $0 }
        }
        return oldRecords.filter { $0.accountGitHubUserID == nil && expiredIDs.contains($0.id) } + expiredRemote
    }

    private static func attemptKey(_ record: JobRunEntity) -> String {
        "\(record.accountGitHubUserID ?? 0)|\(record.repositoryFullName.lowercased())|\(record.githubRunId)|\(record.runAttempt ?? 0)"
    }

    private static func isExpired(_ record: JobRunEntity, before cutoff: Date, childAttempts: Set<String>) -> Bool {
        guard record.statusRaw == "completed" else { return false }
        if let completed = record.completedAt { return completed < cutoff }
        if record.sourceRaw == "legacy" { return record.startedAt < cutoff }
        // A terminal GitHub status alone does not tell us when the run ended.
        // Fall back to the start only for a fully hydrated run with no jobs.
        guard record.recordKindRaw == "workflow", record.jobDetailsComplete,
              !childAttempts.contains(attemptKey(record)) else { return false }
        return (record.actualStartedAt ?? record.createdAt ?? .distantFuture) < cutoff
    }

    private static func remove(_ jobs: [JobRunEntity], audit: [AuditLogEntity], in context: ModelContext) throws {
        guard !jobs.isEmpty || !audit.isEmpty else { return }
        do {
            try context.transaction {
                jobs.forEach { context.delete($0) }
                audit.forEach { context.delete($0) }
            }
        } catch {
            context.rollback()
            throw error
        }
    }
}
