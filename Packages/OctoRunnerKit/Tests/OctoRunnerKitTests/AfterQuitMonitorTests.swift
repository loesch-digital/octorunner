@testable import BackgroundMonitoringKit
import Foundation
import Synchronization
import Testing

struct AfterQuitMonitorTests {
    @Test("A failed check does not end monitoring, and removing the configuration ends it at once", .timeLimit(.minutes(1)))
    func survivesFailures() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MonitoringSnapshotStore(directory: directory)
        let configuration = MonitoringConfiguration(runners: [])
        try store.writeConfiguration(configuration)
        let checks = Mutex(0)
        let failures = Mutex(0)
        let monitor = AfterQuitMonitor(directory: directory, interval: .milliseconds(50)) { _ in
            let count = checks.withLock { $0 += 1; return $0 }
            if count == 1 { throw POSIXError(.ENOSPC) }
        }
        let run = Task { await monitor.run(revision: configuration.revision) { _ in failures.withLock { $0 += 1 } } }
        while checks.withLock({ $0 }) < 3 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(failures.withLock { $0 } == 1)
        try store.removeConfiguration()
        await run.value
    }

    @Test("Between two checks only a file event wakes the monitor", .timeLimit(.minutes(1)))
    func endsOnEvent() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MonitoringSnapshotStore(directory: directory)
        let configuration = MonitoringConfiguration(runners: [])
        try store.writeConfiguration(configuration)
        let started = AsyncStream<Void>.makeStream()
        let monitor = AfterQuitMonitor(directory: directory, interval: .seconds(3_600)) { _ in started.continuation.yield(()) }
        let run = Task { await monitor.run(revision: configuration.revision) { _ in } }
        for await _ in started.stream { break }
        try store.writeConfiguration(MonitoringConfiguration(runners: []))
        await run.value
    }

    @Test("Cancelling ends the monitor", .timeLimit(.minutes(1)))
    func cancellation() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MonitoringSnapshotStore(directory: directory)
        let configuration = MonitoringConfiguration(runners: [])
        try store.writeConfiguration(configuration)
        let monitor = AfterQuitMonitor(directory: directory, interval: .seconds(3_600)) { _ in }
        let run = Task { await monitor.run(revision: configuration.revision) { _ in } }
        run.cancel()
        await run.value
    }
}
