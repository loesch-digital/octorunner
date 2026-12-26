import CoreModels
import DesignSystem
import RunnerEngine
import SwiftData
import SwiftUI

extension RunnerEntity {
    @MainActor
    var launchAgentTarget: RunnerLaunchAgentTarget? {
        guard !isImportedLocal, executionMode != .direct, executionMode != .external,
              let rootDirectoryPath, rootDirectoryPath.hasPrefix("/"), !serviceLabel.isEmpty else { return nil }
        let label = serviceLabel == AppIdentity.serviceLabelPrefix + name ? RunnerServiceLabel.forRunner(named: name) : serviceLabel
        return .init(name: name, rootDirectory: URL(filePath: rootDirectoryPath), label: label)
    }
}

struct RunnerLaunchAgentPanel: View {
    private enum Action: String {
        case refresh, load, stop, restart

        var auditTitle: String {
            switch self {
            case .refresh: ""
            case .load: "LaunchAgent Loaded"
            case .stop: "LaunchAgent Stopped"
            case .restart: "LaunchAgent Restarted"
            }
        }
    }

    @Environment(\.locale) private var locale
    @Environment(\.modelContext) private var context
    @State private var diagnostic: RunnerLaunchAgentDiagnostic?
    @State private var runtime: RunnerLaunchAgentRuntime?
    @Query(filter: #Predicate<GitHubAccountEntity> { $0.isActive }) private var accounts: [GitHubAccountEntity]
    @State private var operation: Task<Void, Never>?
    /// A started change goes on when this view closes. Only a refresh may be cancelled.
    @State private var isChanging = false
    @State private var wasChecked = false
    @State private var message: String.LocalizationValue?
    @State private var expanded = false

    let runnerID: UUID
    let target: RunnerLaunchAgentTarget
    let inspector: RunnerLaunchAgentInspector

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(target.label)
                .font(.callout.monospaced())
                .foregroundStyle(OctoTheme.secondaryText)
                .textSelection(.enabled)
            Text(AppLocalization.string(runtimeLabel, locale: locale))
                .font(.callout.weight(.semibold))
            if runtime == .unloaded, diagnostic?.definition == .verified {
                Text("The runner takes no jobs until you load the service or sign in to macOS again.", bundle: .module)
                    .foregroundStyle(OctoTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if case let .running(pid, startedAt) = runtime {
                LabeledContent(AppLocalization.string("Service PID", locale: locale), value: String(pid))
                if let startedAt {
                    LabeledContent(AppLocalization.string("Uptime", locale: locale)) {
                        Text(startedAt, style: .timer).monospacedDigit()
                    }
                }
            }

            if let diagnostic {
                Text(AppLocalization.string(definitionLabel(diagnostic.definition), locale: locale))
                    .foregroundStyle(diagnostic.definition == .verified ? OctoTheme.onlineGreen : OctoTheme.secondaryText)
                if let xml = diagnostic.xml {
                    DisclosureGroup(AppLocalization.string("View launchd plist", locale: locale), isExpanded: $expanded) {
                        ScrollView([.horizontal, .vertical]) {
                            Text(verbatim: xml)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(height: 175)
                        .background(OctoTheme.surfaceLow, in: .rect(cornerRadius: 6))
                    }
                    .accessibilityHint(Text("Shows the installed plist as read-only XML.", bundle: .module))
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
            .buttonStyle(.bordered)
            .disabled(operation != nil)

            if let message {
                Text(AppLocalization.string(message, locale: locale))
                    .foregroundStyle(OctoTheme.warningOrange)
                    .textSelection(.enabled)
            }
        }
        .announces(message.map { AppLocalization.string($0, locale: locale) } ?? (wasChecked ? AppLocalization.string(runtimeLabel, locale: locale) : nil))
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: target) { await refresh() }
        .onDisappear {
            guard !isChanging else { return }
            operation?.cancel()
            operation = nil
        }
    }

    @ViewBuilder private var buttons: some View {
        Button(AppLocalization.string("Refresh service status", locale: locale), systemImage: "arrow.clockwise") {
            run(.refresh)
        }
        .accessibilityHint(Text("Checks the installed definition and the current launchd service.", bundle: .module))
        if runtime == .unloaded, diagnostic?.definition == .verified {
            Button(AppLocalization.string("Load service", locale: locale), systemImage: "play.circle") {
                run(.load)
            }
            .accessibilityHint(Text("Loads the verified definition for the unloaded service.", bundle: .module))
        }
        if isLoaded, diagnostic?.definition == .verified {
            Button(AppLocalization.string("Stop service", locale: locale), systemImage: "stop.circle") { run(.stop) }
                .accessibilityHint(Text("Stops the runner when it is idle. Its configuration and GitHub registration stay.", bundle: .module))
            Button(AppLocalization.string("Restart service", locale: locale), systemImage: "arrow.trianglehead.2.clockwise") { run(.restart) }
                .accessibilityHint(Text("Restarts the runner when it is idle.", bundle: .module))
        }
    }

    private var isLoaded: Bool {
        switch runtime {
        case .loaded, .running: true
        case .none, .unloaded, .unverified: false
        }
    }

    private var runtimeLabel: String.LocalizationValue {
        switch runtime {
        case .none: wasChecked ? "Service status unavailable" : "Checking service status…"
        case .unloaded: "Service unloaded"
        case .loaded: "Service loaded and stopped"
        case .unverified: "Service identity unverified"
        case .running: "Service running"
        }
    }

    private func definitionLabel(_ definition: RunnerLaunchAgentDefinition) -> String.LocalizationValue {
        switch definition {
        case .missing: "Installed plist not found"
        case .invalid: "Installed plist has invalid syntax"
        case .unverified: "Installed plist could not be verified"
        case .verified: "Verified plist syntax and ownership"
        }
    }

    private func refresh() async {
        defer { if !Task.isCancelled { wasChecked = true } }
        do {
            let next = try await inspector.inspect(target)
            guard !Task.isCancelled else { return }
            diagnostic = next
            let service = try await inspector.runtime(target)
            guard !Task.isCancelled else { return }
            runtime = service
        } catch {
            guard !Task.isCancelled else { return }
            runtime = nil
        }
    }

    private func run(_ action: Action) {
        guard operation == nil else { return }
        message = nil
        isChanging = action != .refresh
        operation = Task {
            defer {
                if !Task.isCancelled {
                    operation = nil
                    isChanging = false
                }
            }
            if action != .refresh {
                do {
                    switch action {
                    case .refresh: break
                    case .load: try await inspector.loadDefinition(target)
                    case .stop: try await serviceControl().stopWhenIdle()
                    case .restart: try await serviceControl().restartWhenIdle()
                    }
                    guard !Task.isCancelled else { return }
                    AuditLogRecorder.record(in: context, category: .runnerLifecycle,
                        title: action.auditTitle, summary: "\(target.name) (\(runnerID.uuidString))",
                        targetRunnerName: target.name)
                } catch {
                    guard !Task.isCancelled else { return }
                    message = Self.message(for: error, action: action)
                    AuditLogRecorder.record(in: context, category: .runnerLifecycle, severity: .warning,
                        title: "Runner Control Failed", summary: "\(target.name) (\(runnerID.uuidString)): \(action.rawValue)",
                        targetRunnerName: target.name)
                }
            }
            await refresh()
        }
    }

    private func serviceControl() throws -> RunnerServiceControl {
        let id = runnerID
        guard let runner = try context.fetch(FetchDescriptor<RunnerEntity>(predicate: #Predicate { $0.id == id })).first else {
            throw RunnerSupervisionError.notManaged
        }
        let operations = RunnerRemovalOperations(runner: runner, account: accounts.first, context: context,
            supervisor: inspector.supervisor, launchAgents: inspector)
        return RunnerServiceControl(review: operations.reviewServiceStop, stop: operations.stopReviewedService,
            load: { try await inspector.loadDefinition(target) })
    }

    private static func message(for error: any Error, action: Action) -> String.LocalizationValue {
        switch error {
        case RunnerSupervisionError.runnerBusy: "The runner is processing a job. Try again when it has finished."
        case RunnerSupervisionError.activityUnknown: "The runner status has not been confirmed. Try again shortly."
        case is RunnerServiceControl.StartFailed: "The service was stopped but could not be started again. Choose Load service."
        default: action == .load ? "The service could not be loaded. Check its current status."
            : "The service could not be stopped. Check its current status."
        }
    }
}
