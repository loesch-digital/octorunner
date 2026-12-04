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
        serviceAvailable = !runner.isImportedLocal && (mode == .direct || (root != nil && launchAgents != nil))
        self.context = context
        self.supervisor = supervisor
        self.launchAgents = launchAgents
    }

    func inspectStorage() async -> RunnerRemovalStorage.Paths? {
        guard mode != .external, let root, let registration,
              let verified = try? await storage.inspect(root: root, registration: registration),
              LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: verified.work)
                == LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: URL(filePath: workPath)) else { return nil }
        verifiedPaths = verified
        return verified
    }

    func activity() async throws -> RunnerRemovalActivity {
        _ = try currentRunner()
        let identity = root.map(LocalRunnerDiscoveryActor.normalizedDirectoryPath(for:))
        let lookup = try? await remoteLookup()
        let presence = try? await sampler.sample()
        let local = identity.flatMap { presence?[$0] }
        let runner = try currentRunner()
        let jobs = observedJobs(for: runner)
        if local?.isWorkerActive == true {
            return .busy(jobs)
        }
        if case .found(let github, _) = lookup {
            return github.busy ? .busy(jobs) : (presence == nil && root != nil ? .unknown : .idle)
        }
        if !jobs.isEmpty || runner.status == .busy {
            return .busy(jobs)
        }
        if presence != nil, root != nil, local?.listenerPID == nil, lookup == .notFound || !githubAvailable {
            return .idle
        }
        return .unknown
    }

    func validate(_ actions: Set<RunnerRemovalAction>) async throws {
        _ = try currentRunner()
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
        let direct = mode == .direct
        if direct {
            guard await supervisor.reserveRemoval(runnerID: id) else { throw RunnerSupervisionError.operationInProgress }
        }
        do {
            try Task.checkCancellation()
            let runner = try currentRunner()
            try context.transaction {
                context.delete(runner)
                context.insert(AuditLogEntity(category: .runnerLifecycle, severity: .warning,
                    title: "Runner Removed from Pool", summary: "Removed runner \(name) (\(id.uuidString)) from local pool",
                    actorAccountLogin: try activeAccount()?.login, targetRunnerName: name))
            }
        } catch {
            if direct { await supervisor.finishRemoval(runnerID: id, removed: false) }
            throw error
        }
        if direct { await supervisor.finishRemoval(runnerID: id, removed: true) }
    }

    private func stopService(reviewed: RunnerRemovalActivity) async throws {
        guard serviceAvailable else { throw RunnerSupervisionError.notManaged }
        let currentActivity = try await requireReviewedActivity(reviewed)
        if mode == .direct {
            do {
                if currentActivity.requiresConfirmation || reviewed == .unknown {
                    try await supervisor.forceStop(runnerID: id)
                } else {
                    try await supervisor.stop(runnerID: id)
                }
            } catch RunnerSupervisionError.runnerBusy {
                let runner = try currentRunner()
                throw RunnerRemovalNeedsReview(activity: .busy(observedJobs(for: runner)))
            } catch RunnerSupervisionError.activityUnknown {
                throw RunnerRemovalNeedsReview(activity: .unknown)
            }
        } else {
            guard let root, let launchAgents else { throw RunnerSupervisionError.notManaged }
            try await launchAgents.uninstallDefinition(
                .init(name: name, rootDirectory: root, label: RunnerServiceLabel.forRunner(named: name))
            ) { _ = try await self.requireReviewedActivity(reviewed) }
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
        switch try await remote.lookupRunner(for: registration, token: token) {
        case .found(let runner, _):
            guard runner.name == registration.agentName else { throw RunnerRemovalError.targetChanged }
            if runner.busy {
                let current = try currentRunner()
                let fresh = RunnerRemovalActivity.busy(observedJobs(for: current))
                if fresh != reviewed { throw RunnerRemovalNeedsReview(activity: fresh) }
            }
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
        if fresh.requiresConfirmation, fresh != reviewed {
            throw RunnerRemovalNeedsReview(activity: fresh)
        }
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
}
