import CoreModels
import Foundation
import SwiftData
import SyncKit

@MainActor
struct RunnerRemoteLabelUpdate: Identifiable {
    let id = UUID()
    let selection: RunnerSyncAccount
    let configuration: LocalDotRunnerConfig
    let customLabels: [String]
    let previousCustomLabels: [String]
    private let requestedLabels: [String]
    private let readOnlyLabels: [String]
    private let remoteLabels: [String]
    private let originalLabels: [String]
    private let runnerID: UUID
    private let poolID: UUID?
    private let accountLogin: String

    init?(snapshot: RunnerSyncSnapshot, runner: RunnerEntity, account: GitHubAccountEntity,
          draft: [String], addingInPool poolID: UUID? = nil) {
        let selection = RunnerSyncAccount(account)
        guard snapshot.account == selection,
              let configuration = LocalDotRunnerConfig(runner),
              snapshot.configurations[runner.id] == configuration,
              case .found(let remote, _) = snapshot.results[runner.id] else { return nil }
        self.init(remote: remote, configuration: configuration, runner: runner, account: account,
                  selection: selection, draft: draft, addingInPool: poolID)
    }

    init?(remote: GitHubRemoteRunnerDTO, configuration: LocalDotRunnerConfig, runner: RunnerEntity,
          account: GitHubAccountEntity, selection: RunnerSyncAccount, draft: [String], addingInPool poolID: UUID?) {
        guard account.isActive, RunnerSyncAccount(account) == selection,
              LocalDotRunnerConfig(runner) == configuration, poolID == nil || runner.pool?.id == poolID,
              remote.id == configuration.agentId, remote.name == configuration.agentName,
              remote.labels.allSatisfy({ $0.type == "read-only" || $0.type == "custom" }) else { return nil }
        self.selection = selection
        self.configuration = configuration
        readOnlyLabels = remote.labels.filter { $0.type == "read-only" }.map(\.name)
        let existing = Self.names(poolID == nil ? readOnlyLabels : remote.labelNames)
        requestedLabels = draft
        customLabels = draft.filter { !existing.contains($0.lowercased()) }
        previousCustomLabels = remote.labels.filter { $0.type == "custom" }.map(\.name)
        remoteLabels = remote.labelNames
        originalLabels = runner.labels
        runnerID = runner.id
        self.poolID = poolID
        accountLogin = account.login
    }

    func matchesReviewedRemote(_ runner: GitHubRemoteRunnerDTO) -> Bool {
        runner.id == configuration.agentId && runner.name == configuration.agentName
            && Self.names(runner.labelNames) == Self.names(remoteLabels)
            && Self.names(runner.labels.filter { $0.type == "read-only" }.map(\.name)) == Self.names(readOnlyLabels)
    }

    func verifiesResult(_ names: [String]) -> Bool {
        let confirmed = Self.names(names)
        if poolID != nil { return Self.names(requestedLabels).isSubset(of: confirmed) }
        return confirmed == Self.names(readOnlyLabels + customLabels)
    }

    func isCurrent(in context: ModelContext) throws -> Bool {
        try currentRunner(in: context) != nil
    }

    func apply(_ names: [String], in context: ModelContext, recordedGitHubWrite: Bool = true) throws -> Bool {
        try Task.checkCancellation()
        guard verifiesResult(names), let runner = try currentRunner(in: context) else { return false }
        do {
            try context.transaction {
                runner.labels = names
                guard recordedGitHubWrite else { return }
                context.insert(AuditLogEntity(category: .configuration, title: "Runner Labels Updated on GitHub",
                    summary: "Updated custom GitHub labels for \(runner.name)", actorAccountLogin: accountLogin,
                    targetRunnerName: runner.name, previousValue: remoteLabels.joined(separator: ", "),
                    newValue: names.joined(separator: ", ")))
            }
        } catch {
            context.rollback()
            throw error
        }
        return true
    }

    private func currentRunner(in context: ModelContext) throws -> RunnerEntity? {
        try Task.checkCancellation()
        let active = FetchDescriptor<GitHubAccountEntity>(predicate: #Predicate { $0.isActive })
        guard try context.fetch(active).first.map(RunnerSyncAccount.init) == selection else { return nil }
        let id = runnerID
        let descriptor = FetchDescriptor<RunnerEntity>(predicate: #Predicate { $0.id == id })
        guard let runner = try context.fetch(descriptor).first, LocalDotRunnerConfig(runner) == configuration,
              runner.labels == originalLabels, poolID == nil || runner.pool?.id == poolID else { return nil }
        return runner
    }

    private static func names(_ labels: [String]) -> Set<String> {
        Set(labels.map { $0.lowercased() })
    }
}
