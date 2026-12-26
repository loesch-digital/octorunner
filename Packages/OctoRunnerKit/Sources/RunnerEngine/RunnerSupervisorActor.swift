import CoreModels
import Foundation
import ServiceManagement

public actor RunnerSupervisorActor: LoginItemServicing, RunnerServiceStateReading {
    private struct Runtime {
        var configuration: ManagedRunnerConfiguration
        var generation: UUID?
        var handle: RunnerProcessHandle?
        var phase: RunnerRuntimePhase = .stopped
        var activity: RunnerActivity = .unknown
        var activityObservedAt: ContinuousClock.Instant?
        var lastExitStatus: Int32?
        var cancelStart = false
        var deadline: Duration?
        var recoveryHistory = RunnerRestartHistory()
        var recoveryStartedAt: ContinuousClock.Instant?
        var automaticPendingStart = false
        var startOrder: UInt64 = 0
        /// The process that was asked to end. It can exit after the stop call gave up waiting.
        var terminationRequested: UUID?
        /// Set when a restart or an aborted quit still waits for that exit.
        var startAfterExit = false

        func hasFreshIdleObservation(at now: ContinuousClock.Instant) -> Bool {
            guard activity == .idle, let activityObservedAt, activityObservedAt <= now else { return false }
            return activityObservedAt.duration(to: now) <= .seconds(20)
        }
    }
    private let processes: any RunnerProcessControlling
    private let startCheck: @Sendable (ManagedRunnerConfiguration) async throws -> Void
    private let activitySample: (@Sendable (URL) async throws -> (listenerPID: Int32?, workerPID: Int32?))?
    private let recoverySleep: @Sendable (Duration) async throws -> Void
    private let lowPowerMode: @Sendable () -> Bool
    private let drainPoll: @Sendable () async throws -> Void
    private let stopLeftoverListener: @Sendable (ManagedRunnerConfiguration, Int32) async throws -> Void
    private var recoveryPolicy: RunnerRuntimePolicy?
    private var admission: RunnerAdmissionController
    private var nextStartOrder: UInt64 = 0
    private let origin = ContinuousClock.now
    private var runners: [UUID: Runtime] = [:]
    private var startingWaiters: [UUID: [CheckedContinuation<Void, any Error>]] = [:]
    private var monitors: [UUID: Task<Void, Never>] = [:]
    private var drainTimers: [UUID: Task<Void, Never>] = [:]
    private var recoveryTimers: [UUID: Task<Void, Never>] = [:]
    private let recoverySource = AsyncStream<RunnerRecoveryEvent>.makeStream()
    private var removedOrReserved: Set<UUID> = []
    private var stopChecks: [UUID: RunnerProcessHandle] = [:]
    private var reservedPaths: Set<String> = []
    private var isQuitting = false
    private var stoppedForQuit: Set<UUID> = []
    private let wantedChanged: @Sendable (UUID, Bool) -> Void

    public init(
        processes: any RunnerProcessControlling = ManagedRunnerProcess(),
        startCheck: @escaping @Sendable (ManagedRunnerConfiguration) async throws -> Void = { _ in },
        activitySample: (@Sendable (URL) async throws -> (listenerPID: Int32?, workerPID: Int32?))? = nil,
        recoveryPolicy: RunnerRuntimePolicy? = nil,
        lowPowerMode: @escaping @Sendable () -> Bool = { false },
        recoverySleep: @escaping @Sendable (Duration) async throws -> Void = { try await ContinuousClock().sleep(for: $0) },
        drainPoll: @escaping @Sendable () async throws -> Void = { try await ContinuousClock().sleep(for: .seconds(2)) },
        stopLeftoverListener: @escaping @Sendable (ManagedRunnerConfiguration, Int32) async throws -> Void = {
            try await LeftoverRunnerProcess.stop($0, listenerPID: $1)
        },
        maximumConcurrentRunners: Int = 64,
        wantedChanged: @escaping @Sendable (UUID, Bool) -> Void = { _, _ in }
    ) {
        self.wantedChanged = wantedChanged
        self.processes = processes
        self.startCheck = startCheck
        self.activitySample = activitySample
        self.recoveryPolicy = recoveryPolicy?.validated()
        self.recoverySleep = recoverySleep
        self.lowPowerMode = lowPowerMode
        self.drainPoll = drainPoll
        self.stopLeftoverListener = stopLeftoverListener
        admission = RunnerAdmissionController(limit: maximumConcurrentRunners)
    }
    deinit {
        for task in monitors.values { task.cancel() }
        for task in drainTimers.values { task.cancel() }
        for task in recoveryTimers.values { task.cancel() }
        recoverySource.continuation.finish()
    }

    public func configure(_ configuration: ManagedRunnerConfiguration) throws {
        guard !removedOrReserved.contains(configuration.runnerID) else { throw RunnerSupervisionError.notManaged }
        guard !configuration.name.isEmpty, configuration.rootDirectory.isFileURL else { throw RunnerSupervisionError.invalidConfiguration }
        if let runtime = runners[configuration.runnerID] {
            if runtime.configuration == configuration { return }
            guard runtime.handle == nil, runtime.phase != .starting else { throw RunnerSupervisionError.operationInProgress }
        }
        if configuration.mode == .direct, runners.values.contains(where: { runtime in
            runtime.configuration.runnerID != configuration.runnerID && runtime.configuration.mode == .direct
                && runtime.configuration.rootDirectory.standardizedFileURL.path == configuration.rootDirectory.standardizedFileURL.path
        }) {
            throw RunnerSupervisionError.notManaged
        }
        cancelScheduledRestart(runnerID: configuration.runnerID)
        runners[configuration.runnerID] = Runtime(configuration: configuration)
    }

    public func snapshot(runnerID: UUID) -> RunnerRuntimeSnapshot? {
        guard let runtime = runners[runnerID] else { return nil }
        return .init(runnerID: runnerID, mode: runtime.configuration.mode, generation: runtime.generation,
            pid: runtime.handle?.pid, startedAt: runtime.handle?.startedAt, phase: runtime.phase,
            activity: runtime.activity, lastExitStatus: runtime.lastExitStatus)
    }

    public func processObservationTargets() -> [RunnerProcessObservationTarget] {
        runners.values.compactMap { runtime in
            runtime.handle.map {
                RunnerProcessObservationTarget(rootPath: runtime.configuration.rootDirectory.standardizedFileURL.path, handle: $0)
            }
        }
    }

    public func runtimePhases() -> [UUID: RunnerRuntimePhase] {
        runners.mapValues(\.phase)
    }

    /// The activity of a listener or job in this folder that this app session does not own. It survives when
    /// OctoRunner ends unexpectedly. Returns nil when nothing runs there.
    public func leftoverActivity(of configuration: ManagedRunnerConfiguration) async throws -> RunnerActivity? {
        guard configuration.mode == .direct, let activitySample, !isOwned(configuration.runnerID) else { return nil }
        let sample = try await activitySample(configuration.rootDirectory)
        guard !isOwned(configuration.runnerID) else { return nil }
        if sample.workerPID != nil { return .busy }
        return sample.listenerPID == nil ? nil : .idle
    }

    /// Ends an idle listener of an earlier app session. Jobs are never interrupted here.
    public func stopLeftover(of configuration: ManagedRunnerConfiguration) async throws {
        let path = configuration.rootDirectory.standardizedFileURL.path
        guard configuration.mode == .direct, let activitySample, !isOwned(configuration.runnerID) else {
            throw RunnerSupervisionError.notManaged
        }
        guard !isQuitting, reservedPaths.insert(path).inserted else { throw RunnerSupervisionError.operationInProgress }
        defer {
            reservedPaths.remove(path)
            scheduleCapacityReview()
        }
        let sample = try await activitySample(configuration.rootDirectory)
        guard sample.workerPID == nil else { throw RunnerSupervisionError.runnerBusy }
        guard let listener = sample.listenerPID else { return }
        try await stopLeftoverListener(configuration, listener)
    }

    private func isOwned(_ runnerID: UUID) -> Bool {
        runners[runnerID]?.handle != nil || runners[runnerID]?.phase == .starting
    }

    public func consoleLogs(for runnerID: UUID) async -> AsyncStream<RunnerLogSnapshot> {
        guard !removedOrReserved.contains(runnerID) else { return AsyncStream { $0.finish() } }
        return await processes.consoleLogs(for: runnerID)
    }

    /// One app-lifetime consumer. Events carry lifecycle metadata only.
    public func recoveryEvents() -> AsyncStream<RunnerRecoveryEvent> { recoverySource.stream }

    public func observeProcesses(_ target: RunnerProcessObservationTarget, listenerPID: Int32?,
                                 workerPID: Int32?, observedAt: ContinuousClock.Instant) async {
        let handle = target.handle
        guard !Task.isCancelled, runners[handle.runnerID]?.handle == handle else { return }
        let activity = await processes.activity(for: handle, listenerPID: listenerPID, workerPID: workerPID)
        guard !Task.isCancelled else { return }
        await updateActivity(runnerID: handle.runnerID, generation: handle.generation, activity: activity, observedAt: observedAt)
    }

    public func start(runnerID: UUID) async throws {
        try await start(runnerID: runnerID, automatic: false)
    }

    private func start(runnerID: UUID, automatic: Bool) async throws {
        try Task.checkCancellation()
        guard !isQuitting else { throw RunnerSupervisionError.operationInProgress }
        enqueuePowerDeferredStarts()
        fillCapacity()
        guard !removedOrReserved.contains(runnerID) else { throw RunnerSupervisionError.notManaged }
        guard let runtime = runners[runnerID], runtime.configuration.mode == .direct else { throw RunnerSupervisionError.notManaged }
        guard !reservedPaths.contains(runtime.configuration.rootDirectory.standardizedFileURL.path) else {
            throw RunnerSupervisionError.operationInProgress
        }
        if runtime.phase == .starting, let generation = runtime.generation {
            try await waitForStart(generation)
            try Task.checkCancellation()
            return
        }
        if runtime.phase == .stopping { throw RunnerSupervisionError.operationInProgress }
        if runtime.handle != nil { return }
        if runtime.phase == .waitingForCapacity { return }
        if !automatic {
            recoveryTimers.removeValue(forKey: runnerID)?.cancel()
            runners[runnerID]?.recoveryHistory = RunnerRestartHistory()
        }
        let generation = runtime.phase == .waitingForPower ? runtime.generation ?? UUID() : UUID()
        if runtime.phase != .waitingForPower {
            nextStartOrder &+= 1
            runners[runnerID]?.startOrder = nextStartOrder
        }
        let ticket = RunnerAdmissionTicket(runnerID: runnerID, generation: generation)
        runners[runnerID]?.generation = generation
        if deferForPower(runnerID: runnerID, automatic: automatic) {
            wantedChanged(runnerID, true)
            return
        }
        guard admission.request(ticket) == .admitted else {
            runners[runnerID]?.automaticPendingStart = automatic
            runners[runnerID]?.phase = .waitingForCapacity
            wantedChanged(runnerID, true)
            return
        }
        markStarting(runnerID)
        try await launch(runtime.configuration, ticket: ticket, automatic: automatic)
    }

    private func markStarting(_ runnerID: UUID) {
        runners[runnerID]?.phase = .starting
        runners[runnerID]?.cancelStart = false
        runners[runnerID]?.startAfterExit = false
    }

    private func launch(_ configuration: ManagedRunnerConfiguration, ticket: RunnerAdmissionTicket,
                        automatic: Bool) async throws {
        let runnerID = ticket.runnerID
        let generation = ticket.generation
        do {
            try await startCheck(configuration)
            try Task.checkCancellation()
            if runners[runnerID]?.cancelStart == true { throw CancellationError() }
            if automatic, !allowsRecovery { throw CancellationError() }
            if deferForPower(runnerID: runnerID, automatic: automatic) {
                releaseCapacity(ticket)
                finishStart(generation, result: .success(()))
                return
            }
            runners[runnerID]?.lastExitStatus = nil
            let handle = try await processes.start(configuration: configuration, generation: generation)
            runners[runnerID]?.handle = handle
            runners[runnerID]?.phase = .running
            runners[runnerID]?.activity = .unknown
            runners[runnerID]?.recoveryStartedAt = .now
            monitors[runnerID] = Task { [weak self, processes] in
                let events = await processes.exits(for: handle)
                for await exit in events {
                    guard !Task.isCancelled else { return }
                    await self?.processExited(exit)
                }
            }
            if Task.isCancelled || runners[runnerID]?.cancelStart == true {
                try await stop(runnerID: runnerID, force: true)
                throw CancellationError()
            }
            wantedChanged(runnerID, true)
            finishStart(generation, result: .success(()))
        } catch {
            if runners[runnerID]?.generation == generation, runners[runnerID]?.phase == .starting {
                releaseCapacity(ticket)
                if Task.isCancelled || runners[runnerID]?.cancelStart == true || error is CancellationError {
                    runners[runnerID]?.phase = .stopped
                    let cancellation = CancellationError()
                    finishStart(generation, result: .failure(cancellation))
                    throw cancellation
                }
                if case RunnerSupervisionError.alreadyRunning = error {
                    // Another owner runs this folder. That is no failure of the runner, and retrying cannot help.
                    runners[runnerID]?.phase = .stopped
                    finishStart(generation, result: .failure(error))
                    throw error
                }
                runners[runnerID]?.phase = .faulted
                runners[runnerID]?.lastExitStatus = nil
                considerRecovery(runnerID: runnerID, generation: generation, status: nil, uptime: .zero, intentional: false)
            }
            finishStart(generation, result: .failure(error))
            throw error
        }
    }

    /// `untilNextLaunch` marks a stop that belongs to quitting the app: the runner starts again with it.
    public func stop(runnerID: UUID, untilNextLaunch: Bool = false) async throws {
        try await stop(runnerID: runnerID, force: false)
        if !untilNextLaunch { wantedChanged(runnerID, false) }
    }
    public func forceStop(runnerID: UUID, expectedGeneration: UUID? = nil, untilNextLaunch: Bool = false) async throws {
        if let expectedGeneration, runners[runnerID]?.handle?.generation != expectedGeneration {
            throw RunnerSupervisionError.operationInProgress
        }
        try await stop(runnerID: runnerID, force: true)
        if !untilNextLaunch { wantedChanged(runnerID, false) }
    }

    /// Belongs to the supervisor once accepted: a closed dialog must not leave the runner stopped.
    public func restart(runnerID: UUID) async throws {
        try await Task {
            do {
                try await stop(runnerID: runnerID, force: false)
            } catch {
                startAfterLateExit(runnerID)
                throw error
            }
            try await start(runnerID: runnerID)
        }.value
    }

    /// Returns whether a requested exit is still outstanding.
    @discardableResult
    private func startAfterLateExit(_ runnerID: UUID) -> Bool {
        guard let runtime = runners[runnerID], let handle = runtime.handle,
              runtime.terminationRequested == handle.generation else { return false }
        runners[runnerID]?.startAfterExit = true
        return true
    }

    public func cancelPendingStart(runnerID: UUID, expectedGeneration: UUID) throws {
        guard let runtime = runners[runnerID], runtime.generation == expectedGeneration,
              Self.isPendingStart(runtime.phase) else {
            throw RunnerSupervisionError.operationInProgress
        }
        cancelScheduledRestart(runnerID: runnerID)
        wantedChanged(runnerID, false)
    }

    public func updateRecoveryPolicy(_ settings: RunnerRuntimePolicy, maximumConcurrentRunners: Int? = nil) async {
        guard !Task.isCancelled else { return }
        let settings = settings.validated()
        recoveryPolicy = settings
        if let maximumConcurrentRunners { admission.setLimit(maximumConcurrentRunners) }
        for (id, runtime) in runners where runtime.phase == .waitingToRestart
            || ([.waitingForPower, .waitingForCapacity].contains(runtime.phase) && runtime.automaticPendingStart) {
            if !allowsRecovery {
                cancelScheduledRestart(runnerID: id)
            }
        }
        await powerStateChanged()
    }

    private func releaseCapacity(_ ticket: RunnerAdmissionTicket) {
        admission.release(ticket)
        scheduleCapacityReview()
    }

    private func scheduleCapacityReview() {
        guard !isQuitting, admission.hasCapacity, admission.nextWaiting != nil else { return }
        Task { [weak self] in _ = await self?.fillCapacity() }
    }

    @discardableResult
    private func fillCapacity() -> [Task<Void, Never>] {
        var pendingLaunches: [Task<Void, Never>] = []
        while !isQuitting, admission.hasCapacity, let ticket = admission.nextWaiting {
            guard let runtime = runners[ticket.runnerID], runtime.phase == .waitingForCapacity,
                  runtime.generation == ticket.generation else {
                admission.cancel(ticket)
                continue
            }
            guard !reservedPaths.contains(runtime.configuration.rootDirectory.standardizedFileURL.path) else { break }
            if deferForPower(runnerID: ticket.runnerID, automatic: runtime.automaticPendingStart) {
                admission.cancel(ticket)
                continue
            }
            guard admission.request(ticket) == .admitted else { break }
            markStarting(ticket.runnerID)
            let configuration = runtime.configuration
            let automatic = runtime.automaticPendingStart
            pendingLaunches.append(Task { [weak self] in
                try? await self?.launch(configuration, ticket: ticket, automatic: automatic)
            })
        }
        return pendingLaunches
    }

    private var allowsRecovery: Bool {
        switch recoveryPolicy?.restartPolicy {
        case .always, .onNonZeroExit: true
        case .manual, nil: false
        }
    }

    private func deferForPower(runnerID: UUID, automatic: Bool) -> Bool {
        guard recoveryPolicy?.batterySaverEnabled == true, lowPowerMode() else { return false }
        runners[runnerID]?.automaticPendingStart = automatic
        runners[runnerID]?.phase = .waitingForPower
        return true
    }

    public func powerStateChanged() async {
        guard !Task.isCancelled, !isQuitting else { return }
        // A released start belongs to the supervisor. Replacing a preferences
        // observer task must not revoke an already accepted start.
        enqueuePowerDeferredStarts()
        for launch in fillCapacity() { await launch.value }
    }

    private func enqueuePowerDeferredStarts() {
        guard recoveryPolicy?.batterySaverEnabled != true || !lowPowerMode() else { return }
        let pending = runners.filter { $0.value.phase == .waitingForPower }
            .sorted { $0.value.startOrder < $1.value.startOrder }
        for (id, runtime) in pending {
            guard let generation = runtime.generation,
                  !reservedPaths.contains(runtime.configuration.rootDirectory.standardizedFileURL.path) else { continue }
            admission.enqueue(.init(runnerID: id, generation: generation))
            runners[id]?.phase = .waitingForCapacity
        }
    }

    public func reserveRemoval(runnerID: UUID) -> Bool {
        guard runners[runnerID]?.handle == nil, runners[runnerID]?.phase != .starting else { return false }
        guard removedOrReserved.insert(runnerID).inserted else { return false }
        cancelScheduledRestart(runnerID: runnerID)
        return true
    }

    public func finishRemoval(runnerID: UUID, removed: Bool) async {
        if removed {
            runners.removeValue(forKey: runnerID)
            wantedChanged(runnerID, false)
            await processes.discardConsoleLogs(for: runnerID)
        } else {
            removedOrReserved.remove(runnerID)
        }
    }

    public func reserveIdleDirectories(roots: [URL]) -> Set<String> {
        let activePaths = Set(runners.values.compactMap { runtime -> String? in
            guard runtime.handle != nil || runtime.phase == .starting else { return nil }
            return runtime.configuration.rootDirectory.standardizedFileURL.path
        })
        let available = Set(roots.map { $0.standardizedFileURL.path }).subtracting(activePaths).subtracting(reservedPaths)
        reservedPaths.formUnion(available)
        return available
    }

    public func releaseDirectories(paths: Set<String>) async {
        reservedPaths.subtract(paths)
        scheduleCapacityReview()
        await powerStateChanged()
    }

    /// Freeze new starts and preflight every current child before requesting
    /// termination. Each individual stop revalidates its activity after awaits.
    public func shutdownForQuit() async throws {
        try Task.checkCancellation()
        guard !isQuitting else { throw RunnerSupervisionError.operationInProgress }
        let active = runners.filter { $0.value.handle != nil || $0.value.phase == .starting }
        isQuitting = true
        do {
            for (id, runtime) in active {
                guard runtime.phase != .starting, runtime.phase != .stopping,
                      stopChecks[id] != runtime.handle else {
                    throw RunnerSupervisionError.operationInProgress
                }
                _ = try await confirmIdle(runnerID: id, runtime: runtime)
            }
            for id in active.keys {
                try Task.checkCancellation()
                // The user already asked a draining runner to stop, so an aborted quit leaves it stopped.
                if ![.draining, .drainTimedOut].contains(runners[id]?.phase) { stoppedForQuit.insert(id) }
                try await stop(runnerID: id, force: false)
            }
            for (id, runtime) in runners where Self.isPendingStart(runtime.phase) {
                stoppedForQuit.insert(id)
                cancelScheduledRestart(runnerID: id)
            }
        } catch {
            isQuitting = false
            throw error
        }
    }

    /// Call after every aborted quit. Starts the runners that this quit has stopped and
    /// returns the names of those that could not be started.
    @discardableResult
    public func resumeAfterAbortedQuit() async -> [String] {
        isQuitting = false
        scheduleCapacityReview()
        await powerStateChanged()
        let stopped = stoppedForQuit
        stoppedForQuit = []
        var failed: [String] = []
        for id in stopped {
            guard let name = runners[id]?.configuration.name else { continue }
            do { try await startAfterAbortedQuit(runnerID: id) }
            catch { failed.append(name) }
        }
        return failed.sorted()
    }

    public func startAfterAbortedQuit(runnerID: UUID) async throws {
        // A process that is still ending starts again after its exit. One that was never signalled needs nothing.
        guard !startAfterLateExit(runnerID), runners[runnerID]?.handle == nil else { return }
        try await start(runnerID: runnerID)
    }

    private func stop(runnerID: UUID, force: Bool) async throws {
        guard let runtime = runners[runnerID] else { return }
        guard runtime.configuration.mode == .direct else { throw RunnerSupervisionError.notManaged }
        runners[runnerID]?.startAfterExit = false
        if runtime.phase == .starting, let generation = runtime.generation {
            runners[runnerID]?.cancelStart = true
            do { try await waitForStart(generation) }
            catch is CancellationError { return }
            return
        }
        guard let handle = runtime.handle else {
            cancelScheduledRestart(runnerID: runnerID)
            return
        }
        guard runtime.phase != .stopping, stopChecks[runnerID] != handle else {
            throw RunnerSupervisionError.operationInProgress
        }
        stopChecks[runnerID] = handle
        defer {
            if stopChecks[runnerID] == handle { stopChecks.removeValue(forKey: runnerID) }
        }
        if !force {
            guard try await confirmIdle(runnerID: runnerID, runtime: runtime) else { return }
            guard runtime.phase != .draining || runners[runnerID]?.phase == .draining else {
                throw RunnerSupervisionError.operationInProgress
            }
        }
        runners[runnerID]?.phase = .stopping
        runners[runnerID]?.terminationRequested = handle.generation
        drainTimers.removeValue(forKey: runnerID)?.cancel()
        do {
            let exit = try await processes.stop(handle, force: force)
            processExited(exit)
        } catch {
            if runners[runnerID]?.handle == handle, runners[runnerID]?.phase == .stopping {
                runners[runnerID]?.phase = runtime.phase == .draining ? .drainTimedOut : runtime.phase
            }
            throw error
        }
    }

    private static func requireIdle(_ runtime: Runtime, at now: ContinuousClock.Instant) throws {
        guard runtime.activity != .busy else { throw RunnerSupervisionError.runnerBusy }
        guard runtime.hasFreshIdleObservation(at: now) else { throw RunnerSupervisionError.activityUnknown }
    }

    private func confirmIdle(runnerID: UUID, runtime: Runtime) async throws -> Bool {
        guard let handle = runtime.handle else { return false }
        guard let activitySample else {
            try Self.requireIdle(runtime, at: .now)
            return true
        }
        let sampledAt = ContinuousClock.now
        let sample = try await activitySample(runtime.configuration.rootDirectory)
        let activity = await processes.activity(for: handle, listenerPID: sample.listenerPID, workerPID: sample.workerPID)
        try Task.checkCancellation()
        guard var current = runners[runnerID], current.handle == handle else { return false }
        if current.activityObservedAt.map({ $0 <= sampledAt }) ?? true {
            current.activity = activity
            current.activityObservedAt = sampledAt
            runners[runnerID] = current
        }
        guard activity != .busy else { throw RunnerSupervisionError.runnerBusy }
        guard activity == .idle else { throw RunnerSupervisionError.activityUnknown }
        try Self.requireIdle(current, at: .now)
        return true
    }

    func processExited(_ exit: RunnerProcessExit) {
        let id = exit.handle.runnerID
        guard let runtime = runners[id], runtime.handle == exit.handle, runtime.generation == exit.handle.generation else { return }
        let stopRequested = runtime.phase == .stopping || runtime.terminationRequested == exit.handle.generation
        runners[id]?.lastExitStatus = exit.status
        // run.sh also ends with status 0 after its listener crashed, so an exit that nobody asked for is a failure.
        runners[id]?.phase = stopRequested ? .stopped : .faulted
        runners[id]?.terminationRequested = nil
        runners[id]?.startAfterExit = false
        runners[id]?.handle = nil
        runners[id]?.activity = .unknown
        runners[id]?.activityObservedAt = nil
        runners[id]?.deadline = nil
        runners[id]?.recoveryStartedAt = nil
        drainTimers.removeValue(forKey: id)?.cancel()
        monitors.removeValue(forKey: id)?.cancel()
        releaseCapacity(.init(runnerID: id, generation: exit.handle.generation))
        let intendedStop = stopRequested || stopChecks[id] == exit.handle || [.stopping, .draining, .drainTimedOut].contains(runtime.phase)
        let uptime = runtime.recoveryStartedAt?.duration(to: .now) ?? .zero
        considerRecovery(runnerID: id, generation: exit.handle.generation, status: exit.status, uptime: uptime, intentional: intendedStop)
        guard runtime.startAfterExit else { return }
        if isQuitting { stoppedForQuit.insert(id) }
        else { Task { try? await start(runnerID: id) } }
    }

    private func considerRecovery(runnerID: UUID, generation: UUID, status: Int32?, uptime: Duration, intentional: Bool) {
        guard let recoveryPolicy, var runtime = runners[runnerID] else { return }
        let decision = runtime.recoveryHistory.record(settings: recoveryPolicy, uptime: uptime, intentional: intentional)
        let shouldNotifyCrash = !intentional && runtime.recoveryHistory.markFirstCrash()
        runners[runnerID] = runtime
        switch decision {
        case .stop:
            if !intentional { wantedChanged(runnerID, false) }
        case .quarantine:
            runners[runnerID]?.phase = .quarantined
            wantedChanged(runnerID, false)
        case .retry(let delay): scheduleRestart(runnerID: runnerID, generation: generation, delay: delay)
        }
        if decision == .quarantine {
            recoverySource.continuation.yield(.init(runnerID: runnerID, runnerName: runtime.configuration.name,
                generation: generation, kind: .quarantine, exitStatus: status, shouldNotify: true))
        } else if !intentional {
            recoverySource.continuation.yield(.init(runnerID: runnerID, runnerName: runtime.configuration.name,
                generation: generation, kind: .crash, exitStatus: status, shouldNotify: shouldNotifyCrash))
        }
    }

    private func scheduleRestart(runnerID: UUID, generation: UUID, delay: Duration) {
        runners[runnerID]?.phase = .waitingToRestart
        recoveryTimers[runnerID] = Task { [weak self, recoverySleep] in
            do {
                try await recoverySleep(delay)
                try Task.checkCancellation()
            } catch { return }
            await self?.resumeRecovery(runnerID: runnerID, generation: generation, delay: delay)
        }
    }

    private func resumeRecovery(runnerID: UUID, generation: UUID, delay: Duration) async {
        guard !Task.isCancelled, let runtime = runners[runnerID], runtime.generation == generation,
              runtime.phase == .waitingToRestart else { return }
        recoveryTimers.removeValue(forKey: runnerID)
        if isQuitting || reservedPaths.contains(runtime.configuration.rootDirectory.standardizedFileURL.path) {
            scheduleRestart(runnerID: runnerID, generation: generation, delay: delay)
            return
        }
        // A failed spawn is counted by start(), where its generation is still current.
        try? await start(runnerID: runnerID, automatic: true)
    }

    private static func isPendingStart(_ phase: RunnerRuntimePhase) -> Bool {
        [.waitingToRestart, .waitingForPower, .waitingForCapacity].contains(phase)
    }

    private func cancelScheduledRestart(runnerID: UUID) {
        recoveryTimers.removeValue(forKey: runnerID)?.cancel()
        if let runtime = runners[runnerID], Self.isPendingStart(runtime.phase) {
            if let generation = runtime.generation {
                admission.cancel(.init(runnerID: runnerID, generation: generation))
                scheduleCapacityReview()
            }
            runners[runnerID]?.phase = .stopped
            runners[runnerID]?.recoveryHistory = RunnerRestartHistory()
        }
    }

    func updateActivity(runnerID: UUID, generation: UUID, activity: RunnerActivity,
        observedAt: ContinuousClock.Instant = .now) async {
        let now = ContinuousClock.now
        guard let runtime = runners[runnerID], runtime.handle != nil, runtime.generation == generation,
              observedAt <= now else { return }
        if let previous = runtime.activityObservedAt, observedAt < previous { return }
        runners[runnerID]?.activity = activity
        runners[runnerID]?.activityObservedAt = observedAt
        if drainTimers[runnerID] != nil, let deadline = runtime.deadline,
           deadline <= origin.duration(to: now) {
            expireDrain(runnerID: runnerID, deadline: deadline)
        }
        if runners[runnerID]?.phase == .draining, runners[runnerID]?.hasFreshIdleObservation(at: now) == true {
            // stop restores an appropriate phase if the process rejects termination.
            try? await stop(runnerID: runnerID, force: false)
        }
    }

    /// Stops the runner as soon as it is idle. Without a timeout it waits until then or until the drain is cancelled.
    public func requestDrain(runnerID: UUID, timeout: Duration? = nil) async throws {
        try await requestDrain(runnerID: runnerID, now: nil, timeout: timeout)
        if [.draining, .stopped].contains(runners[runnerID]?.phase) { wantedChanged(runnerID, false) }
    }

    public func cancelDrain(runnerID: UUID, expectedGeneration: UUID) throws {
        guard let runtime = runners[runnerID], runtime.generation == expectedGeneration,
              runtime.phase == .draining else {
            throw RunnerSupervisionError.operationInProgress
        }
        drainTimers.removeValue(forKey: runnerID)?.cancel()
        runners[runnerID]?.deadline = nil
        runners[runnerID]?.phase = .running
        wantedChanged(runnerID, true)
    }

    func requestDrain(runnerID: UUID, now: Duration?, timeout: Duration?) async throws {
        guard let runtime = runners[runnerID], runtime.configuration.mode == .direct else { throw RunnerSupervisionError.notManaged }
        guard runtime.phase != .starting, runtime.phase != .stopping, runtime.phase != .draining else {
            throw RunnerSupervisionError.operationInProgress
        }
        guard runtime.handle != nil else { return }
        if let timeout, timeout <= .zero { throw RunnerSupervisionError.invalidConfiguration }
        let deadline = timeout.map { (now ?? origin.duration(to: .now)) + $0 }
        runners[runnerID]?.deadline = deadline
        runners[runnerID]?.phase = .draining
        drainTimers.removeValue(forKey: runnerID)?.cancel()
        if deadline == nil, activitySample != nil {
            // The periodic check can miss a short gap between two jobs, so look more often here.
            drainTimers[runnerID] = Task { [weak self, drainPoll] in
                while !Task.isCancelled {
                    do { try await drainPoll() } catch { return }
                    guard await self?.stopDrainedRunner(runnerID) == false else { return }
                }
            }
        } else if now == nil, let deadline {
            let wakeUp = origin.advanced(by: deadline)
            drainTimers[runnerID] = Task { [weak self] in
                do { try await ContinuousClock().sleep(until: wakeUp) }
                catch { return }
                await self?.expireDrain(runnerID: runnerID, deadline: deadline)
            }
        }
        if runtime.hasFreshIdleObservation(at: .now) {
            do { try await stop(runnerID: runnerID, force: false) }
            catch RunnerSupervisionError.runnerBusy {}
            catch RunnerSupervisionError.activityUnknown {}
        }
    }

    /// Returns true when there is nothing left to wait for.
    private func stopDrainedRunner(_ runnerID: UUID) async -> Bool {
        guard runners[runnerID]?.phase == .draining else { return true }
        guard stopChecks[runnerID] == nil else { return false }
        try? await stop(runnerID: runnerID, force: false)
        return runners[runnerID]?.phase != .draining
    }

    func evaluateDrains(now: Duration) {
        for (id, runtime) in runners where runtime.phase == .draining {
            if let deadline = runtime.deadline, deadline <= now { expireDrain(runnerID: id, deadline: deadline) }
        }
    }

    private func expireDrain(runnerID: UUID, deadline: Duration) {
        guard runners[runnerID]?.phase == .draining, runners[runnerID]?.deadline == deadline else { return }
        runners[runnerID]?.phase = .drainTimedOut
        runners[runnerID]?.deadline = nil
        drainTimers.removeValue(forKey: runnerID)?.cancel()
    }

    private func waitForStart(_ generation: UUID) async throws {
        try await withCheckedThrowingContinuation { startingWaiters[generation, default: []].append($0) }
    }
    private func finishStart(_ generation: UUID, result: Result<Void, any Error>) {
        for continuation in startingWaiters.removeValue(forKey: generation) ?? [] { continuation.resume(with: result) }
    }


    public nonisolated func isUnloaded(label: String) async throws -> Bool {
        try await LaunchAgentServiceStateReader().isUnloaded(label: label)
    }

    public func status() -> LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .disabled
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    public func setEnabled(_ enabled: Bool) async throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try await SMAppService.mainApp.unregister()
        }
    }
}
