import CoreModels
import Foundation
import SwiftData

/// Opt-in recent-history polling follows the app lifetime, not a visible view.
/// SwiftData stays on MainActor; only immutable selections leave for networking.
@MainActor
public final class LocalJobFailureMonitor {
    private let preferences: AppPreferencesStore
    private let notifications: AppNotificationsController
    private let rateBudget: WorkflowHistoryRateBudget
    private let loader: any WorkflowHistoryLoading
    private var task: Task<Void, Never>?
    private var generation = 0
    private var isRefreshing = false
    private var session: WorkflowHistorySelection?
    private var armedAt: Date?
    private var consentRevision: UInt64?
    private var delivered: [String: Date] = [:]

    public init(preferences: AppPreferencesStore, notifications: AppNotificationsController,
                rateBudget: WorkflowHistoryRateBudget,
                loader: any WorkflowHistoryLoading = GitHubWorkflowHistoryLoader(includesActiveRuns: true)) {
        self.preferences = preferences
        self.notifications = notifications
        self.rateBudget = rateBudget
        self.loader = loader
    }

    isolated deinit { task?.cancel() }

    public func start(container: ModelContainer) {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval = self.preferences.historyPreferences.validated().refreshIntervalSeconds
                await self.refresh(in: container.mainContext, minimumAge: Double(interval) - 5)
                do { try await Task.sleep(for: .seconds(interval)) }
                catch { return }
            }
        }
    }

    public func stop() {
        generation += 1
        task?.cancel()
        task = nil
        resetBaseline()
    }

    /// Explicit refresh also serves deterministic tests; the lifecycle loop sets
    /// the configured polling interval. No permission is requested here.
    public func refresh(in context: ModelContext, now: Date = .now, minimumAge: TimeInterval = 0) async {
        guard !Task.isCancelled, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let revision = generation
        do {
            guard let sources = try selections(in: context), let first = sources.first else {
                resetBaseline()
                return
            }
            let identity = WorkflowHistorySelection(accountID: first.accountID, keychainAccountKey: first.keychainAccountKey, repository: "")
            if session != identity || consentRevision != preferences.jobNotificationConsentRevision {
                resetBaseline()
                session = identity
                armedAt = now
                consentRevision = preferences.jobNotificationConsentRevision
            }
            let model = WorkflowHistoryViewModel(loader: loader, rateBudget: rateBudget, acceptResponse: { [weak self] in
                self?.isCurrent(sources, revision: revision, in: context) == true
            })
            await model.refreshRepositories(sources, in: context, preferences: preferences, loadsEntries: false,
                minimumAge: minimumAge)
            guard isCurrent(sources, revision: revision, in: context), let armedAt else { return }
            // Delayed responses may arrive out of order. Keep independent job IDs
            // for the last 24 hours rather than a timestamp cursor that drops
            // older jobs when a newer completion has already been delivered.
            let cutoff = max(armedAt, now.addingTimeInterval(-86_400))
            delivered = delivered.filter { $0.value >= cutoff }
            let entries = try completedJobs(accountID: first.accountID, since: cutoff, in: context)
            let latestAttempts = try latestAttempts(of: entries, accountID: first.accountID, in: context)
            let repositories = Set(sources.map(\.repository))
            let ordered = entries.sorted { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) }
            for entry in ordered {
                guard isCurrent(sources, revision: revision, in: context) else { return }
                guard entry.recordKind == "job", entry.status == "completed",
                      entry.conclusion == "failure" || entry.conclusion == "timed_out",
                      let jobID = entry.githubJobID, jobID > 0, let attempt = entry.attempt,
                      latestAttempts[entry.runKey] == attempt,
                      repositories.contains(entry.repository), let completed = entry.completedAt,
                      let observed = entry.observedAt, observed <= now.addingTimeInterval(5),
                      completed >= cutoff, completed <= now, completed <= observed.addingTimeInterval(5) else { continue }
                let eventID = "local-job-failure|\(first.accountID)|\(entry.repository)|\(entry.githubRunID)|\(attempt)|\(jobID)"
                guard delivered[eventID] == nil else { continue }
                // Refetch local identities after suspension and before each alert.
                // Remote names and free-form workflow output never prove locality.
                let locals = try context.fetch(FetchDescriptor<RunnerEntity>()).filter { entry.matchesRunner($0) }
                guard locals.count == 1, let name = locals.first?.name else { continue }
                let locale = preferences.language.locale
                let event = AppNotificationEvent(id: eventID, kind: .jobFailure,
                    title: AppLocalization.string("Local workflow job failed", locale: locale),
                    message: String(format: AppLocalization.string("A workflow job failed on %@ in %@.", locale: locale), locale: locale, name, entry.repository))
                let published = await notifications.publish(event)
                guard isCurrent(sources, revision: revision, in: context) else { return }
                guard published else { return } // Retry on the next poll, without advancing past a failed delivery.
                delivered[eventID] = completed
            }
        } catch is CancellationError { return }
        catch {
            // History networking exposes typed errors through its own UI. A local
            // read failure is not evidence of a failed workflow or a runner crash.
            return
        }
    }

    private func completedJobs(accountID: Int64, since cutoff: Date, in context: ModelContext) throws -> [WorkflowHistoryEntry] {
        let unknown = Date.distantPast
        return try context.fetch(FetchDescriptor<JobRunEntity>(predicate: #Predicate {
            $0.accountGitHubUserID == accountID && $0.recordKindRaw == "job" && $0.statusRaw == "completed"
                && ($0.completedAt ?? unknown) >= cutoff
        })).map(WorkflowHistoryEntry.init)
    }

    /// Only a job of the newest attempt counts as failed.
    private func latestAttempts(of jobs: [WorkflowHistoryEntry], accountID: Int64, in context: ModelContext) throws -> [String: Int] {
        let runIDs = Array(Set(jobs.map(\.githubRunID)))
        guard !runIDs.isEmpty else { return [:] }
        return WorkflowHistoryFilter.latestAttempts(in: try context.fetch(FetchDescriptor<JobRunEntity>(predicate: #Predicate {
            $0.accountGitHubUserID == accountID && runIDs.contains($0.githubRunId)
        })).map(WorkflowHistoryEntry.init))
    }

    private func resetBaseline() {
        session = nil
        armedAt = nil
        consentRevision = nil
        delivered = [:]
    }

    private func isCurrent(_ sources: [WorkflowHistorySelection], revision: Int, in context: ModelContext) -> Bool {
        guard !Task.isCancelled, generation == revision,
              consentRevision == preferences.jobNotificationConsentRevision else { return false }
        return (try? selections(in: context)) == sources
    }

    private func selections(in context: ModelContext) throws -> [WorkflowHistorySelection]? {
        guard preferences.notificationPolicy.enabled, preferences.notificationPolicy.jobFailure else { return nil }
        let accounts = try context.fetch(FetchDescriptor<GitHubAccountEntity>(predicate: #Predicate { $0.isActive }))
        guard accounts.count == 1, let account = accounts.first,
              account.githubUserId > 0, !account.keychainAccountKey.isEmpty else { return nil }
        let runners = try context.fetch(FetchDescriptor<RunnerEntity>())
        guard runners.contains(where: { ($0.githubRunnerId ?? 0) > 0 }) else { return nil }
        let sources = WorkflowHistorySelection.configuredRepositories(for: runners, accountID: account.githubUserId,
            preferences: preferences.historyPreferences).sorted().map {
            WorkflowHistorySelection(accountID: account.githubUserId, keychainAccountKey: account.keychainAccountKey, repository: $0)
        }
        return sources.isEmpty ? nil : sources
    }
}
