import AppKit
import CoreModels
import DesignSystem
import GitHubAPI
import RunnerEngine
import SwiftData
import SwiftUI
import SyncKit
import TelemetryKit

public struct MainShellView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(RunnerRemoteSyncMonitor.self) private var remoteSync: RunnerRemoteSyncMonitor?
    @Environment(RunnerHealthMonitor.self) private var health: RunnerHealthMonitor?
    @Environment(AppPreferencesStore.self) private var preferences: AppPreferencesStore?
    @Environment(\.usesDashboardSampleData) private var usesDashboardSampleData
    #if DEBUG
    @Environment(\.workflowUITestFixture) private var workflowUITestFixture
    #endif

    private var runsDashboardServices: Bool {
        #if DEBUG
        if workflowUITestFixture != nil { return false }
        #endif
        return !usesDashboardSampleData
    }
    @Query(sort: \RunnerEntity.name) private var runners: [RunnerEntity]
    @Query(sort: \GitHubAccountEntity.connectedAt, order: .reverse) private var accounts: [GitHubAccountEntity]

    @State private var historyRateBudget: WorkflowHistoryRateBudget
    @State private var accountSession: AccountSessionController
    @State private var accountTask: Task<Void, Never>?
    @State private var selectedSection: SidebarSection?
    @State private var observedHistoryRepository = ""
    @State private var workflowJump: WorkflowHistoryEntry?
    @State private var showsRunningWorkflows = false
    @State private var searchText: String = ""
    @State private var groupsDashboardRunners: Bool
    @State private var hostSampler = DashboardHostSampler()
    @State private var isWindowVisible = true
    @State private var isShowingAuditLog = false
    @State private var isShowingAuthSheet: Bool = false
    @State private var showsRunnerPools = false
    @State private var runnerPoolToEdit: UUID?
    @State private var isShowingAddRunnerSheet: Bool = false
    @State private var isSyncingRunners: Bool = false
    @State private var updateInfo: AppUpdateInfo?
    @State private var isCheckingForUpdates: Bool = false
    @State private var isInstallingUpdate: Bool = false
    @State private var updateStatusMessage: (message: String, isError: Bool)?
    @State private var dashboardStatusMessage: (message: String, isError: Bool)?
    @State private var signOutRequest: AccountDisconnectRequest?
    @State private var isShowingUpdateFailure = false

    @State private var activeConfigRunner: RunnerEntity?
    @State private var showMigrationOnOpen = false
    @State private var activeConsoleRunner: RunnerEntity?
    @State private var runnerForRemoval: RunnerEntity?

    // Stateless services. As instance properties, each evaluation of the parent would build new network sessions.
    private static let updaterActor = AppUpdaterActor()
    private static let discoveryActor = LocalRunnerDiscoveryActor()
    private static let migrationProvisioner = RunnerProvisionerActor()
    private static let historyLoader = GitHubWorkflowHistoryLoader(includesActiveRuns: true)
    private let jobResults: LocalJobResults
    private let supervisor: RunnerSupervisorActor
    private let launchAgents: RunnerLaunchAgentInspector?

    public init(
        section: SidebarSection = .allRunners,
        historyRateBudget: WorkflowHistoryRateBudget = WorkflowHistoryRateBudget(),
        accountSession: AccountSessionController = AccountSessionController(),
        jobResults: LocalJobResults = LocalJobResults(),
        supervisor: RunnerSupervisorActor = RunnerSupervisorActor(),
        launchAgents: RunnerLaunchAgentInspector? = nil,
        groupRunnersByPool: Bool = false
    ) {
        self.jobResults = jobResults
        self.supervisor = supervisor
        self.launchAgents = launchAgents
        _historyRateBudget = State(initialValue: historyRateBudget)
        _accountSession = State(initialValue: accountSession)
        _selectedSection = State(initialValue: section)
        _groupsDashboardRunners = State(initialValue: groupRunnersByPool)
    }

    public var body: some View {
        NavigationSplitView {
            DashboardSidebar(
                selectedSection: $selectedSection, usesDashboardSampleData: usesDashboardSampleData,
                registeredRunnerCount: runners.count, activeRunnerCount: activeRunnerCount, faultedRunnerCount: faultedRunnerCount,
                jobResults: jobResults, historyObservationMaxAge: historyObservationMaxAge, historyRepositories: historyRepositories,
                account: accounts.first(where: { $0.isActive }), accountIsBusy: accountSession.isBusy, showAuthentication: { isShowingAuthSheet = true },
                syncRunners: { Task { await syncLocalRunners(manual: true) } },
                checkForUpdates: { Task { await checkForAppUpdates(manual: true) } },
                signOut: { signOutRequest = AccountDisconnectRequest(id: $0.id, login: $0.login) }
            )
            .navigationSplitViewColumnWidth(min: 220, ideal: 245, max: 285)
        } detail: {
            VStack(spacing: 0) {
                // Above every section: the actions in the toolbar and the sidebar are always available.
                if let dashboardStatusMessage {
                    statusBanner(dashboardStatusMessage.message, isError: dashboardStatusMessage.isError) {
                        self.dashboardStatusMessage = nil
                    }
                    .padding([.top, .horizontal], 20)
                }
                updatePresentation
                detailContent
            }
            .announces(dashboardStatusMessage?.message)
            .announces(updateStatusMessage?.message)
        }
        .confirmsSignOut($signOutRequest, signOut: signOut)
        .navigationTitle("OctoRunner")
        .onChange(of: selectedSection) {
            if selectedSection != .queueWorkpools {
                observedHistoryRepository = ""
                workflowJump = nil
                showsRunningWorkflows = false
            }
        }
        .task(id: sidebarHistoryRequest) { await refreshSidebarHistory(sidebarHistoryRequest) }
        .toolbar { toolbarActions }
        .sheet(isPresented: $isShowingAuditLog) { AuditLogView() }
        .sheet(isPresented: $isShowingAuthSheet) {
            OAuthDeviceFlowSheet()
        }
        .onDisappear { accountTask?.cancel() }
        .sheet(isPresented: $isShowingAddRunnerSheet) {
            AddRunnerWizardSheet(viewModel: AddRunnerWizardViewModel(supervisor: supervisor))
        }
        .sheet(isPresented: $showsRunnerPools) { RunnerPoolsSheet(supervisor: supervisor, poolID: runnerPoolToEdit) }
        .sheet(item: $activeConfigRunner) { runner in
            RunnerConfigDetailSheet(runner: runner, supervisor: supervisor, launchConfiguration: runnerLaunchConfiguration,
                launchAgents: launchAgents, showMigrationOnOpen: showMigrationOnOpen)
        }
        .sheet(item: $activeConsoleRunner) { runner in
            RunnerConsoleLogSheet(runner: runner, supervisor: supervisor)
        }
        .sheet(item: $runnerForRemoval) { runner in
            RunnerRemovalSheet(operations: RunnerRemovalOperations(runner: runner,
                account: accounts.first(where: { $0.isActive }), context: modelContext,
                supervisor: supervisor, launchAgents: launchAgents))
        }
        .alert(AppLocalization.string(AppUpdatePresentation.title(.installationFailed), locale: locale),
               isPresented: $isShowingUpdateFailure, presenting: updateInfo) { update in
            Button(AppLocalization.string("Open on GitHub", locale: locale)) {
                NSWorkspace.shared.open(update.releasePageURL)
            }
            Button(AppLocalization.string("Cancel", locale: locale), role: .cancel) {}
        } message: { _ in
            Text(AppLocalization.string(AppUpdatePresentation.message(.installationFailed), locale: locale))
        }
        .task {
            guard runsDashboardServices else { return }
            let hasConnectedAccount = !accounts.isEmpty
            guard !Task.isCancelled else { return }
            if !hasConnectedAccount {
                isShowingAuthSheet = true
            }
            await syncLocalRunners(manual: false)
            guard !Task.isCancelled else { return }
            // The dashboard can stay open for weeks, and the first check after a login often has no network yet.
            await Self.repeatUpdateCheck { await checkForAppUpdates(manual: false) }
        }
        .background(WindowVisibilityReader(isVisible: $isWindowVisible))
        .environment(\.isWindowVisible, isWindowVisible)
        .task(id: isWindowVisible) {
            guard runsDashboardServices else { return }
            await hostSampler.run(isVisible: isWindowVisible)
        }
    }

    @ToolbarContentBuilder
    private var toolbarActions: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { isShowingAuditLog = true } label: {
                Label { Text("Audit Log", bundle: .module) } icon: { Image(systemName: "clock.arrow.circlepath") }
            }
            .accessibilityLabel(Text("Audit Log", bundle: .module))
            .accessibilityHint(Text("Review and export local app and runner events.", bundle: .module))

            SettingsLink {
                Label { Text("App Settings", bundle: .module) } icon: { Image(systemName: "gearshape") }
            }
            .accessibilityLabel(Text("App Settings", bundle: .module))
            .accessibilityHint(Text("Opens OctoRunner’s application settings", bundle: .module))

            Button(AppLocalization.string("Sync Runners", locale: locale), systemImage: "arrow.triangle.2.circlepath.circle") {
                Task { await syncLocalRunners(manual: true) }
            }
            .disabled(isSyncingRunners)

            Button(AppLocalization.string("Import Folder…", locale: locale), systemImage: "folder.badge.plus", action: importRunnerFolderViaOpenPanel)
                .disabled(isSyncingRunners)

            Button(AppLocalization.string("New Runner", locale: locale), systemImage: "plus") {
                isShowingAddRunnerSheet = true
            }
            .buttonStyle(.borderedProminent)
            .tint(OctoTheme.accentFill)
        }
    }

    private var runnerLaunchConfiguration: RunnerLaunchConfiguration {
        guard let preferences else { return RunnerLaunchConfiguration() }
        return RunnerLaunchConfiguration(runtimePolicy: preferences.runtimePolicy, inheritHostPath: preferences.inheritHostPath)
    }

    private var historyAccount: GitHubAccountEntity? {
        let active = accounts.filter(\.isActive)
        guard active.count == 1, let account = active.first, account.githubUserId > 0,
              !account.keychainAccountKey.isEmpty else { return nil }
        return account
    }

    private var historyRepositories: Set<String> {
        guard let account = historyAccount, let preferences else { return [] }
        return WorkflowHistorySelection.configuredRepositories(for: runners, accountID: account.githubUserId,
            preferences: preferences.historyPreferences)
    }

    private var historyObservationMaxAge: TimeInterval {
        (preferences?.historyPreferences ?? WorkflowHistoryPreferences()).observationMaxAge
    }

    private var sidebarHistoryRequest: WorkflowHistoryRequest? {
        guard !usesDashboardSampleData, scenePhase == .active, let preferences, let account = historyAccount else { return nil }
        if selectedSection == .queueWorkpools && observedHistoryRepository.isEmpty { return nil }
        // With job alerts enabled, the existing app-lifetime monitor refreshes these sources.
        if preferences.notificationPolicy.enabled && preferences.notificationPolicy.jobFailure,
           runners.contains(where: { ($0.githubRunnerId ?? 0) > 0 }) { return nil }

        let history = preferences.historyPreferences.validated()
        let sources = historyRepositories.sorted().filter { $0 != observedHistoryRepository }.map {
            WorkflowHistorySelection(accountID: account.githubUserId, keychainAccountKey: account.keychainAccountKey, repository: $0)
        }
        guard !sources.isEmpty else { return nil }
        return WorkflowHistoryRequest(account: sources.first, sources: sources, selectedRepository: "",
            isActive: true, refreshInterval: sidebarRefreshInterval(history), ticket: account.id)
    }

    private func sidebarRefreshInterval(_ preferences: WorkflowHistoryPreferences) -> Int {
        #if DEBUG
        if workflowUITestFixture != nil { return 1 }
        #endif
        return preferences.refreshIntervalSeconds
    }

    private var sidebarHistoryLoader: any WorkflowHistoryLoading {
        #if DEBUG
        if let workflowUITestFixture { return workflowUITestFixture }
        #endif
        return Self.historyLoader
    }

    private func refreshSidebarHistory(_ request: WorkflowHistoryRequest?) async {
        guard !Task.isCancelled, let request else { return }
        let model = WorkflowHistoryViewModel(loader: sidebarHistoryLoader, rateBudget: historyRateBudget, acceptResponse: { sidebarHistoryRequest == request })
        while !Task.isCancelled, sidebarHistoryRequest == request {
            await model.refreshRepositories(request.sources, in: modelContext, preferences: preferences, loadsEntries: false)
            guard !Task.isCancelled, model.error != .authenticationRequired else { return }
            let delay = max(Double(request.refreshInterval), model.retryNotBefore?.timeIntervalSinceNow ?? 0)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }

    // MARK: - Dashboard and Status Footer

    @ViewBuilder private var detailContent: some View {
        if selectedSection == .queueWorkpools {
            WorkflowJobHistoryView(rateBudget: historyRateBudget, initialRun: workflowJump, showsRunning: showsRunningWorkflows,
                                   loader: sidebarHistoryLoader) {
                observedHistoryRepository = $0
            }
        } else if selectedSection == .launchdSettings {
            SettingsWindowView(accountSession: accountSession, launchAgents: launchAgents)
        } else if selectedSection == .hostTelemetry {
            HostTelemetryDashboardView(accountID: accounts.first(where: { $0.isActive })?.githubUserId, rateBudget: historyRateBudget)
        } else {
            runnerDashboardContent
        }
    }

    @ViewBuilder private var updatePresentation: some View {
        if isCheckingForUpdates {
            ProgressView {
                Text("Checking for updates…", bundle: .module)
            }
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.top, .horizontal], 20)
        } else if let updateStatusMessage {
            statusBanner(updateStatusMessage.message, isError: updateStatusMessage.isError) {
                self.updateStatusMessage = nil
            }
            .padding([.top, .horizontal], 20)
        } else if let update = updateInfo, update.isUpdateAvailable {
            DashboardUpdateBanner(update: update, isInstallingUpdate: isInstallingUpdate) {
                Task { await installAvailableUpdate(update) }
            }
            .padding([.top, .horizontal], 20)
        }
    }

    private func statusBanner(_ message: String, isError: Bool = false, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                .foregroundStyle(isError ? OctoTheme.errorRed : OctoTheme.onlineGreen)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(AppLocalization.string("Dismiss", locale: locale), systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(10)
        .background(OctoTheme.surface, in: .rect(cornerRadius: 8))
    }

    private var runnerDashboardContent: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DashboardHostMetricsSection(sampler: hostSampler, runnerCount: runners.count, activeRunnerCount: activeRunnerCount)
                    DashboardRunnerPool(
                        runners: filteredRunners, registeredCount: runners.count, section: selectedSection ?? .allRunners,
                        searchText: searchText, jobResults: jobResults, isSyncingRunners: isSyncingRunners,
                        addRunner: { isShowingAddRunnerSheet = true },
                        syncRunners: { Task { await syncLocalRunners(manual: true) } },
                        groupsRunners: $groupsDashboardRunners, importRunner: importRunnerFolderViaOpenPanel,
                        editPools: { id in
                            runnerPoolToEdit = id
                            showsRunnerPools = true
                        }, runnerRow: runnerRow
                    )
                }
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            DashboardStatusBarSection(sampler: hostSampler, engineIndicatorColor: engineIndicatorColor, engineStatusText: engineStatusText)
        }
        .background(OctoTheme.surfaceLowest)
        .searchable(text: $searchText, prompt: AppLocalization.string("Search runners, labels...", locale: locale))
    }

    private func runnerRow(_ runner: RunnerEntity, usage: RunnerResourceUsage?) -> some View {
        let observation = remoteSync?.snapshot.flatMap { snapshot in
            accounts.first(where: { $0.isActive }).flatMap {
                RunnerSyncObservation(runner: runner, account: $0, snapshot: snapshot)
            }
        }
        var row = DashboardRunnerRow(runner: runner, lastJob: jobResults.latestByRunner[runner.id], syncObservation: observation,
            openLog: { activeConsoleRunner = runner },
            openSettings: {
                showMigrationOnOpen = false
                activeConfigRunner = runner
            },
            migrate: {
                showMigrationOnOpen = true
                activeConfigRunner = runner
            },
            remove: { runnerForRemoval = runner })
        row.resourceUsage = usage
        row.isStatusUnknown = isStatusUnknown
        row.currentJobControl = DashboardRunnerJobControl(results: jobResults, runnerID: runner.id, isRunning: runner.status == .busy,
            observationMaxAge: historyObservationMaxAge) { job in
            guard runner.status == .busy else { return }
            workflowJump = job
            showsRunningWorkflows = true
            selectedSection = .queueWorkpools
        }
        return row
    }

    // MARK: - SyncKit Integration

    private func syncLocalRunners(manual: Bool) async {
        guard !Task.isCancelled, !isSyncingRunners else { return }
        isSyncingRunners = true
        await scanReservedLocalFolders(manual: manual, extraDirs: [])
        if manual, !Task.isCancelled { await remoteSync?.refresh(in: modelContext) }
    }

    private func scanReservedLocalFolders(manual: Bool, extraDirs: [URL]) async {
        defer { isSyncingRunners = false }
        guard !Task.isCancelled else { return }
        let discovered: [DiscoveredLocalRunner]
        do {
            discovered = try await Self.discoveryActor.discoverAllLocalRunners(additionalDirectories: extraDirs)
        } catch {
            if manual, !Task.isCancelled {
                dashboardStatusMessage = (AppLocalization.string("Local runner processes could not be checked.", locale: locale), true)
            }
            return
        }
        guard !Task.isCancelled else { return }
        let protectedPaths: Set<String>
        do {
            protectedPaths = try await Self.migrationProvisioner.migrationProtectedPaths()
        } catch {
            guard !Task.isCancelled else { return }
            if manual {
                dashboardStatusMessage = (AppLocalization.string(
                    "Runner sync paused because OctoRunner could not read the migration journal.", locale: locale), true)
            }
            return
        }
        guard !Task.isCancelled else { return }
        let explicitPaths = Set(extraDirs.map(LocalRunnerDiscoveryActor.normalizedDirectoryPath(for:)))
        let managedModes = await managedModes(of: discovered)
        guard !Task.isCancelled else { return }
        let count: Int
        do {
            count = try LocalRunnerImportStore.upsert(discovered, into: modelContext,
                excludingPaths: protectedPaths, explicitPaths: explicitPaths, managedModes: managedModes)
        } catch {
            dashboardStatusMessage = (AppLocalization.string(
                "The local runner records could not be saved. Check the free disk space and try again.", locale: locale), true)
            return
        }
        if manual {
            let found = Set(discovered.map { LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: $0.rootDirectory) })
            dashboardStatusMessage = Self.syncResult(count: count, importedFolder: extraDirs.first, found: found, locale: locale)
        }
    }

    static func syncResult(count: Int, importedFolder: URL?, found: Set<String>, locale: Locale) -> (message: String, isError: Bool) {
        // The scan also covers the usual folders, so other runners must not hide that the chosen folder was no runner.
        if let importedFolder, !found.contains(LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: importedFolder)) {
            return (AppLocalization.string("No runner was found in “\(importedFolder.lastPathComponent)”. Choose the folder that contains the file .runner.",
                                           locale: locale), true)
        }
        return (count > 0 ? AppLocalization.string("Local runner records refreshed: \(count).", locale: locale)
            : AppLocalization.string("No local runner records were updated.", locale: locale), false)
    }

    /// OctoRunner created every folder directly below its managed root. Without a record, for example after a crash
    /// during setup, such a runner is still its own and not an imported one.
    private func managedModes(of discovered: [DiscoveredLocalRunner]) async -> [String: RunnerExecutionMode] {
        guard let launchAgents else { return [:] }
        let base = LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: AppIdentity.managedRunnersDirectory)
        var modes: [String: RunnerExecutionMode] = [:]
        for item in discovered {
            let path = LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: item.rootDirectory)
            guard LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: item.rootDirectory.deletingLastPathComponent()) == base else { continue }
            let target = RunnerLaunchAgentTarget(name: item.config.agentName, rootDirectory: item.rootDirectory,
                label: RunnerServiceLabel.forRunner(named: item.config.agentName))
            switch try? await launchAgents.inspect(target).definition {
            case .verified: modes[path] = .launchAgent
            case .missing: modes[path] = .direct
            case .invalid, .unverified, nil: break
            }
        }
        return modes
    }

    private func importRunnerFolderViaOpenPanel() {
        guard !isSyncingRunners else { return }
        isSyncingRunners = true
        let panel = NSOpenPanel()
        panel.title = AppLocalization.string("Select Existing GitHub Actions Runner Folder", locale: locale)
        panel.message = AppLocalization.string("Choose a folder containing a configured GitHub Actions runner (.runner).", locale: locale)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        guard panel.runModal() == .OK, let url = panel.url else {
            isSyncingRunners = false
            return
        }
        Task {
            await scanReservedLocalFolders(manual: true, extraDirs: [url])
            guard !Task.isCancelled else { return }
            await remoteSync?.refresh(in: modelContext)
        }
    }

    private var isStatusUnknown: Bool { health?.isStatusUnknown == true }

    private var activeRunnerCount: Int {
        isStatusUnknown ? 0 : runners.count(where: { $0.status == .idle || $0.status == .busy })
    }

    private var faultedRunnerCount: Int {
        runners.count(where: { $0.status == .faulted })
    }

    private var engineIndicatorColor: Color {
        if faultedRunnerCount > 0 {
            return OctoTheme.errorRed
        }
        if activeRunnerCount > 0 {
            return OctoTheme.onlineGreen
        }
        return OctoTheme.secondaryText
    }

    private var engineStatusText: String {
        if isStatusUnknown { return RunnerFleetHealth.unknown.localizedTitle(locale: locale) }
        if faultedRunnerCount > 0 {
            return AppLocalization.string("Runner status: \(faultedRunnerCount) with errors", locale: locale)
        }
        if activeRunnerCount > 0 {
            return AppLocalization.string("Runner status: \(activeRunnerCount) active", locale: locale)
        }
        return AppLocalization.string("Runner Engine: Standby (0 active runners)", locale: locale)
    }

    private var filteredRunners: [RunnerEntity] {
        runners.filter { runner in
            let matchesSection: Bool = switch selectedSection ?? .allRunners {
            case .allRunners, .queueWorkpools, .launchdSettings, .hostTelemetry:
                true
            case .activeDaemons:
                runner.status == .idle || runner.status == .busy
            case .failedFaulted:
                runner.status == .faulted
            }
            guard matchesSection else { return false }
            if searchText.isEmpty { return true }
            return runner.name.localizedStandardContains(searchText)
                || runner.labels.contains { $0.localizedStandardContains(searchText) }
        }
    }

    private func signOut(_ id: UUID) {
        guard !accountSession.isBusy else { return }
        accountTask = Task {
            let success = await accountSession.disconnect(accountID: id, in: modelContext)
            guard !Task.isCancelled else { return }
            if success {
                isShowingAuthSheet = true
            } else if let error = accountSession.error {
                dashboardStatusMessage = (error.localizedMessage(locale: locale), true)
            }
        }
    }

    static func repeatUpdateCheck(sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                                  check: () async -> Bool) async {
        while !Task.isCancelled {
            let succeeded = await check()
            do { try await sleep(succeeded ? .seconds(86_400) : .seconds(900)) } catch { return }
        }
    }

    /// Returns whether GitHub answered.
    @discardableResult
    private func checkForAppUpdates(manual: Bool) async -> Bool {
        guard !isCheckingForUpdates, !isInstallingUpdate else { return true }
        isCheckingForUpdates = true
        updateStatusMessage = nil
        defer { isCheckingForUpdates = false }
        do {
            let info: AppUpdateInfo
            #if DEBUG
            if let fixture = workflowUITestFixture {
                info = try fixture.checkForAppUpdate()
            } else {
                info = try await Self.updaterActor.checkForUpdates()
            }
            #else
            info = try await Self.updaterActor.checkForUpdates()
            #endif
            updateInfo = info
            if manual && !info.isUpdateAvailable {
                updateStatusMessage = (AppLocalization.string("OctoRunner v\(info.currentVersion) is up to date.", locale: locale), false)
            }
            return true
        } catch {
            if manual {
                updateStatusMessage = (AppLocalization.string("Update check failed: \(AppErrorMessage.failure(error).localized(locale: locale))", locale: locale), true)
            }
            return false
        }
    }

    private func installAvailableUpdate(_ update: AppUpdateInfo) async {
        guard let zipURL = update.zipDownloadURL else {
            NSWorkspace.shared.open(update.releasePageURL)
            return
        }
        guard !Task.isCancelled else { return }
        isInstallingUpdate = true
        defer { isInstallingUpdate = false }
        try? AppAuditEvent.updateStarted.record(in: modelContext)
        do {
            let staged = try await Self.updaterActor.downloadAndStageUpdate(from: zipURL, expectedVersion: update.latestVersion)
            do {
                try Task.checkCancellation()
                try AppUpdateHandoff.schedule(staged)
            } catch {
                staged.discard()
                throw error
            }
            await AppUpdateHandoff.requestTermination()
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled else { return }
            try? AppAuditEvent.updateFailed.record(in: modelContext)
            isShowingUpdateFailure = true
        }
    }
}

extension EnvironmentValues {
    @Entry var usesDashboardSampleData = false
}
