import CoreModels
import DesignSystem
import GitHubAPI
import SwiftData
import SwiftUI
import SyncKit

struct RunnerPoolLabelsSheet: View {
    private enum Outcome {
        case added, alreadyPresent, unverified, localSaveFailed
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.locale) private var locale
    @Environment(RunnerRemoteSyncMonitor.self) private var remoteSync: RunnerRemoteSyncMonitor?
    @Query(sort: \GitHubAccountEntity.connectedAt, order: .reverse) private var accounts: [GitHubAccountEntity]
    @Query(sort: \RunnerEntity.name) private var runners: [RunnerEntity]
    @State private var selected: Set<UUID> = []
    @State private var draft = ""
    @State private var outcomes: [UUID: Outcome] = [:]
    @State private var request: Task<Void, Never>?

    let pool: RunnerPoolEntity
    private let client = GitHubRunnerProvisioningClient()
    private let syncClient = GitHubRunnerSyncActor()

    private var members: [RunnerEntity] {
        runners.filter { $0.pool?.id == pool.id }
    }

    private var label: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "-")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add GitHub Label to Pool", bundle: .module).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Select the runners that should receive this label on GitHub.", bundle: .module)
                .foregroundStyle(OctoTheme.secondaryText)
            TextField(text: $draft) { Text("Label", bundle: .module) }
                .disabled(request != nil)
            HStack {
                Button { selected = Set(members.map(\.id)) } label: { Text("Select All", bundle: .module) }
                Button { selected.removeAll() } label: { Text("Deselect All", bundle: .module) }
            }
            .disabled(request != nil)
            List(members) { runner in
                Toggle(isOn: Binding(get: { selected.contains(runner.id) }, set: { checked in
                    if checked { selected.insert(runner.id) } else { selected.remove(runner.id) }
                })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(runner.name)
                        Text(runner.scopeUrlString).font(.caption).foregroundStyle(OctoTheme.secondaryText)
                        if let outcome = outcomes[runner.id] {
                            outcomeText(outcome).font(.caption)
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
            .listStyle(.bordered)
            .disabled(request != nil)
            HStack {
                if request != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button { dismiss() } label: { Text("Done", bundle: .module) }
                    .keyboardShortcut(.cancelAction)
                    .disabled(request != nil)
                Button {
                    request = Task {
                        defer { request = nil }
                        await addLabel(label)
                    }
                } label: {
                    Text("Add Label on GitHub", bundle: .module)
                }
                .buttonStyle(.borderedProminent)
                .disabled(request != nil || label.isEmpty || !members.contains(where: { selected.contains($0.id) }))
            }
        }
        .padding(22)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 420, idealHeight: 480)
        .interactiveDismissDisabled(request != nil)
        .onDisappear { request?.cancel() }
    }

    private func outcomeText(_ outcome: Outcome) -> Text {
        switch outcome {
        case .added: Text("GitHub confirmed the new label.", bundle: .module).foregroundStyle(OctoTheme.onlineGreen)
        case .alreadyPresent: Text("This label is already on GitHub.", bundle: .module).foregroundStyle(OctoTheme.secondaryText)
        case .localSaveFailed: Text("GitHub confirmed the label. The local update could not be saved.", bundle: .module).foregroundStyle(OctoTheme.warningOrange)
        case .unverified: Text("GitHub did not confirm the label. Refresh and retry.", bundle: .module).foregroundStyle(OctoTheme.warningOrange)
        }
    }

    private func addLabel(_ label: String) async {
        let ids = members.map(\.id).filter { selected.contains($0) }
        outcomes = Dictionary(uniqueKeysWithValues: ids.map { ($0, .unverified) })
        guard let remoteSync, let account = accounts.first(where: { $0.isActive }) else { return }
        let selection = RunnerSyncAccount(account)
        let poolID = pool.id
        guard await remoteSync.beginLabelUpdate() else { return }
        do {
            defer { remoteSync.endLabelUpdate() }
            let token = try await client.readToken(for: selection.credentialKey)
            for id in ids {
                guard !Task.isCancelled else { break }
                guard account.isActive, RunnerSyncAccount(account) == selection,
                      let runner = members.first(where: { $0.id == id }),
                      let configuration = LocalDotRunnerConfig(runner) else { continue }
                do {
                    guard case .found(let remote, _) = try await syncClient.lookupRunner(for: configuration, token: token),
                          let update = RunnerRemoteLabelUpdate(remote: remote, configuration: configuration,
                              runner: runner, account: account, selection: selection, draft: [label], addingInPool: poolID),
                          try update.isCurrent(in: context) else { continue }
                    let needsWrite = !update.customLabels.isEmpty
                    let names = needsWrite
                        ? try await client.addRunnerLabels(scopeURL: update.configuration.gitHubUrl,
                            runnerID: update.configuration.agentId, labels: update.customLabels, token: token)
                        : remote.labelNames
                    guard update.verifiesResult(names) else { continue }
                    do {
                        if try update.apply(names, in: context, recordedGitHubWrite: needsWrite) {
                            outcomes[id] = needsWrite ? .added : .alreadyPresent
                        } else {
                            outcomes[id] = .localSaveFailed
                        }
                    } catch is CancellationError {
                        break
                    } catch {
                        outcomes[id] = .localSaveFailed
                    }
                } catch is CancellationError {
                    break
                } catch {
                    continue
                }
            }
        } catch {
            return
        }
        await remoteSync.refresh(in: context)
    }
}
