import CoreModels
import Foundation
import Observation
import RunnerEngine
import SwiftData
import TelemetryKit

enum LeftoverOutcome: Equatable {
    case ended, stillRunning, failed
}

/// One sampler for the entire app. Opening more dashboards cannot shorten the warning interval.
@MainActor @Observable
public final class MacHealthMonitor {
    private(set) var latest: MacHealthSample?
    private(set) var warningActive = false
    private(set) var leftovers: [InspectedRunnerProcess] = []
    private(set) var scanFailed = false
    private(set) var isEnding = false
    private(set) var outcome: LeftoverOutcome?
    private(set) var restartResult: ServiceRestartResult?
    private(set) var restarting = false
    private let osMajor: () -> Int
    private let requestRestart: @MainActor (ProcessIdentity) async -> ServiceRestartResult
    private let waitForService: @MainActor () async -> Void

    var restartTarget: ProcessIdentity? {
        guard osMajor() == 27, !stopped, let bytes = latest?.footprintBytes,
              bytes > UInt64(preferences.footprintLimitGB) * 1_000_000_000 else { return nil }
        return latest?.identity
    }

    private let preferences: AppPreferencesStore
    private let notifications: AppNotificationsController
    private let sample: @MainActor () async -> MacHealthSample
    private let candidates: @MainActor ([LeftoverTarget]) async throws -> [InspectedRunnerProcess]
    private let terminate: @MainActor (InspectedRunnerProcess, [LeftoverTarget]) async throws -> Bool
    @ObservationIgnored private var fetchRunners: () throws -> [RunnerEntity]
    @ObservationIgnored private var audit: (AuditLogEntity) throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var warning = FootprintWarning()
    @ObservationIgnored private var pendingAlert: AppNotificationEvent?
    @ObservationIgnored private var attempted: Set<ProcessIdentity> = []
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var stopped = false

    convenience init(preferences: AppPreferencesStore, notifications: AppNotificationsController) {
        let sampler = SystemMacHealthSampler()
        let monitor = LeftoverProcessMonitor()
        self.init(preferences: preferences, notifications: notifications,
            sample: { await sampler.sample() },
            candidates: { try await monitor.snapshot(targets: $0) },
            terminate: { try await monitor.terminate($0, targets: $1) },
            fetchRunners: { throw CocoaError(.fileReadUnknown) },
            audit: { _ in throw CocoaError(.fileWriteUnknown) },
            osMajor: { ProcessInfo.processInfo.operatingSystemVersion.majorVersion },
            requestRestart: { await ServiceRestart.request($0) },
            waitForService: { try? await Task.sleep(for: .milliseconds(500)) })
    }

    init(preferences: AppPreferencesStore, notifications: AppNotificationsController,
         sample: @escaping @MainActor () async -> MacHealthSample,
         candidates: @escaping @MainActor ([LeftoverTarget]) async throws -> [InspectedRunnerProcess],
         terminate: @escaping @MainActor (InspectedRunnerProcess, [LeftoverTarget]) async throws -> Bool,
         fetchRunners: @escaping () throws -> [RunnerEntity], audit: @escaping (AuditLogEntity) throws -> Void,
         osMajor: @escaping () -> Int,
         requestRestart: @escaping @MainActor (ProcessIdentity) async -> ServiceRestartResult,
         waitForService: @escaping @MainActor () async -> Void) {
        self.osMajor = osMajor
        self.requestRestart = requestRestart
        self.waitForService = waitForService
        self.preferences = preferences
        self.notifications = notifications
        self.sample = sample
        self.candidates = candidates
        self.terminate = terminate
        self.fetchRunners = fetchRunners
        self.audit = audit
    }

    public func start(container: ModelContainer) {
        guard task == nil else { return }
        stopped = false
        fetchRunners = { try container.mainContext.fetch(FetchDescriptor<RunnerEntity>()) }
        audit = { event in
            let context = ModelContext(container)
            context.insert(event)
            try context.save()
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
    }

    public func stop() {
        stopped = true
        task?.cancel()
        task = nil
    }

    func refresh() async {
        guard !restarting, !refreshing, !stopped, !isEnding, !Task.isCancelled else { return }
        refreshing = true
        defer { refreshing = false }
        let reading = await sample()
        await observe(reading)
        guard !stopped, !Task.isCancelled, !isEnding, !restarting else { return }
        await scanLeftovers(reading)
    }

    private func observe(_ reading: MacHealthSample) async {
        guard !stopped, !Task.isCancelled else { return }
        latest = reading
        let threshold = UInt64(preferences.footprintLimitGB) * 1_000_000_000
        if warning.observe(reading, threshold: threshold) {
            let locale = preferences.language.locale
            pendingAlert = AppNotificationEvent(id: "mac-health-\(UUID().uuidString)", kind: .macHealth,
                title: AppLocalization.string("High fseventsd memory usage", locale: locale),
                message: AppLocalization.string("Open Host Telemetry to check memory usage and consider restarting your Mac.", locale: locale))
        }
        warningActive = warning.isActive
        if !warningActive { pendingAlert = nil }
        if let pendingAlert, reading.identity != nil, reading.footprintBytes != nil, await notifications.publish(pendingAlert) {
            self.pendingAlert = nil
        }
    }

    private func scanLeftovers(_ reading: MacHealthSample) async {
        do {
            let found = try await candidates(targets())
            guard !stopped, !Task.isCancelled, !isEnding else { return }
            leftovers = found
            scanFailed = false
            attempted.formIntersection(found.map(\.id))
            for process in found where !attempted.contains(process.id) {
                guard preferences.automaticallyEndLeftovers, warningActive,
                      let bytes = reading.footprintBytes, bytes > UInt64(preferences.footprintLimitGB) * 1_000_000_000,
                      !stopped, !Task.isCancelled else { break }
                await end(process, automatic: true)
            }
        } catch {
            leftovers = []
            scanFailed = true
        }
    }

    func restartService(_ expected: ProcessIdentity) async {
        guard !stopped, !Task.isCancelled, !restarting, !refreshing, !isEnding else {
            restartResult = .busy
            return
        }
        guard restartTarget == expected else { restartResult = .changed; return }
        restarting = true
        restartResult = nil
        defer { restarting = false }
        let fresh = await sample()
        latest = fresh
        guard !stopped, !Task.isCancelled, restartTarget == expected else {
            restartResult = .changed
            return
        }
        do {
            guard try fetchRunners().allSatisfy({
                ($0.status == .idle || $0.status == .offline) && $0.currentJobName == nil
            }) else { restartResult = .busy; return }
        } catch { restartResult = .failed; return }

        let detail = "fseventsd PID \(expected.pid), start \(expected.startSeconds).\(expected.startMicroseconds), \(fresh.footprintBytes ?? 0) bytes."
        do {
            try audit(AuditLogEntity(category: .system, severity: .warning,
                title: "Service restart requested", summary: detail))
            var result = await requestRestart(expected)
            var summary = detail
            if result == .sent {
                result = .unverified
                for _ in 0..<10 {
                    await waitForService()
                    let reading = await sample()
                    latest = reading
                    guard let next = reading.identity, next != expected, let bytes = reading.footprintBytes else { continue }
                    summary += " New PID \(next.pid), \(bytes) bytes."
                    result = .restarted
                    if !stopped { await observe(reading) }
                    break
                }
            }
            try audit(AuditLogEntity(category: .system, severity: .warning,
                title: "Service restart: \(result.rawValue)", summary: summary))
            restartResult = result
        } catch { restartResult = .auditFailed }
    }

    func end(_ process: InspectedRunnerProcess) async {
        await end(process, automatic: false)
    }

    private func end(_ process: InspectedRunnerProcess, automatic: Bool) async {
        guard !restarting, !stopped, !Task.isCancelled, !isEnding,
              leftovers.contains(where: { $0.id == process.id && $0.runner == process.runner }) else { return }
        isEnding = true
        defer { isEnding = false }
        let mode = automatic ? "Automatic" : "Confirmed"
        let detail = "\(mode) SIGTERM, \(process.name), PID \(process.id.pid), started \(process.id.startSeconds)."
        do {
            try record("Leftover process termination prepared", detail, process)
            attempted.insert(process.id)
            do {
                let fresh = try targets()
                guard fresh.contains(where: { $0.managed && $0.runner == process.runner }) else {
                    throw CocoaError(.fileReadUnknown)
                }
                let exited = try await terminate(process, fresh)
                outcome = exited ? .ended : .stillRunning
                if exited { leftovers.removeAll { $0.id == process.id } }
            } catch {
                outcome = .failed
                leftovers.removeAll { $0.id == process.id }
            }
            // A signal may already have been delivered during shutdown. The dedicated
            // audit context is still available even if the polling task was cancelled.
            let title = switch outcome {
            case .ended: "Leftover process exited"
            case .stillRunning: "Leftover process exit unconfirmed"
            default: "Leftover process termination refused or failed"
            }
            try record(title, detail, process)
        } catch { outcome = .failed }
    }

    private func record(_ title: String, _ detail: String, _ process: InspectedRunnerProcess) throws {
        try audit(AuditLogEntity(category: .runnerLifecycle, severity: .warning, title: title,
            summary: detail, targetRunnerName: process.runner.name))
    }

    private func targets() throws -> [LeftoverTarget] {
        try fetchRunners().map { runner in
            guard let path = runner.rootDirectoryPath, path.hasPrefix("/"), runner.workDirectoryPath.hasPrefix("/") else {
                throw CocoaError(.fileReadUnknown)
            }
            let root = URL(filePath: path, directoryHint: .isDirectory).path
            let work = URL(filePath: runner.workDirectoryPath, directoryHint: .isDirectory).path
            let owned = runner.executionMode == .direct || runner.executionMode == .launchAgent
            let idle = (runner.status == .idle || runner.status == .offline) && runner.currentJobName == nil
            let workspace = RunnerWorkspaceDirectory.isManaged(rootPath: root, workPath: work)
            let target = RunnerProcessTarget(id: runner.id, name: runner.name, rootPath: root)
            return LeftoverTarget(runner: target, workPath: work, managed: owned && idle && workspace)
        }
    }
}
