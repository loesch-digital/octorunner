import CoreModels
import DesignSystem
import SwiftUI
import TelemetryKit

struct DashboardRunnerPool<Row: View>: View {
    @Environment(\.locale) private var locale

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.usesDashboardSampleData) private var usesDashboardSampleData
    @State private var resourceUsage: [UUID: RunnerResourceUsage] = [:]

    let runners: [RunnerEntity]
    let registeredCount: Int
    let section: SidebarSection
    let searchText: String
    let jobResults: LocalJobResults
    let isSyncingRunners: Bool
    let addRunner: () -> Void
    let syncRunners: () -> Void
    @Binding var groupsRunners: Bool
    let importRunner: () -> Void
    let editPools: (UUID?) -> Void
    @ViewBuilder let runnerRow: (RunnerEntity, RunnerResourceUsage?) -> Row

    var body: some View {
        let targets = processTargets
        VStack(alignment: .leading, spacing: 12) {
            JobFailureNotice(results: jobResults)
            HStack {
                Text("Registered Runners", bundle: .module)
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                if supportsGrouping {
                    Picker(selection: $groupsRunners) {
                        Text("List", bundle: .module).tag(false)
                        Text("By Pool", bundle: .module).tag(true)
                    } label: {
                        Text("Runner View", bundle: .module)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Button { editPools(nil) } label: {
                        Label { Text("Edit Runner Pools", bundle: .module) } icon: { Image(systemName: "square.stack") }
                    }
                    .fixedSize()
                }
                Text("Instances: \(runners.count)", bundle: .module)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(OctoTheme.secondaryText)
            }

            if runners.isEmpty {
                emptyContent
            } else if groupsRunners && supportsGrouping {
                ForEach(RunnerDashboardGroup.make(from: runners)) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        groupHeader(group)
                        ForEach(group.runners) { runner in
                            runnerRow(runner, usage(for: runner))
                        }
                    }
                }
            } else {
                ForEach(runners) { runner in
                    runnerRow(runner, usage(for: runner))
                }
            }
        }
        .padding(16)
        .background(OctoTheme.surface, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(OctoTheme.outlineVariant.opacity(0.45), lineWidth: 1)
        }
        .task(id: targets) { await sampleResources(for: targets) }
    }

    private var supportsGrouping: Bool {
        section == .allRunners || section == .activeDaemons
    }

    private func groupHeader(_ group: RunnerDashboardGroup) -> some View {
        HStack(spacing: 8) {
            Image(systemName: group.id == nil ? "tray" : "square.stack")
                .foregroundStyle(OctoTheme.accentBlue)
                .accessibilityHidden(true)
            if let name = group.name {
                Text(name)
            } else {
                Text("No Pool", bundle: .module)
            }
            Text("Instances: \(group.runners.count)", bundle: .module)
                .font(.caption.monospacedDigit())
                .foregroundStyle(OctoTheme.secondaryText)
            Spacer()
            if let id = group.id {
                Menu {
                    Button { editPools(id) } label: { Text("Edit Runner Pool", bundle: .module) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(Text("Edit Runner Pool", bundle: .module))
            }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(OctoTheme.surfaceHigh, in: .rect(cornerRadius: 6))
        .accessibilityAddTraits(.isHeader)
    }

    private func usage(for runner: RunnerEntity) -> RunnerResourceUsage? {
        if usesDashboardSampleData { return DashboardPreview.resourceUsage[runner.name] }
        return resourceUsage[runner.id]
    }

    private var processTargets: [RunnerProcessTarget] {
        guard scenePhase == .active, !usesDashboardSampleData else { return [] }
        return runners.compactMap { runner in
            guard let root = runner.rootDirectoryPath, !root.isEmpty else { return nil }
            return RunnerProcessTarget(id: runner.id, name: runner.name, rootPath: root)
        }
    }

    private func sampleResources(for targets: [RunnerProcessTarget]) async {
        guard !Task.isCancelled else { return }
        if !resourceUsage.isEmpty { resourceUsage = [:] }
        guard !targets.isEmpty else { return }
        let monitor = RunnerProcessMonitor()
        while !Task.isCancelled {
            let processes = try? await monitor.snapshot(targets: targets)
            guard !Task.isCancelled else { return }
            let latest = RunnerResourceUsage.byRunner(processes ?? [])
            // Skip writes that would render identically so the whole pool is not re-evaluated every sample.
            if RunnerResourceUsage.displayedValuesDiffer(resourceUsage, latest) { resourceUsage = latest }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    @ViewBuilder
    private var emptyContent: some View {
        let emptyState = RunnerPoolEmptyState(registeredCount: registeredCount, section: section, search: searchText)
        if emptyState != .unregistered {
            ContentUnavailableView {
                switch emptyState {
                case .noFaulted:
                    Label { Text("No failed or faulted runners", bundle: .module) } icon: { Image(systemName: "checkmark.circle") }
                case .noActive:
                    Label { Text("No active runners", bundle: .module) } icon: { Image(systemName: "pause.circle") }
                case .noSearchMatches, .unregistered:
                    Label { Text("No matching runners", bundle: .module) } icon: { Image(systemName: "magnifyingglass") }
                }
            } description: {
                Text("Your runners are still registered. Choose All Runners or change the search to see them.", bundle: .module)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        } else {
            ContentUnavailableView {
                Label(AppLocalization.string("No Runners Registered Yet", locale: locale), systemImage: "server.rack")
            } description: {
                Text("Choose 'New Runner' to set up your first runner. Sync or import if this Mac already has one.", bundle: .module)
            } actions: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { firstSteps }
                    VStack(spacing: 10) { firstSteps }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        }
    }

    @ViewBuilder
    private var firstSteps: some View {
        Button(AppLocalization.string("New Runner", locale: locale), systemImage: "plus", action: addRunner)
            .buttonStyle(.borderedProminent)
            .tint(OctoTheme.accentFill)
        Button(AppLocalization.string("Sync Local & GitHub Runners", locale: locale), systemImage: "arrow.triangle.2.circlepath", action: syncRunners)
            .buttonStyle(.bordered)
            .disabled(isSyncingRunners)
        Button(AppLocalization.string("Import Runner Folder…", locale: locale), systemImage: "folder.badge.plus", action: importRunner)
            .buttonStyle(.bordered)
            .disabled(isSyncingRunners)
    }
}

struct RunnerDashboardGroup: Identifiable {
    let id: UUID?
    let name: String?
    let runners: [RunnerEntity]

    @MainActor
    static func make(from runners: [RunnerEntity]) -> [Self] {
        let byPool = Dictionary(grouping: runners) { $0.pool?.id }
        return byPool.map { id, members in
            Self(id: id, name: members.first?.pool?.name, runners: members)
        }.sorted { first, second in
            switch (first.name, second.name) {
            case let (left?, right?):
                let order = left.localizedStandardCompare(right)
                return order == .orderedSame
                    ? (first.id?.uuidString ?? "") < (second.id?.uuidString ?? "")
                    : order == .orderedAscending
            case (_?, nil): return true
            default: return false
            }
        }
    }
}
