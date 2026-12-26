import CoreModels
import DesignSystem
import RunnerEngine
import SwiftData
import SwiftUI

struct RunnerPoolsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \RunnerPoolEntity.name) private var pools: [RunnerPoolEntity]
    @Query(sort: \RunnerEntity.name) private var runners: [RunnerEntity]
    @State private var selection: UUID?
    @State private var name = ""
    @Environment(RunnerRemoteSyncMonitor.self) private var remoteSync: RunnerRemoteSyncMonitor?
    @Query(filter: #Predicate<GitHubAccountEntity> { $0.isActive }) private var accounts: [GitHubAccountEntity]
    @State private var showsWizard = false
    @State private var showsLabels = false
    @State private var confirmsDeletion = false
    @State private var saveFailed = false

    let supervisor: RunnerSupervisorActor

    init(supervisor: RunnerSupervisorActor, poolID: UUID? = nil) {
        self.supervisor = supervisor
        _selection = State(initialValue: poolID)
    }

    private var selectedPool: RunnerPoolEntity? {
        pools.first { $0.id == selection }
    }

    private var availableRunners: [RunnerEntity] {
        runners.filter { $0.pool == nil }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Runner Pools", bundle: .module).font(.title2.bold())
            Text("Organize runners from different repositories into local pools.", bundle: .module)
                .foregroundStyle(OctoTheme.secondaryText)
            HStack(alignment: .top, spacing: 16) {
                poolList
                Divider()
                if let pool = selectedPool {
                    poolEditor(pool)
                } else {
                    ContentUnavailableView {
                        Label { Text("Select a Runner Pool", bundle: .module) } icon: { Image(systemName: "square.stack") }
                    } description: {
                        Text("Create a pool or select one to manage its runners.", bundle: .module)
                    }
                }
            }
            Divider()
            HStack {
                if saveFailed {
                    Text("The pool change could not be saved.", bundle: .module)
                        .foregroundStyle(OctoTheme.errorRed)
                }
                Spacer()
                Button { dismiss() } label: { Text("Done", bundle: .module) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .background(OctoTheme.surfaceLowest)
        .frame(minWidth: 680, idealWidth: 760, minHeight: 470, idealHeight: 550)
        .onChange(of: selectedPool?.id, initial: true) { name = selectedPool?.name ?? "" }
        .sheet(isPresented: $showsWizard) {
            if let pool = selectedPool {
                AddRunnerWizardSheet(viewModel: wizardModel(), pool: pool)
            }
        }
        .sheet(isPresented: $showsLabels) {
            if let pool = selectedPool { RunnerPoolLabelsSheet(pool: pool) }
        }
        .confirmationDialog(Text("Delete Local Pool?", bundle: .module), isPresented: $confirmsDeletion, presenting: selectedPool) { pool in
            Button(role: .destructive) {
                if save({ context.delete(pool) }) { selection = nil }
            } label: { Text("Delete Pool", bundle: .module) }
        } message: { _ in
            Text("Its runners will move to No Pool and keep their GitHub registrations.", bundle: .module)
        }
    }

    private var poolList: some View {
        VStack(alignment: .leading, spacing: 8) {
            List(pools, selection: $selection) { pool in
                Text(pool.name)
                    .lineLimit(1)
                    .tag(pool.id)
            }
            .listStyle(.bordered)
            Button {
                let pool = RunnerPoolEntity(name: String(localized: "New Pool", bundle: .module, locale: locale))
                if save({ context.insert(pool) }) { selection = pool.id }
            } label: {
                Label { Text("New Pool", bundle: .module) } icon: { Image(systemName: "plus") }
            }
        }
        .frame(width: 180)
    }

    @Environment(\.locale) private var locale

    private func poolEditor(_ pool: RunnerPoolEntity) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField(text: $name) { Text("Pool Name", bundle: .module) }
                Button {
                    _ = save { pool.name = trimmedName }
                } label: { Text("Save Name", bundle: .module) }
                    .disabled(trimmedName.isEmpty || trimmedName == pool.name)
            }
            HStack {
                Button { showsWizard = true } label: {
                    Label { Text("New Runner", bundle: .module) } icon: { Image(systemName: "plus") }
                }
                Menu {
                    ForEach(availableRunners) { runner in
                        Button("\(runner.name) · \(scopeDisplay(runner))") { _ = save { runner.pool = pool } }
                    }
                } label: {
                    Text("Add Existing Runner", bundle: .module)
                }
                .fixedSize()
                .disabled(availableRunners.isEmpty)
                Button { showsLabels = true } label: { Text("Add GitHub Label…", bundle: .module) }
                    .disabled(pool.runners.isEmpty || accounts.isEmpty || remoteSync == nil)
                Spacer()
            }
            List {
                ForEach(runners.filter { $0.pool?.id == pool.id }) { runner in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(runner.name)
                            Text(scopeDisplay(runner)).font(.caption).foregroundStyle(OctoTheme.secondaryText)
                        }
                        Spacer()
                        Button {
                            _ = save { runner.pool = nil }
                        } label: {
                            Label { Text("Remove from Pool", bundle: .module) } icon: { Image(systemName: "minus.circle") }
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .listStyle(.bordered)
            Button(role: .destructive) { confirmsDeletion = true } label: { Text("Delete Pool", bundle: .module) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func scopeDisplay(_ runner: RunnerEntity) -> String {
        runner.scopeUrlString.replacingOccurrences(of: "https://github.com/", with: "")
    }

    private func wizardModel() -> AddRunnerWizardViewModel {
        let model = AddRunnerWizardViewModel(supervisor: supervisor)
        model.instanceCount = 1
        model.baseNamePrefix += "-\(UUID().uuidString.prefix(8).lowercased())"
        return model
    }

    private func save(_ changes: () -> Void) -> Bool {
        do {
            try context.transaction { changes() }
            saveFailed = false
            return true
        } catch {
            context.rollback()
            saveFailed = true
            return false
        }
    }
}
