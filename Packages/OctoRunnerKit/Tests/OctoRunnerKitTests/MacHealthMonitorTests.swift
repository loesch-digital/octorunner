import CoreModels
import Foundation
import SwiftData
import TelemetryKit
import Testing
@testable import AppShellFeature

@MainActor
struct MacHealthMonitorTests {
    @Test func preferencesPersistWithSafeDefaults() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferencesStore(defaults: defaults)
        #expect(preferences.footprintLimitGB == 2)
        #expect(!preferences.automaticallyEndLeftovers)
        preferences.footprintLimitGB = 0
        #expect(preferences.footprintLimitGB == 1)
        preferences.footprintLimitGB = 500
        preferences.automaticallyEndLeftovers = true
        let restored = AppPreferencesStore(defaults: defaults)
        #expect(restored.footprintLimitGB == 128)
        #expect(restored.automaticallyEndLeftovers)
    }

    @Test func warningWorksWithoutNotificationConsentAndDeliversOnce() async throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        for _ in 0..<3 { await fixture.monitor.refresh() }
        #expect(fixture.monitor.warningActive)
        #expect(await fixture.client.events.isEmpty)
        fixture.preferences.notificationPolicy.enabled = true
        await fixture.monitor.refresh()
        await fixture.monitor.refresh()
        #expect(await fixture.client.events.map(\.kind) == [.macHealth])
        fixture.preferences.footprintLimitGB = 4
        await fixture.monitor.refresh()
        #expect(!fixture.monitor.warningActive)
    }

    @Test func manualAndAutomaticUseTheSameAuditPath() async throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        await fixture.monitor.refresh()
        #expect(fixture.monitor.leftovers.count == 1)
        #expect(fixture.signals == 0)
        await fixture.monitor.end(fixture.process)
        #expect(fixture.signals == 1)
        #expect(fixture.monitor.outcome == .ended)
        #expect(fixture.monitor.leftovers.isEmpty)
        #expect(fixture.records.count == 2)
        fixture.pid += 1
        fixture.preferences.automaticallyEndLeftovers = true
        await fixture.monitor.refresh()
        #expect(fixture.signals == 1)
        await fixture.monitor.refresh()
        #expect(fixture.signals == 2)
        #expect(fixture.records.count == 4)
        #expect(fixture.records.last?.summary.contains("Automatic") == true)
    }

    @Test func unrelatedOrImportedWorkspaceCannotAuthorizeTermination() async throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        await fixture.monitor.refresh()
        fixture.runner.workDirectoryPath = "/test"
        await fixture.monitor.end(fixture.process)
        #expect(fixture.signals == 0)
        fixture.runner.workDirectoryPath = AppIdentity.managedRunnersDirectory.appending(path: "fixture/_work").path
        fixture.runner.executionMode = .external
        await fixture.monitor.refresh()
        await fixture.monitor.end(fixture.process)
        #expect(fixture.signals == 0)
    }

    @Test func failedIntentAndNewBusyStateBlockSignals() async throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        await fixture.monitor.refresh()
        fixture.failAudit = true
        await fixture.monitor.end(fixture.process)
        #expect(fixture.signals == 0)
        #expect(fixture.monitor.outcome == .failed)
        fixture.failAudit = false
        fixture.runner.status = .busy
        await fixture.monitor.end(fixture.process)
        #expect(fixture.signals == 0)
        #expect(fixture.records.count == 2)
    }

    @Test func stopDuringVerificationKeepsResultInAuditLog() async throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        fixture.stopDuringExit = true
        await fixture.monitor.refresh()
        await fixture.monitor.end(fixture.process)
        #expect(fixture.signals == 1)
        #expect(fixture.records.count == 2)
        #expect(fixture.records.last?.title == "Leftover process exited")
    }

    @Test func missingFootprintCannotTriggerAutomaticAction() async throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        for _ in 0..<3 { await fixture.monitor.refresh() }
        fixture.preferences.automaticallyEndLeftovers = true
        fixture.bytes = nil
        await fixture.monitor.refresh()
        #expect(fixture.monitor.warningActive)
        #expect(fixture.signals == 0)
    }

    @Test func uncertainExitIsRecordedAndAutomaticRequestsDoNotRepeat() async throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        fixture.exited = false
        fixture.preferences.automaticallyEndLeftovers = true
        for _ in 0..<4 { await fixture.monitor.refresh() }
        #expect(fixture.signals == 1)
        #expect(fixture.monitor.outcome == .stillRunning)
        #expect(fixture.records.count == 2)
    }
}

@MainActor
private final class HealthFixture {
    let suite = UUID().uuidString
    let defaults: UserDefaults
    let preferences: AppPreferencesStore
    let client = HealthNotificationClient()
    let runner = RunnerEntity(name: "test", scopeUrl: URL(fileURLWithPath: "/test"),
        workDirectory: AppIdentity.managedRunnersDirectory.appending(path: "fixture/_work"), executionMode: .direct)
    var records: [AuditLogEntity] = []
    var pid: Int32 = 42
    var bytes: UInt64? = 3_000_000_000
    var stopDuringExit = false
    var signals = 0
    var failAudit = false
    var exited = true
    var now = Date.now

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        preferences = AppPreferencesStore(defaults: defaults)
    }

    func clean() { defaults.removePersistentDomain(forName: suite) }

    var process: InspectedRunnerProcess {
        let metadata = RunnerProcessMetadata(identity: .init(pid: pid, startSeconds: 30, startMicroseconds: 1),
            parentPID: 1, userID: 501, executablePath: "/test/_work/fixture", cpuTimeSeconds: nil, residentBytes: nil)
        return InspectedRunnerProcess(runner: .init(id: runner.id, name: runner.name, rootPath: URL(filePath: runner.rootDirectoryPath ?? "/").path),
            metadata: metadata, cpuPercent: nil, sampledAt: now)
    }

    lazy var monitor: MacHealthMonitor = MacHealthMonitor(preferences: preferences,
        notifications: AppNotificationsController(preferences: preferences, client: client),
        sample: { [unowned self] in
            now.addTimeInterval(60)
            return MacHealthSample(sampledAt: now, identity: .init(pid: 21, startSeconds: 10, startMicroseconds: 1),
                footprintBytes: bytes, swapUsedBytes: nil, swapTotalBytes: nil)
        },
        candidates: { [unowned self] _ in [process] },
        terminate: { [unowned self] _, _ in
            signals += 1
            if stopDuringExit { monitor.stop() }
            return exited
        },
        fetchRunners: { [unowned self] in [runner] },
        audit: { [unowned self] event in
            if failAudit { throw CocoaError(.fileWriteUnknown) }
            records.append(event)
        })
}

private actor HealthNotificationClient: AppNotificationClient {
    var events: [AppNotificationEvent] = []
    func authorizationStatus() -> NotificationAuthorizationState { .allowed }
    func requestAuthorization() -> Bool { false }
    func deliver(_ event: AppNotificationEvent, soundEnabled: Bool) { events.append(event) }
}
