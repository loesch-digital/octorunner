import Darwin
import Foundation
import Synchronization
@testable import TelemetryKit
import Testing

struct LeftoverProcessTests {
    private let runner = RunnerProcessTarget(id: UUID(), name: "Fixture", rootPath: "/fixture")
    private let work = "/fixture/_work"
    private var target: LeftoverTarget { LeftoverTarget(runner: runner, workPath: work, managed: true) }

    private func process(_ pid: Int32 = 12, parent: Int32 = 1, start: UInt64 = 100,
                         uid: UInt32 = 501, path: String = "/usr/bin/helper") -> RunnerProcessMetadata {
        RunnerProcessMetadata(identity: ProcessIdentity(pid: pid, startSeconds: start, startMicroseconds: 1),
                              parentPID: parent, userID: uid, executablePath: path, cpuTimeSeconds: nil, residentBytes: 512)
    }

    private func backend() -> LeftoverFixture {
        let backend = LeftoverFixture()
        backend.update([process()], at: 10, cwd: [12: work + "/repo"])
        return backend
    }

    @Test func continuousEvidence() async throws {
        let backend = backend()
        let monitor = LeftoverProcessMonitor(backend: backend, userID: 501)
        #expect(try await monitor.snapshot(targets: [target]).isEmpty)
        let rows = [process(), process(13, path: work + "/tool"), process(14, path: work + "-other/tool"),
                    process(15, parent: 99), process(16, uid: 502), process(17), process(18, parent: 19),
                    process(19, parent: 18), process(20, parent: 21), process(21, start: 101),
                    process(22, path: "/fixture/bin/Runner.Listener"), process(23, parent: 22),
                    process(24, parent: 12), process(25, path: work + "/tool")]
        let directories: [Int32: String] = [12: work, 13: "/tmp", 14: "/tmp", 15: work, 16: work, 18: work,
                                            19: work, 20: work, 21: "/tmp", 22: work, 23: work, 24: work]
        for minute in 1...9 {
            backend.update(rows, at: 10 + Double(minute * 60), cwd: directories)
            #expect(try await monitor.snapshot(targets: [target]).isEmpty)
        }
        backend.update(rows, at: 609, cwd: directories)
        #expect(try await monitor.snapshot(targets: [target]).isEmpty)
        backend.update(rows, at: 610, cwd: directories)
        #expect(try await monitor.snapshot(targets: [target]).map(\.id.pid) == [12])
        backend.update(rows, at: 670, cwd: directories)
        #expect(try await monitor.snapshot(targets: [target]).map(\.id.pid) == [12, 13, 24])
    }

    @Test func uniqueManagedFolder() async throws {
        let backend = backend()
        let monitor = LeftoverProcessMonitor(backend: backend, userID: 501)
        let external = RunnerProcessTarget(id: UUID(), name: "Imported", rootPath: "/external")
        let nested = LeftoverTarget(runner: external, workPath: work + "/nested", managed: false)
        _ = try await ready(monitor, backend)
        #expect(try await monitor.snapshot(targets: [target, nested]).isEmpty)
        #expect(try await monitor.snapshot(targets: [target, target]).isEmpty)
        #expect(try await monitor.snapshot(targets: [.init(runner: external, workPath: work, managed: false)]).isEmpty)
        let conflicting = LeftoverTarget(runner: external, workPath: "/external/work", managed: false)
        for minute in 1...11 {
            backend.update([process(path: "/external/work/bin")], at: 610 + Double(minute * 60), cwd: [12: work])
            #expect(try await monitor.snapshot(targets: [target, conflicting]).isEmpty)
        }
    }

    @Test(arguments: ["/workspaces/build/imported", "/workspaces/build", "/workspaces"])
    func overlappingInstallation(root: String) async throws {
        let backend = backend()
        let monitor = LeftoverProcessMonitor(backend: backend, userID: 501)
        let imported = RunnerProcessTarget(id: UUID(), name: "Imported", rootPath: root)
        let managed = LeftoverTarget(runner: runner, workPath: "/workspaces/build", managed: true)
        let other = LeftoverTarget(runner: imported, workPath: "/external/builds", managed: false)
        let rows = [process(path: managed.workPath + "/imported/bin/helper"), process(13),
                    process(14, path: root + "/bin/Runner.Worker")]
        for minute in 0...10 {
            backend.update(rows, at: 10 + Double(minute * 60), cwd: [12: "/tmp", 13: managed.workPath + "/imported"])
            let candidates = try await monitor.snapshot(targets: [managed, other])
            #expect(candidates.isEmpty)
        }
    }

    @Test func staleConfirmationAfterWorkspaceMove() async throws {
        let backend = backend()
        backend.exits.withLock { $0 = true }
        let monitor = LeftoverProcessMonitor(backend: backend, userID: 501)
        let selected = try await ready(monitor, backend)
        let moved = LeftoverTarget(runner: runner, workPath: "/external/builds", managed: true)
        for minute in 1...11 {
            backend.update([process()], at: 610 + Double(minute * 60), cwd: [12: moved.workPath])
            _ = try await monitor.snapshot(targets: [moved])
        }
        await #expect(throws: RunnerProcessError.self) {
            try await monitor.terminate(selected, targets: [moved])
        }
        #expect(backend.signalled.isEmpty)
    }

    private func ready(_ monitor: LeftoverProcessMonitor, _ backend: LeftoverFixture) async throws -> InspectedRunnerProcess {
        for minute in 0..<10 {
            backend.update([process()], at: 10 + Double(minute * 60), cwd: [12: work])
            #expect(try await monitor.snapshot(targets: [target]).isEmpty)
        }
        backend.update([process()], at: 610, cwd: [12: work])
        return try #require(try await monitor.snapshot(targets: [target]).first)
    }

    @Test func missedObservationsResetGrace() async throws {
        let backend = backend()
        let monitor = LeftoverProcessMonitor(backend: backend, userID: 501)
        let selected = try await ready(monitor, backend)
        backend.update([process()], at: 1_210, cwd: [12: work])
        #expect(try await monitor.snapshot(targets: [target]).isEmpty)
        await #expect(throws: RunnerProcessError.self) {
            try await monitor.terminate(selected, targets: [target])
        }
        #expect(backend.signalled.isEmpty)
    }

    @Test func externalWorkspaceAndFailedScan() async throws {
        let backend = backend()
        let monitor = LeftoverProcessMonitor(backend: backend, userID: 501)
        let folder = "/workspaces/fixture"
        let external = LeftoverTarget(runner: runner, workPath: folder + "/", managed: true)
        for minute in 0...10 {
            backend.update([process()], at: 10 + Double(minute * 60), cwd: [12: folder + "/repo"])
            let rows = try await monitor.snapshot(targets: [external])
            #expect(rows.count == (minute == 10 ? 1 : 0))
        }
        backend.unavailable.withLock { $0 = true }
        await #expect(throws: RunnerProcessError.self) {
            try await monitor.snapshot(targets: [external])
        }
        backend.unavailable.withLock { $0 = false }
        #expect(try await monitor.snapshot(targets: [external]).isEmpty)
    }

    @Test func confirmationRechecks() async throws {
        let worker = process(40, path: "/fixture/bin.1.2.3/Runner.Worker")
        let unresolvedWorker = process(41, path: "/outside/bin/Runner.Worker")
        for changed in [[process(start: 101)], [process(parent: 29)], [process(), worker],
                        [process(), unresolvedWorker], [process(uid: 502)]] {
            let backend = backend()
            let monitor = LeftoverProcessMonitor(backend: backend, userID: 501)
            let selected = try await ready(monitor, backend)
            backend.update(changed, at: 611, cwd: [12: work])
            await #expect(throws: RunnerProcessError.self) {
                try await monitor.terminate(selected, targets: [target])
            }
            #expect(backend.signalled.isEmpty)
            backend.update([process()], at: 612, cwd: [12: work])
            #expect(try await monitor.snapshot(targets: [target]).isEmpty)
        }
    }

    @Test func workingDirectoryChangesImmediatelyBeforeSignal() async throws {
        let backend = backend()
        backend.exits.withLock { $0 = true }
        let monitor = LeftoverProcessMonitor(backend: backend, userID: 501)
        let selected = try await ready(monitor, backend)
        backend.nextDirectory.withLock { $0 = "/tmp" }
        await #expect(throws: RunnerProcessError.self) {
            try await monitor.terminate(selected, targets: [target])
        }
        #expect(backend.signalled.isEmpty)
    }

    @Test(arguments: [true, false])
    func boundedVerification(exits: Bool) async throws {
        let backend = backend()
        backend.exits.withLock { $0 = exits }
        let monitor = LeftoverProcessMonitor(backend: backend, userID: 501, exitTimeout: .zero)
        let selected = try await ready(monitor, backend)
        let gone = try await monitor.terminate(selected, targets: [target])
        #expect(gone == exits)
        #expect(backend.signalled == [selected.id])
    }

    @Test func nativeWorkingDirectoryAndExit() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        child.currentDirectoryURL = directory
        try child.run()
        defer { if child.isRunning { child.terminate() } }

        let backend = SystemRunnerProcessBackend()
        let rows = try backend.leftoverSample().processes
        let own = try #require(rows.first { $0.identity.pid == child.processIdentifier })
        #expect(backend.workingDirectory(of: own) == backend.canonicalPath(directory.path(percentEncoded: false)))
        #expect(!backend.hasExited(own.identity))
        try backend.requestTermination(of: own)
        child.waitUntilExit()
        #expect(child.terminationStatus == SIGTERM)
        #expect(backend.hasExited(own.identity))
    }
}

private final class LeftoverFixture: LeftoverProcessBackend {
    private let inspector = InspectorBackend([])
    private let directories = Mutex<[Int32: String]>([:])
    let exits = Mutex(false)
    let unavailable = Mutex(false)
    let nextDirectory = Mutex<String?>(nil)
    var signalled: [ProcessIdentity] { inspector.signalled }

    func update(_ rows: [RunnerProcessMetadata], at uptime: Double, cwd: [Int32: String]) {
        inspector.replace(.init(uptime: uptime, sampledAt: Date(timeIntervalSince1970: uptime + 1_000), processes: rows))
        directories.withLock { $0 = cwd }
    }

    func sample() throws -> RunnerProcessSample { try inspector.sample() }
    func leftoverSample() throws -> RunnerProcessSample {
        if unavailable.withLock({ $0 }) { throw RunnerProcessError.unavailable }
        return try sample()
    }
    func requestTermination(of process: RunnerProcessMetadata) throws { try inspector.requestTermination(of: process) }
    func workingDirectory(of process: RunnerProcessMetadata) -> String? {
        let replacement = nextDirectory.withLock { value in
            defer { value = nil }
            return value
        }
        return directories.withLock { table in
            defer { if let replacement { table[process.identity.pid] = replacement } }
            return table[process.identity.pid]
        }
    }
    func hasExited(_ identity: ProcessIdentity) -> Bool { exits.withLock { $0 } }
    func canonicalPath(_ path: String) -> String? { path.hasSuffix("/") ? String(path.dropLast()) : path }
}
