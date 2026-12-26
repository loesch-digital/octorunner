import CoreModels
import Foundation
@testable import RunnerEngine
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RunnerSupervisorOwnershipTests {
    private final class Wanted: Sendable {
        let ids = Mutex<Set<UUID>>([])
        func set(_ id: UUID, _ wanted: Bool) {
            ids.withLock { if wanted { $0.insert(id) } else { $0.remove(id) } }
        }
        func contains(_ id: UUID) -> Bool { ids.withLock { $0.contains(id) } }
    }

    private func started(_ supervisor: RunnerSupervisorActor, _ backend: SupervisorProcessFixture) async throws -> RunnerProcessHandle {
        let config = supervisorFixtureConfiguration()
        try await supervisor.configure(config)
        try await supervisor.start(runnerID: config.runnerID)
        let handle = try #require(await backend.starts.last)
        await supervisor.updateActivity(runnerID: config.runnerID, generation: handle.generation, activity: .idle)
        return handle
    }

    @Test("A listener failure that run.sh reports as success is announced and restarted",
          arguments: [RunnerRestartPolicy.always, .onNonZeroExit, .manual])
    func successStatusIsNoSuccess(policy: RunnerRestartPolicy) async throws {
        var settings = RunnerRuntimePolicy()
        settings.restartPolicy = policy
        let backend = SupervisorProcessFixture()
        let clock = RestartClockFixture()
        let supervisor = RunnerSupervisorActor(processes: backend, recoveryPolicy: settings,
            recoverySleep: { try await clock.sleep(for: $0) })
        var events = await supervisor.recoveryEvents().makeAsyncIterator()
        let handle = try await started(supervisor, backend)
        await supervisor.processExited(.init(handle: handle, status: 0))
        #expect(await supervisor.snapshot(runnerID: handle.runnerID)?.phase == (policy == .manual ? .faulted : .waitingToRestart))
        #expect(await events.next()?.kind == .crash)
    }

    @Test("A process that ends after the stop gave up waiting is no crash")
    func lateExitAfterStop() async throws {
        let backend = SupervisorProcessFixture(failingGracefulStop: true)
        let supervisor = RunnerSupervisorActor(processes: backend, recoveryPolicy: RunnerRuntimePolicy())
        let handle = try await started(supervisor, backend)
        await #expect(throws: POSIXError(.ETIMEDOUT)) { try await supervisor.stop(runnerID: handle.runnerID) }
        await supervisor.processExited(.init(handle: handle, status: -15))
        #expect(await supervisor.snapshot(runnerID: handle.runnerID)?.phase == .stopped)
        #expect(await backend.starts.count == 1)
    }

    @Test("A restart finishes although its caller was cancelled", .timeLimit(.minutes(1)))
    func restartSurvivesCancellation() async throws {
        let backend = SupervisorProcessFixture(gatedStop: true)
        let supervisor = RunnerSupervisorActor(processes: backend)
        let handle = try await started(supervisor, backend)
        let restart = Task { try await supervisor.restart(runnerID: handle.runnerID) }
        await backend.waitForStop()
        restart.cancel()
        await backend.releaseStop()
        try await restart.value
        #expect(await backend.starts.count == 2)
        #expect(await supervisor.snapshot(runnerID: handle.runnerID)?.phase == .running)
    }

    @Test("A restart whose stop took too long starts the runner after its exit", .timeLimit(.minutes(1)))
    func restartAfterSlowStop() async throws {
        let backend = SupervisorProcessFixture(failingGracefulStop: true)
        let supervisor = RunnerSupervisorActor(processes: backend)
        let handle = try await started(supervisor, backend)
        await #expect(throws: POSIXError(.ETIMEDOUT)) { try await supervisor.restart(runnerID: handle.runnerID) }
        await supervisor.processExited(.init(handle: handle, status: -15))
        #expect(await backend.nextStart(after: handle) != nil)
    }

    @Test("An aborted quit starts the runners again that it had stopped", arguments: [true, false])
    func abortedQuit(laterStep: Bool) async throws {
        let backend = SupervisorProcessFixture()
        let samples = Mutex<[URL: Int]>([:])
        let supervisor = RunnerSupervisorActor(processes: backend, activitySample: { root in
            let count = samples.withLock { counts in counts[root, default: 0] += 1; return counts[root]! }
            let stopped = await backend.stops.count
            let handles = await backend.starts
            let pid = handles.first { root.path.hasSuffix($0.runnerID.uuidString) }?.pid
            // One runner is stopped by then, and the other one has accepted a job.
            let busy = !laterStep && count > 1 && stopped > 0
            return (listenerPID: pid, workerPID: busy ? pid : nil)
        })
        let first = try await started(supervisor, backend)
        let second = try await started(supervisor, backend)
        if laterStep {
            try await supervisor.shutdownForQuit()
            #expect(await backend.stops.count == 2)
        } else {
            await #expect(throws: RunnerSupervisionError.runnerBusy) { try await supervisor.shutdownForQuit() }
            #expect(await backend.stops.count == 1)
        }
        #expect(await supervisor.resumeAfterAbortedQuit().isEmpty)
        #expect(await backend.starts.count == (laterStep ? 4 : 3))
        for id in [first.runnerID, second.runnerID] {
            #expect(await supervisor.snapshot(runnerID: id)?.phase == .running)
        }
    }

    @Test("An aborted quit does not start a runner that the user had asked to stop")
    func abortedQuitDuringDrain() async throws {
        let backend = SupervisorProcessFixture()
        let supervisor = RunnerSupervisorActor(processes: backend)
        let handle = try await started(supervisor, backend)
        await supervisor.updateActivity(runnerID: handle.runnerID, generation: handle.generation, activity: .busy)
        try await supervisor.requestDrain(runnerID: handle.runnerID, now: .zero, timeout: .seconds(10))
        await supervisor.evaluateDrains(now: .seconds(20))
        await supervisor.updateActivity(runnerID: handle.runnerID, generation: handle.generation, activity: .idle)
        try await supervisor.shutdownForQuit()
        #expect(await supervisor.resumeAfterAbortedQuit().isEmpty)
        #expect(await backend.starts.count == 1)
    }

    @Test("A runner stays wanted through quitting, and not after the user stopped it")
    func wantedRunners() async throws {
        let wanted = Wanted()
        let backend = SupervisorProcessFixture()
        let supervisor = RunnerSupervisorActor(processes: backend, wantedChanged: { wanted.set($0, $1) })
        let quit = try await started(supervisor, backend)
        #expect(wanted.contains(quit.runnerID))
        try await supervisor.shutdownForQuit()
        #expect(wanted.contains(quit.runnerID))
        await supervisor.resumeAfterAbortedQuit()

        let stopped = try await started(supervisor, backend)
        try await supervisor.stop(runnerID: stopped.runnerID)
        #expect(!wanted.contains(stopped.runnerID))

        let drained = try await started(supervisor, backend)
        await supervisor.updateActivity(runnerID: drained.runnerID, generation: drained.generation, activity: .busy)
        try await supervisor.requestDrain(runnerID: drained.runnerID)
        #expect(!wanted.contains(drained.runnerID))
        try await supervisor.cancelDrain(runnerID: drained.runnerID, expectedGeneration: drained.generation)
        #expect(wanted.contains(drained.runnerID))
        #expect(await supervisor.snapshot(runnerID: drained.runnerID)?.phase == .running)
    }

    @Test("Stop after the current job waits for the job without a time limit", .timeLimit(.minutes(1)))
    func unlimitedDrain() async throws {
        let backend = SupervisorProcessFixture()
        let busy = Mutex(true)
        let polls = AsyncStream<Void>.makeStream()
        let supervisor = RunnerSupervisorActor(processes: backend, activitySample: { _ in
            let pid = await backend.pid(at: 0)
            return (listenerPID: pid, workerPID: busy.withLock { $0 } ? pid : nil)
        }, drainPoll: {
            for await _ in polls.stream { return }
            throw CancellationError()
        })
        let handle = try await started(supervisor, backend)
        await supervisor.updateActivity(runnerID: handle.runnerID, generation: handle.generation, activity: .busy)
        try await supervisor.requestDrain(runnerID: handle.runnerID)
        await supervisor.evaluateDrains(now: .seconds(86_400))
        #expect(await supervisor.snapshot(runnerID: handle.runnerID)?.phase == .draining)
        busy.withLock { $0 = false }
        polls.continuation.yield(())
        while await backend.stops.isEmpty { await Task.yield() }
        #expect(await backend.stops.count == 1)
    }

    @Test("A process of an earlier session is reported, not restarted in a loop, and only stopped while idle")
    func leftoverProcess() async throws {
        let backend = SupervisorProcessFixture()
        let worker = Mutex<Int32?>(8)
        let stopped = Mutex<[Int32]>([])
        let supervisor = RunnerSupervisorActor(processes: backend, startCheck: { _ in throw RunnerSupervisionError.alreadyRunning },
            activitySample: { _ in (listenerPID: 7, workerPID: worker.withLock { $0 }) }, recoveryPolicy: RunnerRuntimePolicy(),
            stopLeftoverListener: { _, pid in stopped.withLock { $0.append(pid) } })
        let config = supervisorFixtureConfiguration()
        #expect(try await supervisor.leftoverActivity(of: config) == .busy)
        await #expect(throws: RunnerSupervisionError.runnerBusy) { try await supervisor.stopLeftover(of: config) }
        worker.withLock { $0 = nil }
        #expect(try await supervisor.leftoverActivity(of: config) == .idle)
        try await supervisor.configure(config)
        await #expect(throws: RunnerSupervisionError.alreadyRunning) { try await supervisor.start(runnerID: config.runnerID) }
        #expect(await supervisor.snapshot(runnerID: config.runnerID)?.phase == .stopped)
        try await supervisor.stopLeftover(of: config)
        #expect(stopped.withLock { $0 } == [7])
        #expect(await backend.starts.isEmpty)
    }

    @Test("Processes with a living parent, another folder or another program are not taken for a leftover")
    func leftoverIdentity() throws {
        #expect(throws: RunnerSupervisionError.notManaged) {
            try LeftoverRunnerProcess.orphanedGroup(of: getpid(), in: FileManager.default.temporaryDirectory)
        }
        #expect(throws: RunnerSupervisionError.notManaged) {
            try LeftoverRunnerProcess.orphanedGroup(of: 1, in: URL(filePath: "/"))
        }
    }
}
