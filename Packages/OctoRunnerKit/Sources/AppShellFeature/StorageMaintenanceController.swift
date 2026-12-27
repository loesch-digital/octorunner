import CoreModels
import Foundation
import Observation
import OSLog
import RunnerEngine
import SwiftData
import TelemetryKit

@MainActor
@Observable
public final class StorageMaintenanceController {
    public private(set) var snapshot: StorageUsageSnapshot?
    public private(set) var volume: VolumeCapacitySnapshot?
    public private(set) var lastReport: StorageCleanupReport?
    public private(set) var isBusy = false
    public private(set) var failed = false
    public private(set) var wasInterrupted = false
    @ObservationIgnored private let preferences: AppPreferencesStore
    @ObservationIgnored private let cleaner: WorkspaceCleanerActor
    @ObservationIgnored private let stateChecker: (any StorageRunnerStateChecking)?
    @ObservationIgnored private let supervisor: RunnerSupervisorActor?
    @ObservationIgnored private let capacity: any VolumeCapacitySampling
    @ObservationIgnored private let logger = Logger(subsystem: "io.octorunner.macos", category: "HistoryRetention")
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(preferences: AppPreferencesStore, cleaner: WorkspaceCleanerActor = WorkspaceCleanerActor(),
                stateChecker: (any StorageRunnerStateChecking)? = nil, supervisor: RunnerSupervisorActor? = nil,
                capacity: any VolumeCapacitySampling = SystemVolumeCapacitySampler()) {
        self.capacity = capacity
        self.preferences = preferences; self.cleaner = cleaner
        self.stateChecker = stateChecker
        self.supervisor = supervisor
    }

    isolated deinit { task?.cancel() }

    public func start(container: ModelContainer) {
        guard task == nil else { return }
        task = Task { [weak self] in
            var lastHistoryCleanup: Date?
            var lastRetentionPolicy: HistoryRetentionPolicy?
            var lastStorageCleanup: (policy: StoragePolicy, date: Date)?
            while !Task.isCancelled {
                guard let self else { return }
                let now = Date.now
                let retentionPolicy = self.preferences.historyRetention
                if lastRetentionPolicy != retentionPolicy || lastHistoryCleanup.map({ now.timeIntervalSince($0) >= 86_400 }) != false {
                    let context = container.mainContext
                    if !context.hasChanges {
                        do {
                            let removed = try HistoryRetentionStore.prune(policy: retentionPolicy, reviewed: self.preferences.reviewedJobFailures, now: now, in: context)
                            let reviewed = self.preferences.reviewedJobFailures
                            if !reviewed.isDisjoint(with: removed) { self.preferences.reviewedJobFailures = reviewed.subtracting(removed) }
                            lastHistoryCleanup = now
                            lastRetentionPolicy = retentionPolicy
                        } catch {
                            self.logger.error("Could not clean up local history: \(error.localizedDescription, privacy: .private)")
                        }
                    }
                }
                let storagePolicy = self.preferences.storagePolicy
                if lastStorageCleanup.map({ $0.policy != storagePolicy || now.timeIntervalSince($0.date) >= 3_600 }) != false {
                    await self.cleanAutomatically(in: container.mainContext)
                    lastStorageCleanup = (storagePolicy, now)
                }
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
            }
        }
    }

    public func stop() { task?.cancel(); task = nil }

    /// Only stopped runners can be cleaned, so running ones are not even measured.
    func cleanAutomatically(in context: ModelContext) async {
        let policy = preferences.storagePolicy
        guard !Task.isCancelled, !isBusy, policy.pruningMode != .manual else { return }
        if policy.pruningMode == .lowDiskSpace {
            guard let volume = await capacity.sample(), volume.availableBytes < Self.minimumFreeBytes(policy) else { return }
        }
        guard let runners = try? managedRunners(in: context) else { return }
        let checker = checker(in: context)
        var stopped: [ManagedStorageRunner] = []
        for runner in runners where (try? await checker.isStopped(runner)) == true { stopped.append(runner) }
        guard !Task.isCancelled, !stopped.isEmpty else { return }
        await refresh(stopped)
        guard !Task.isCancelled, snapshot?.candidates.isEmpty == false else { return }
        await clean(in: context, automatic: true)
    }

    private static func minimumFreeBytes(_ policy: StoragePolicy) -> Int64 {
        Int64(policy.minimumFreeSpaceGB) * 1_000_000_000
    }

    private func checker(in context: ModelContext) -> any StorageRunnerStateChecking {
        let policy = preferences.storagePolicy
        let workspaceAge = preferences.pruneWorkspacesOlderThanDays
        return stateChecker ?? ManagedStorageRunnerGate(context: context, services: LaunchAgentServiceStateReader(), isAuthorized: { [preferences] in
            preferences.storagePolicy == policy && preferences.pruneWorkspacesOlderThanDays == workspaceAge
        })
    }

    public func refresh(in context: ModelContext) async {
        do { await refresh(try managedRunners(in: context)) }
        catch { failed = true; snapshot = nil }
    }

    private func refresh(_ runners: [ManagedStorageRunner]) async {
        guard !Task.isCancelled, !isBusy else { return }
        isBusy = true; failed = false
        defer { isBusy = false }
        do {
            let result = try await cleaner.inspect(runners: runners, workspaceAgeDays: preferences.pruneWorkspacesOlderThanDays,
                logRetentionDays: preferences.storagePolicy.logRetentionDays)
            guard !Task.isCancelled else { return }
            let volume = await capacity.sample()
            guard !Task.isCancelled else { return }
            self.volume = volume; snapshot = result
        } catch is CancellationError { return }
        catch { if !Task.isCancelled { failed = true; snapshot = nil } }
    }

    public func clean(in context: ModelContext, automatic: Bool = false, candidateSnapshot: StorageUsageSnapshot? = nil) async {
        guard !Task.isCancelled, !isBusy, let snapshot = candidateSnapshot ?? snapshot else { return }
        let policy = preferences.storagePolicy
        let workspaceAge = preferences.pruneWorkspacesOlderThanDays
        guard !automatic || policy.pruningMode != .manual else { return }
        let threshold = automatic && policy.pruningMode == .lowDiskSpace ? Self.minimumFreeBytes(policy) : nil
        isBusy = true; failed = false; wasInterrupted = false; lastReport = nil
        self.snapshot = nil; volume = nil
        defer { isBusy = false }
        do {
            var roots = try managedRunners(in: context)
            let candidateIDs = Set(snapshot.candidates.map(\.runnerID))
            let candidateRoots = roots.filter { candidateIDs.contains($0.id) }.map(\.root)
            let reserved = await supervisor?.reserveIdleDirectories(roots: candidateRoots)
            defer {
                if let supervisor, let reserved, !reserved.isEmpty {
                    Task { await supervisor.releaseDirectories(paths: reserved) }
                }
            }
            try Task.checkCancellation()
            if let reserved { roots = roots.filter { reserved.contains($0.root.standardizedFileURL.path) } }
            if !snapshot.candidates.isEmpty {
                // Persist intent before any deletion. Cancellation may prevent a
                // completion record, and must never access models after teardown.
                context.insert(AuditLogEntity(category: .system, title: "Storage cleanup started", summary: "Reviewing \(snapshot.candidates.count) old managed items. An interrupted attempt may be partial; only a completion entry confirms the final counts."))
                try context.save()
            }
            let report = try await cleaner.clean(snapshot.candidates, runners: roots, checker: checker(in: context),
                workspaceAgeDays: workspaceAge, logRetentionDays: policy.logRetentionDays, stopWhenAvailableBytes: threshold)
            guard !Task.isCancelled else { wasInterrupted = true; return }
            lastReport = report
            if !snapshot.candidates.isEmpty {
                context.insert(AuditLogEntity(category: .system, title: "Storage cleanup", summary: "Removed \(report.removedCount) old managed items (\(report.removedLogicalBytes) logical bytes); skipped \(report.skippedCount)."))
                try context.save()
            }
            self.snapshot = nil
            volume = nil
        } catch is CancellationError { wasInterrupted = true; return }
        catch {
            guard !Task.isCancelled else { wasInterrupted = true; return }
            failed = true
            context.insert(AuditLogEntity(category: .system, severity: .warning, title: "Storage cleanup failed", summary: "Cleanup stopped; earlier items may already have been removed. No further items were processed."))
            try? context.save()
        }
    }

    private func managedRunners(in context: ModelContext) throws -> [ManagedStorageRunner] {
        try context.fetch(FetchDescriptor<RunnerEntity>()).compactMap { model in
            guard !model.isImportedLocal, let path = model.rootDirectoryPath else { return nil }
            let root = URL(fileURLWithPath: path)
            let parent = root.deletingLastPathComponent().pathComponents
            guard parent == cleaner.baseRunnersDirectory.pathComponents else { return nil }
            return ManagedStorageRunner(id: model.id, root: root, serviceLabel: RunnerServiceLabel.forRunner(named: model.name))
        }
    }
}
