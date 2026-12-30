import CoreModels
import Foundation
import Observation
import RunnerEngine
import SwiftData
import SyncKit

/// Shared app lifetime services. Construction never requests system permissions.
@MainActor
public final class AppServices {
    public let preferences: AppPreferencesStore
    public let integration: AppIntegrationController
    public let backgroundMonitoring = BackgroundMonitoringController()
    public let notifications: AppNotificationsController
    public let historyRateBudget = WorkflowHistoryRateBudget()
    public let accounts = AccountSessionController()
    public let healthMonitor: RunnerHealthMonitor
    public let remoteSyncMonitor = RunnerRemoteSyncMonitor()
    public let storageMaintenance: StorageMaintenanceController
    public let diskMonitor: DiskSpaceMonitor
    public let macHealth: MacHealthMonitor
    public let jobFailureMonitor: LocalJobFailureMonitor
    public let supervisor: RunnerSupervisorActor
    public let launchAgents: RunnerLaunchAgentInspector
    private let wantedRunners: WantedDirectRunners
    private var servicesStoppedForQuit: [RunnerRemovalOperations] = []
    private var powerMonitoring: Task<Void, Never>?
    private var recoveryMonitoring: Task<Void, Never>?
    private var recoveryNotificationDelivery: Task<Void, Never>?
    private var policyUpdate: Task<Void, Never>?

    public init(
        preferences: AppPreferencesStore = AppPreferencesStore(),
        loginService: any LoginItemServicing = SystemLoginItemService(),
        notificationClient: any AppNotificationClient = SystemNotificationClient()
    ) {
        self.preferences = preferences
        let sampler = RunnerProcessSampler()
        let wantedRunners = WantedDirectRunners()
        self.wantedRunners = wantedRunners
        supervisor = RunnerSupervisorActor(startCheck: { configuration in
            let name = RunnerServiceLabel.forRunner(named: configuration.name)
            guard try await LaunchAgentServiceStateReader().isUnloaded(label: name) else {
                throw RunnerSupervisionError.alreadyRunning
            }
            let processes = try await sampler.sample()
            let root = LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: configuration.rootDirectory)
            guard processes[root] == nil else { throw RunnerSupervisionError.alreadyRunning }
        }, activitySample: { rootDirectory in
            let processes = try await sampler.sample()
            let root = LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: rootDirectory)
            return (processes[root]?.listenerPID, processes[root]?.workerPID)
        }, recoveryPolicy: preferences.runtimePolicy,
            lowPowerMode: { ProcessInfo.processInfo.isLowPowerModeEnabled },
            maximumConcurrentRunners: preferences.maxConcurrentRunners,
            wantedChanged: { [wantedRunners] in wantedRunners.set($0, wanted: $1) })
        launchAgents = RunnerLaunchAgentInspector(supervisor: supervisor) { rootDirectory in
            let processes = try await sampler.sample()
            let root = LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: rootDirectory)
            return processes[root] != nil
        }
        storageMaintenance = StorageMaintenanceController(preferences: preferences, supervisor: supervisor)
        integration = AppIntegrationController(preferences: preferences, loginService: loginService)
        notifications = AppNotificationsController(preferences: preferences, client: notificationClient)
        healthMonitor = RunnerHealthMonitor(notifications: notifications, sampler: sampler, preferences: preferences,
            supervisor: supervisor, publishesRecoveryEvents: true)
        diskMonitor = DiskSpaceMonitor(preferences: preferences, notifications: notifications)
        macHealth = MacHealthMonitor(preferences: preferences, notifications: notifications)
        jobFailureMonitor = LocalJobFailureMonitor(preferences: preferences, notifications: notifications, rateBudget: historyRateBudget)
    }

    public func stopRunnersForQuit(in context: ModelContext, locale: Locale) async throws {
        let account = try context.fetch(FetchDescriptor<GitHubAccountEntity>(predicate: #Predicate { $0.isActive })).first
        let runners = try context.fetch(FetchDescriptor<RunnerEntity>(sortBy: [SortDescriptor(\.name)]))
        var reviewedServices: [(RunnerRemovalOperations, RunnerRemovalActivity)] = []
        var runningJobs: [String] = []
        for runner in runners where runner.executionMode == .launchAgent || runner.executionMode == .direct {
            let operation = RunnerRemovalOperations(
                runner: runner, account: account, context: context, supervisor: supervisor, launchAgents: launchAgents
            )
            guard let activity = try await operation.reviewServiceStop() else { continue }
            reviewedServices.append((operation, activity))
            if case .busy(let jobs, _) = activity {
                if jobs.isEmpty {
                    let name = runner.currentJobName ?? AppLocalization.string("Job name unavailable", locale: locale)
                    runningJobs.append("\(operation.name) · \(name)")
                } else {
                    runningJobs += jobs.map { "\(operation.name) · \($0.repository) · \($0.workflow) · \($0.name)" }
                }
            }
        }
        guard await AppQuitConfirmation.confirmStoppingJobs(runningJobs, locale: locale) else {
            throw CocoaError(.userCancelled)
        }
        for (operation, activity) in reviewedServices {
            servicesStoppedForQuit.append(operation)
            try await operation.stopReviewedService(activity)
        }
    }

    /// Undoes what an aborted quit has stopped. Returns the names of runners that are still stopped.
    public func resumeAfterAbortedQuit() async -> [String] {
        var failed = await supervisor.resumeAfterAbortedQuit()
        let services = servicesStoppedForQuit
        servicesStoppedForQuit = []
        for operation in services {
            do { try await operation.startAfterAbortedQuit() }
            catch { failed.append(operation.name) }
        }
        return failed.sorted()
    }

    /// Quitting and updating stop direct runners. Start those again that were running then.
    public func startWantedRunners(in context: ModelContext) async {
        let wanted = wantedRunners.ids
        guard !wanted.isEmpty, let runners = try? context.fetch(FetchDescriptor<RunnerEntity>(sortBy: [SortDescriptor(\.name)])) else { return }
        let launch = RunnerLaunchConfiguration(runtimePolicy: preferences.runtimePolicy, inheritHostPath: preferences.inheritHostPath)
        let configurations = runners.compactMap { runner -> ManagedRunnerConfiguration? in
            guard runner.executionMode == .direct, wanted.contains(runner.id), let path = runner.rootDirectoryPath else { return nil }
            return .init(runnerID: runner.id, name: runner.name, rootDirectory: URL(filePath: path, directoryHint: .isDirectory),
                mode: .direct, launch: launch)
        }
        for configuration in configurations {
            do {
                try await supervisor.configure(configuration)
                try await supervisor.start(runnerID: configuration.runnerID)
            } catch {
                AuditLogRecorder.record(in: context, category: .runnerLifecycle, severity: .warning,
                    title: "Runner Start Failed",
                    summary: "Could not start \(configuration.name) (\(configuration.runnerID.uuidString)) after launching OctoRunner.",
                    targetRunnerName: configuration.name)
            }
        }
    }

    public func startRecoveryMonitoring(container: ModelContainer) {
        guard recoveryMonitoring == nil else { return }
        observePolicy()
        powerMonitoring = Task { [supervisor] in
            let changes = NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange).map { _ in () }
            await supervisor.powerStateChanged()
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await supervisor.powerStateChanged()
            }
        }
        let delivery = AsyncStream<AppNotificationEvent>.makeStream(bufferingPolicy: .bufferingNewest(128))
        recoveryNotificationDelivery = Task { [notifications] in
            for await event in delivery.stream {
                guard !Task.isCancelled else { return }
                await notifications.publish(event)
            }
        }
        recoveryMonitoring = Task { [supervisor, preferences] in
            defer { delivery.continuation.finish() }
            for await event in await supervisor.recoveryEvents() {
                guard !Task.isCancelled else { return }
                let locale = preferences.language.locale
                let title = AppLocalization.string(event.kind == .quarantine ? "Runner quarantined" : "Runner error", locale: locale)
                let summary = event.exitStatus.map {
                    AppLocalization.string($0 == 0 ? "The runner ended unexpectedly." : "Runner exit status: \(String($0))", locale: locale)
                }
                    ?? AppLocalization.string("The runner could not start.", locale: locale)
                AuditLogRecorder.record(in: container.mainContext, category: .runnerLifecycle,
                    severity: .critical, title: title, summary: "\(event.runnerName) (\(event.runnerID)): \(summary)",
                    targetRunnerName: event.runnerName)
                if event.shouldNotify {
                    delivery.continuation.yield(.init(id: "runner-recovery-\(event.runnerID)-\(event.generation)",
                        kind: .runnerError, title: title, message: event.runnerName))
                }
            }
        }
    }

    public func stopRecoveryMonitoring() {
        powerMonitoring?.cancel()
        recoveryMonitoring?.cancel()
        recoveryNotificationDelivery?.cancel()
        policyUpdate?.cancel()
    }

    private func observePolicy() {
        let (policy, maximum) = withObservationTracking {
            (preferences.runtimePolicy, preferences.maxConcurrentRunners)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.recoveryMonitoring?.isCancelled == false else { return }
                self.observePolicy()
            }
        }
        policyUpdate?.cancel()
        policyUpdate = Task { [supervisor] in
            await supervisor.updateRecoveryPolicy(policy, maximumConcurrentRunners: maximum)
        }
    }
}
