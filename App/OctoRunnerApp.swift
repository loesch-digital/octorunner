import AppKit
#if DEBUG
@_spi(Testing) import AppShellFeature
#else
import AppShellFeature
#endif
import CoreModels
import GitHubAPI
import Observation
import SwiftData
import SwiftUI
import UserNotifications

@MainActor
@Observable
public final class OctoRunnerAppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    static var startupUITestFixture: WorkflowUITestFixture?
    #endif
    static var regularStartupContainer: ModelContainer?
    static var updateStartup: (StagedAppUpdate, ModelContainer)?
    let isPreview = ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    let services = AppServices()
    private(set) var isReadyForActions: Bool = {
        #if DEBUG
        if OctoRunnerAppDelegate.startupUITestFixture != nil { return false }
        #endif
        return OctoRunnerAppDelegate.updateStartup == nil
    }()
    @ObservationIgnored lazy var modelContainer: ModelContainer = {
        #if DEBUG
        if let fixture = Self.startupUITestFixture {
            do { return try fixture.container() }
            catch { preconditionFailure("Could not initialize the update startup fixture: \(error)") }
        }
        #endif
        if let updateStartup = Self.updateStartup { return updateStartup.1 }
        if let container = Self.regularStartupContainer { return container }
        do { return try OctoRunnerPersistence.makeInMemoryContainer() }
        catch { preconditionFailure("Could not initialize the preview store: \(error)") }
    }()
    private let notificationPresenter = NotificationPresentationDelegate()
    @ObservationIgnored private var isQuitRequestPending = false
    @ObservationIgnored private var dashboardQuitStopsRunners: Bool?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isPreview else { return }
        #if DEBUG
        if let fixture = Self.startupUITestFixture {
            Task {
                let deadline = ContinuousClock.now + .seconds(20)
                while !fixture.isStartupReleased {
                    guard ContinuousClock.now < deadline, !Task.isCancelled else { return }
                    try await Task.sleep(for: .milliseconds(50))
                }
                isReadyForActions = true
            }
            return
        }
        #endif
        if let (update, _) = Self.updateStartup {
            do {
                let context = modelContainer.mainContext
                try AppAuditEvent.updateInstalled.record(in: context)
                try AppUpdateHandoff.confirmStartup(update)
            } catch {
                // Missing acknowledgment makes the installer restore the previous bundle and store.
                exit(EXIT_FAILURE)
            }
            Task {
                do {
                    try await AppUpdateHandoff.completeStartup()
                    Self.updateStartup = nil
                    isReadyForActions = true
                    startServices()
                } catch {
                    exit(EXIT_FAILURE)
                }
            }
            return
        }
        startServices()
        if let notice = AppUpdateHandoff.takeStartupNotice() {
            try? AppAuditEvent.updateFailed.record(in: modelContainer.mainContext)
            let locale = services.preferences.language.locale
            Task { await AppQuitConfirmation.present { AppUpdatePresentation.makeAlert(notice, locale: locale) } }
        }
    }

    private func startServices() {
        try? AppAuditEvent.started.record(in: modelContainer.mainContext)
        UNUserNotificationCenter.current().delegate = notificationPresenter
        services.startRecoveryMonitoring(container: modelContainer)
        Task {
            await services.backgroundMonitoring.resumeForeground()
            await services.startWantedRunners(in: modelContainer.mainContext)
            services.healthMonitor.start(container: modelContainer)
        }
        services.remoteSyncMonitor.start(container: modelContainer)
        services.diskMonitor.start()
        services.macHealth.start(container: modelContainer)
        services.storageMaintenance.start(container: modelContainer)
        services.jobFailureMonitor.start(container: modelContainer)
    }

    public func applicationWillTerminate(_ notification: Notification) {
        #if DEBUG
        if Self.startupUITestFixture != nil { return }
        #endif
        guard !isPreview, isReadyForActions else { return }
        services.stopRecoveryMonitoring()
        services.healthMonitor.stop()
        services.remoteSyncMonitor.stop()
        services.diskMonitor.stop()
        services.macHealth.stop()
        services.storageMaintenance.stop()
        services.jobFailureMonitor.stop()
        try? AppAuditEvent.stopped.record(in: modelContainer.mainContext)
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if DEBUG
        if Self.startupUITestFixture != nil { return .terminateNow }
        #endif
        guard !isPreview, isReadyForActions else { return .terminateNow }
        guard !isQuitRequestPending else { return .terminateLater }
        let locale = services.preferences.language.locale
        let stopRunners = dashboardQuitStopsRunners == true
        if dashboardQuitStopsRunners == nil || AppUpdateHandoff.isUpdatePending {
            let confirmation = AppQuitConfirmation.makeAlert(
                locale: locale, keepsMonitoring: keepsMonitoringAfterQuit
            )
            guard AppQuitConfirmation.shouldTerminate(after: confirmation.runModal()) else {
                AppUpdateHandoff.cancelPending()
                return .terminateCancel
            }
        }
        isQuitRequestPending = true
        Task {
            do throws(AppQuitSequence.Failure) {
                try await AppQuitSequence(stopServices: { [services, modelContainer] in
                    guard stopRunners, !AppUpdateHandoff.isUpdatePending else { return }
                    try await services.stopRunnersForQuit(in: modelContainer.mainContext, locale: locale)
                }, stopDirectRunners: { [services] in
                    try await services.supervisor.shutdownForQuit()
                }, handOff: { [services, modelContainer] in
                    if #available(macOS 27.0, *), services.backgroundMonitoring.state == .enabled,
                       !AppUpdateHandoff.isUpdatePending {
                        sender.setActivationPolicy(.regular)
                    }
                    do {
                        try await services.backgroundMonitoring.prepareToQuit(
                            in: modelContainer.mainContext,
                            updating: AppUpdateHandoff.isUpdatePending
                        )
                        try AppUpdateHandoff.approvePending()
                    } catch {
                        await services.backgroundMonitoring.resumeForeground()
                        throw error
                    }
                }, resume: { [services] in
                    await services.resumeAfterAbortedQuit()
                }).run()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                isQuitRequestPending = false
                AppUpdateHandoff.cancelPending()
                sender.reply(toApplicationShouldTerminate: false)
                switch error {
                case .handoff(let stopped):
                    await AppQuitConfirmation.present {
                        AppQuitConfirmation.makeBackgroundHandoffError(stoppedRunners: stopped, locale: locale)
                    }
                case .blocked(let cause, let stopped):
                    guard (cause as? CocoaError)?.code != .userCancelled else { return }
                    await AppQuitConfirmation.present {
                        AppQuitConfirmation.makeBlockedAlert(error: cause, stoppedRunners: stopped, locale: locale)
                    }
                }
            }
        }
        return .terminateLater
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private var keepsMonitoringAfterQuit: Bool {
        services.backgroundMonitoring.state == .enabled && !AppUpdateHandoff.isUpdatePending
    }

    func shouldCloseDashboard(_ window: NSWindow) -> Bool {
        guard !isQuitRequestPending, window.attachedSheet == nil else { return false }
        let anotherWindowIsOpen = NSApplication.shared.windows.contains {
            $0 !== window && ($0.isMiniaturized || ($0.canBecomeMain && $0.isVisible))
        }
        guard !anotherWindowIsOpen else { return true }
        let alert = AppQuitConfirmation.makeCloseWindowAlert(
            locale: services.preferences.language.locale, keepsMonitoring: keepsMonitoringAfterQuit
        )
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return true
        case .alertSecondButtonReturn:
            dashboardQuitStopsRunners = (alert.accessoryView as? NSButton)?.state == .on
            defer { dashboardQuitStopsRunners = nil }
            NSApplication.shared.terminate(nil)
            return false
        default:
            return false
        }
    }

    public func applicationDidUpdate(_ notification: Notification) {
        #if DEBUG
        if Self.startupUITestFixture != nil { return }
        #endif
        guard !isPreview, !isQuitRequestPending else { return }
        // Re-evaluate after AppKit processes window and preference changes, including
        // when the dashboard is closed. A visible Settings window also keeps its Dock icon.
        services.integration.applyDockVisibility(
            hasVisibleDashboard: hasVisibleWindow(in: .shared),
            hasMinimizedWindow: NSApplication.shared.windows.contains(where: \.isMiniaturized)
        )
    }

    public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard !isPreview, isReadyForActions else { return nil }
        return services.integration.backgroundDockMenu(
            hasVisibleWindow: hasVisibleWindow(in: sender),
            hasMinimizedWindow: sender.windows.contains(where: \.isMiniaturized),
            locale: services.preferences.language.locale)
    }

    private func hasVisibleWindow(in application: NSApplication) -> Bool {
        application.windows.contains { $0.canBecomeMain && $0.isVisible }
    }
}

@main
enum OctoRunnerEntry {
    @MainActor
    static func main() async {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let path = environment[WorkflowUITestFixture.directoryKey] {
            if environment["OCTORUNNER_UPDATE_STARTUP_UI_TEST"] == "1" {
                OctoRunnerAppDelegate.startupUITestFixture = WorkflowUITestFixture(directory: URL(filePath: path))
                OctoRunnerApp.main()
            } else {
                OctoRunnerWorkflowUITestApp.main()
            }
            return
        }
        #endif
        let arguments = Array(CommandLine.arguments.dropFirst())
        if await AppUpdateHandoff.runInstallerIfRequested(arguments: arguments) { return }
        if AppUpdateHandoff.isStartupRequest(arguments: arguments) {
            guard let update = AppUpdateHandoff.startupUpdate(arguments: arguments) else { return }
            do {
                let store = try OctoRunnerPersistence.openStoreForUpdate(at: OctoRunnerPersistence.defaultStoreURL)
                OctoRunnerAppDelegate.updateStartup = (update, store)
            } catch {
                return
            }
        } else if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" {
            do {
                guard try await AppUpdateHandoff.allowRegularStartup() else { return }
            } catch AppUpdateNotice.inProgress {
                // The installer owns the database and will reopen the app.
                return
            } catch {
                let notice = error as? AppUpdateNotice ?? .recoveryRequired
                NSApplication.shared.activate()
                AppUpdatePresentation.makeAlert(notice, locale: AppPreferencesStore().language.locale).runModal()
                return
            }
            let storeURL = OctoRunnerPersistence.defaultStoreURL
            do {
                OctoRunnerAppDelegate.regularStartupContainer = try OctoRunnerPersistence.makeSharedContainer(storeURL: storeURL)
            } catch {
                showStoreStartupError(at: storeURL)
                return
            }
        }
        OctoRunnerApp.main()
    }

    @MainActor
    private static func showStoreStartupError(at url: URL) {
        let locale = AppPreferencesStore().language.locale
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(localized: LocalizedStringResource("OctoRunner could not open its database", locale: locale))
        alert.informativeText = String(localized: LocalizedStringResource(
            "The database was kept at \(url.path(percentEncoded: false))", locale: locale
        ))
        NSApplication.shared.activate()
        alert.runModal()
    }
}

struct OctoRunnerApp: App {
    @NSApplicationDelegateAdaptor(OctoRunnerAppDelegate.self) private var appDelegate

    var body: some Scene {
        let services = appDelegate.services
        let modelContainer = appDelegate.modelContainer
        @Bindable var preferences = services.preferences
        Window("OctoRunner", id: "main-dashboard") {
            if !appDelegate.isPreview && appDelegate.isReadyForActions {
                dashboard(services: services, preferences: preferences)
            } else if !appDelegate.isPreview {
                ProgressView().padding(40)
            }
        }
        .modelContainer(modelContainer)
        .windowToolbarStyle(.unified)

        Settings {
            if !appDelegate.isPreview && appDelegate.isReadyForActions {
                SettingsWindowView(accountSession: services.accounts, launchAgents: services.launchAgents)
                    .environment(services.preferences)
                    .environment(services.integration)
                    .environment(services.backgroundMonitoring)
                    .environment(services.notifications)
                    .environment(services.storageMaintenance)
                    .environment(\.locale, preferences.language.locale)
            }
        }
        .modelContainer(modelContainer)

        MenuBarExtra(isInserted: appDelegate.isPreview || !appDelegate.isReadyForActions ? .constant(false) : $preferences.showInMenuBar) {
            MenuBarStatusView(monitor: services.healthMonitor)
                .environment(services.preferences)
                .environment(services.integration)
                .environment(services.notifications)
                .environment(services.storageMaintenance)
                .environment(\.locale, preferences.language.locale)
                .modelContainer(modelContainer)
        } label: {
            RunnerMenuBarJobLabel(monitor: services.healthMonitor)
                .environment(services.preferences)
                .environment(\.locale, preferences.language.locale)
                .modelContainer(modelContainer)
        }
        .menuBarExtraStyle(.window)
    }

    @ViewBuilder
    private func dashboard(services: AppServices, preferences: AppPreferencesStore) -> some View {
        #if DEBUG
        if let fixture = OctoRunnerAppDelegate.startupUITestFixture {
            fixture.dashboard(preferences: preferences)
        } else {
            liveDashboard(services: services, preferences: preferences)
        }
        #else
        liveDashboard(services: services, preferences: preferences)
        #endif
    }

    private func liveDashboard(services: AppServices, preferences: AppPreferencesStore) -> some View {
        LocalJobResultsSource { results in
            MainShellView(
                historyRateBudget: services.historyRateBudget,
                accountSession: services.accounts,
                jobResults: results,
                supervisor: services.supervisor,
                launchAgents: services.launchAgents
            )
        }
        .environment(services.preferences)
        .environment(services.remoteSyncMonitor)
        .environment(services.healthMonitor)
        .environment(services.integration)
        .environment(services.backgroundMonitoring)
        .environment(services.notifications)
        .environment(services.storageMaintenance)
        .environment(services.macHealth)
        .environment(\.locale, preferences.language.locale)
        .frame(minWidth: 960, minHeight: 620)
        .background(DashboardCloseButton(shouldClose: appDelegate.shouldCloseDashboard))
    }
}
