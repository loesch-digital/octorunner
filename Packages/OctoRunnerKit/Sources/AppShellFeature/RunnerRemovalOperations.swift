import CoreModels
import Foundation
import GitHubAPI
import RunnerEngine
import SwiftData
import SyncKit

@MainActor
final class RunnerRemovalOperations {
    let name: String
    let scope: String
    let root: URL?
    let workPath: String
    let serviceAvailable: Bool
    let githubAvailable: Bool

    private let id: UUID
    private let originalRootPath: String?
    private let registration: LocalDotRunnerConfig?
    private let mode: RunnerExecutionMode?
    private let account: RunnerSyncAccount?
    private let context: ModelContext
    private let supervisor: RunnerSupervisorActor
    private let launchAgents: RunnerLaunchAgentInspector?
    private let client = GitHubRunnerProvisioningClient()
    private let remote = GitHubRunnerSyncActor()
    private let sampler = RunnerProcessSampler()
    private let storage = RunnerRemovalStorage()
    private var installation: RunnerRemovalStorage.Installation?
    private var hasDirectReservation = false
    private(set) var verifiedPaths: RunnerRemovalStorage.Paths?

    init(runner: RunnerEntity, account: GitHubAccountEntity?, context: ModelContext, supervisor: RunnerSupervisorActor,
         launchAgents: RunnerLaunchAgentInspector?) {
        id = runner.id
        name = runner.name
        scope = runner.scopeUrlString
        registration = LocalDotRunnerConfig(runner)
        mode = runner.executionMode
        root = runner.rootDirectoryPath.flatMap { $0.hasPrefix("/") ? URL(filePath: $0, directoryHint: .isDirectory) : nil }
        originalRootPath = runner.rootDirectoryPath
        workPath = runner.workDirectoryPath
        self.account = account.map(RunnerSyncAccount.init)
        githubAvailable = account != nil && registration != nil
        serviceAvailable = !runner.isImportedLocal && registration != nil && root != nil
            && (mode == .direct || launchAgents != nil)
        self.context = context
        self.supervisor = supervisor
        self.launchAgents = launchAgents
    }

    func inspectStorage() async -> RunnerRemovalStorage.Paths? {
        guard mode != .external, let root, let registration,
              let reviewedInstallation = try? await storage.inspectInstallation(root: root, registration: registration) else {
            return nil
        }
        installation = reviewedInstallation
        guard let verified = try? await storage.inspect(installation: reviewedInstallation),
              LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: verified.work)
                == LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: URL(filePath: workPath)) else { return nil }
        verifiedPaths = verified
        return verified
    }

    func activity() async throws -> RunnerRemovalActivity {
        try await activity(using: try? await remoteLookup())
    }

    func reviewServiceStop() async throws -> RunnerRemovalActivity? {
        guard serviceAvailable else { throw RunnerSupervisionError.notManaged }
        if mode == .direct {
            guard await supervisor.snapshot(runnerID: id)?.pid != nil else {
                try await requireNoLeftoverProcess()
                return nil
            }
        } else {
            guard let launchAgents, let target = launchAgentTarget else { throw RunnerSupervisionError.notManaged }
            switch try await launchAgents.runtime(target) {
            case .unloaded: return nil
            case .unverified: throw RunnerSupervisionError.notManaged
            case .loaded, .running: break
            }
        }
        guard let root, let registration else { throw RunnerSupervisionError.notManaged }
        installation = try await storage.inspectInstallation(root: root, registration: registration)
        let reviewed = try await activity()
        guard reviewed != .unknown else { throw RunnerSupervisionError.activityUnknown }
        try reviewed.verifyReview(reviewed)
        return reviewed
    }

    func stopReviewedService(_ reviewed: RunnerRemovalActivity) async throws {
        if mode == .direct {
            try await stopDirectService(reviewed: reviewed, untilNextLaunch: true)
        } else {
            guard let launchAgents, let target = launchAgentTarget else { throw RunnerSupervisionError.notManaged }
            try await launchAgents.stopDefinition(target) {
                try await self.verifyInstallation()
                guard try await self.requireReviewedActivity(reviewed) != .unknown else {
                    throw RunnerSupervisionError.activityUnknown
                }
            }
        }
    }

    func startAfterAbortedQuit() async throws {
        if mode == .direct {
            try await supervisor.startAfterAbortedQuit(runnerID: id)
        } else {
            guard let launchAgents, let target = launchAgentTarget else { throw RunnerSupervisionError.notManaged }
            guard try await launchAgents.runtime(target) == .unloaded else { return }
            try await launchAgents.loadDefinition(target)
        }
    }

    /// A listener of an earlier app session has no handle in the supervisor, so stopping reports success for it.
    private func requireNoLeftoverProcess() async throws {
        guard let root else { return }
        let configuration = ManagedRunnerConfiguration(runnerID: id, name: name, rootDirectory: root, mode: .direct)
        guard try await supervisor.leftoverActivity(of: configuration) == nil else {
            throw RunnerSupervisionError.alreadyRunning
        }
    }

    private func activity(using lookup: RunnerLookupResult?) async throws -> RunnerRemovalActivity {
        let identity = root.map(LocalRunnerDiscoveryActor.normalizedDirectoryPath(for:))
        let presence = try? await sampler.sample()
        let local = identity.flatMap { presence?[$0] }
        let runner = try currentRunner()
        let jobs = observedJobs(for: runner)
        let worker = local?.workerPID.flatMap { pid in
            RunnerLaunchAgentInspector.processStartTime(pid: pid).map { RunnerRemovalWorker(pid: pid, startedAt: $0) }
        }
        if local?.isWorkerActive == true || !jobs.isEmpty {
            return .busy(jobs, worker: worker)
        }
        if case .found(let github, _) = lookup {
            return github.busy ? .busy([]) : (presence == nil && root != nil ? .unknown : .idle)
        }
        if runner.status == .busy { return .busy([]) }
        // The process table shows a job on this Mac without GitHub, so an unreachable GitHub does not block a stop.
        return presence != nil && root != nil ? .idle : .unknown
    }

    func validate(_ actions: Set<RunnerRemovalAction>) async throws {
        _ = try currentRunner()
        if actions.contains(.service) { try await verifyInstallation() }
        else { try await reserveDirectRemoval() }
        if actions.contains(.github) {
            guard let account else { throw RunnerRemovalError.githubAccountChanged }
            _ = try await client.readToken(for: account.credentialKey)
            try verifyAccount()
        }
        if actions.contains(.files) {
            guard let path = verifiedPaths?.root else { throw RunnerSupervisionError.notManaged }
            if !actions.contains(.service) { try await requireStoppedAndUninstalled(root: path) }
        }
    }

    func perform(_ action: RunnerRemovalAction, reviewed: RunnerRemovalActivity) async throws {
        switch action {
        case .service:
            try await stopService(reviewed: reviewed)
        case .github:
            try await removeGitHubRegistration(reviewed: reviewed)
        case .files:
            try await trashFiles()
        }
    }

    func removeEntry() async throws {
        try await reserveDirectRemoval()
        try Task.checkCancellation()
        let runner = try currentRunner()
        try context.transaction {
            context.delete(runner)
            context.insert(RunnerRemovalAudit.removedEntry(name: name, id: id, actorLogin: try activeAccount()?.login))
        }
        if let root, let registration { LocalRunnerImportStore.rememberRemoval(root: root, configuration: registration) }
        if hasDirectReservation {
            hasDirectReservation = false
            await supervisor.finishRemoval(runnerID: id, removed: true)
        }
    }

    func releaseReservation() async {
        guard hasDirectReservation else { return }
        hasDirectReservation = false
        await supervisor.finishRemoval(runnerID: id, removed: false)
    }

    private func reserveDirectRemoval() async throws {
        guard mode == .direct, !hasDirectReservation else { return }
        guard await supervisor.reserveRemoval(runnerID: id) else {
            throw RunnerRemovalError.directServiceRunning
        }
        hasDirectReservation = true
    }

    private func verifyInstallation() async throws {
        guard let installation else { throw RunnerSupervisionError.notManaged }
        try await storage.revalidateInstallation(installation)
        _ = try currentRunner()
    }

    private func stopService(reviewed: RunnerRemovalActivity) async throws {
        guard serviceAvailable else { throw RunnerSupervisionError.notManaged }
        if mode == .direct {
            try await stopDirectService(reviewed: reviewed)
            try await reserveDirectRemoval()
        } else {
            guard let launchAgents, let target = launchAgentTarget else { throw RunnerSupervisionError.notManaged }
            try await launchAgents.uninstallDefinition(target) {
                guard try await self.requireReviewedActivity(reviewed) != .unknown else {
                    throw RunnerRemovalError.jobIdentityUnavailable
                }
                try await self.verifyInstallation()
            }
        }
    }

    private var launchAgentTarget: RunnerLaunchAgentTarget? {
        root.map { .init(name: name, rootDirectory: $0, label: RunnerServiceLabel.forRunner(named: name)) }
    }

    private func stopDirectService(reviewed: RunnerRemovalActivity, untilNextLaunch: Bool = false) async throws {
        let runtime = await supervisor.snapshot(runnerID: id)
        try await verifyInstallation()
        let currentActivity = try await requireReviewedActivity(reviewed)
        do {
            if case .busy(_, .some) = currentActivity, runtime?.pid != nil {
                guard let generation = runtime?.generation else { throw RunnerSupervisionError.operationInProgress }
                try await supervisor.forceStop(runnerID: id, expectedGeneration: generation, untilNextLaunch: untilNextLaunch)
            } else {
                try await supervisor.stop(runnerID: id, untilNextLaunch: untilNextLaunch)
                try await requireNoLeftoverProcess()
            }
        } catch RunnerSupervisionError.runnerBusy {
            let fresh = try await activity()
            if fresh != reviewed { throw RunnerRemovalNeedsReview(activity: fresh) }
            throw RunnerRemovalError.jobIdentityUnavailable
        }
    }

    private func trashFiles() async throws {
        guard let paths = verifiedPaths else { throw RunnerSupervisionError.notManaged }
        let reserved = await supervisor.reserveIdleDirectories(roots: [paths.root])
        guard !reserved.isEmpty else { throw RunnerSupervisionError.operationInProgress }
        do {
            try await requireStoppedAndUninstalled(root: paths.root)
            _ = try currentRunner()
            try await storage.moveToTrash(paths)
        } catch {
            await supervisor.releaseDirectories(paths: reserved)
            throw error
        }
        await supervisor.releaseDirectories(paths: reserved)
    }

    private func requireStoppedAndUninstalled(root: URL) async throws {
        let label = RunnerServiceLabel.forRunner(named: name)
        guard let launchAgents, try await LaunchAgentServiceStateReader().isUnloaded(label: label) else {
            throw RunnerRemovalError.serviceStillInstalled
        }
        let target = RunnerLaunchAgentTarget(name: name, rootDirectory: root, label: label)
        guard try await launchAgents.inspect(target).definition == .missing else {
            throw RunnerRemovalError.serviceStillInstalled
        }
        let presence = try await sampler.sample()[LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: root)]
        guard presence?.listenerPID == nil, presence?.workerPID == nil else {
            throw RunnerRemovalError.serviceStillInstalled
        }
    }

    private func removeGitHubRegistration(reviewed: RunnerRemovalActivity) async throws {
        guard let registration, let account else { throw RunnerRemovalError.githubAccountChanged }
        let token = try await client.readToken(for: account.credentialKey)
        try verifyAccount()
        let lookup = try await remote.lookupRunner(for: registration, token: token)
        switch lookup {
        case .found(let runner, _):
            guard runner.name == registration.agentName else { throw RunnerRemovalError.targetChanged }
        case .notFound:
            let inventory = try await remote.inventory(for: registration.gitHubUrl, token: token)
            try verifyAccount()
            guard case .available(let runners, let singlePage, _) = inventory, singlePage,
                  !runners.contains(where: { $0.id == registration.agentId }) else {
                throw RunnerRemovalError.githubStatusUnavailable
            }
            return
        default:
            throw RunnerRemovalError.githubStatusUnavailable
        }
        try await client.removeRunnerRegistration(scopeURL: registration.gitHubUrl, runnerID: registration.agentId, token: token) {
            let fresh = try await self.activity(using: lookup)
            try fresh.verifyReview(reviewed)
            guard fresh != .unknown else { throw RunnerRemovalError.jobIdentityUnavailable }
            try await self.verifyAccount()
        }
    }

    private func remoteLookup() async throws -> RunnerLookupResult? {
        guard let registration, let account else { return nil }
        let token = try await client.readToken(for: account.credentialKey)
        try verifyAccount()
        let result = try await remote.lookupRunner(for: registration, token: token)
        try verifyAccount()
        if case .found(let runner, _) = result, runner.name != registration.agentName {
            throw RunnerRemovalError.targetChanged
        }
        return result
    }

    private func requireReviewedActivity(_ reviewed: RunnerRemovalActivity) async throws -> RunnerRemovalActivity {
        let fresh = try await activity()
        try fresh.verifyReview(reviewed)
        return fresh
    }

    private func currentRunner() throws -> RunnerEntity {
        let runnerID = id
        let fetch = FetchDescriptor<RunnerEntity>(predicate: #Predicate { $0.id == runnerID })
        guard let runner = try context.fetch(fetch).first, runner.name == name, runner.scopeUrlString == scope,
              LocalDotRunnerConfig(runner) == registration, runner.executionMode == mode,
              runner.workDirectoryPath == workPath,
              runner.rootDirectoryPath == originalRootPath else {
            throw RunnerRemovalError.targetChanged
        }
        return runner
    }

    private func activeAccount() throws -> GitHubAccountEntity? {
        let query = FetchDescriptor<GitHubAccountEntity>(predicate: #Predicate { $0.isActive })
        return try context.fetch(query).first
    }

    private func verifyAccount() throws {
        guard let account, try activeAccount().map(RunnerSyncAccount.init) == account else {
            throw RunnerRemovalError.githubAccountChanged
        }
        _ = try currentRunner()
    }

    private func observedJobs(for runner: RunnerEntity) -> [RunnerRemovalJob] {
        guard let account, let active = try? activeAccount(), RunnerSyncAccount(active) == account,
              let remoteID = registration?.agentId else { return [] }
        let userID = active.githubUserId
        let fetch = FetchDescriptor<JobRunEntity>(predicate: #Predicate {
            $0.accountGitHubUserID == userID && $0.statusRaw == "in_progress" && $0.githubRunnerIDSnapshot == remoteID
        })
        let now = Date.now
        var jobs: [String: RunnerRemovalJob] = [:]
        for entity in (try? context.fetch(fetch)) ?? [] {
            let entry = WorkflowHistoryEntry(entity)
            guard entry.recordKind == "job", entry.matchesRunner(runner), entry.isFresh(at: now),
                  let jobID = entry.githubJobID, let jobName = entry.jobName else { continue }
            let key = "\(entry.repository.lowercased())#\(jobID)"
            jobs[key] = .init(id: key, repository: entry.repository, workflow: entry.workflowName, name: jobName)
        }
        return jobs.values.sorted { $0.id < $1.id }
    }
}

enum RunnerRemovalError: Error {
    case targetChanged, githubAccountChanged, githubStatusUnavailable, serviceStillInstalled
    case jobIdentityUnavailable, directServiceRunning
}
