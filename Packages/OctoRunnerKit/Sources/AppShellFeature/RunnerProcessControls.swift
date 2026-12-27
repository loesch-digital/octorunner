import CoreModels
import DesignSystem
import RunnerEngine
import SwiftData
import SwiftUI

enum RunnerProcessControlAction: String, Identifiable {
    case start, drain, cancelDrain, restart, forceStop, cancelRestart, releaseQuarantine, stopLeftover

    var id: Self { self }

    static func available(phase: RunnerRuntimePhase, activity: RunnerActivity, leftover: RunnerActivity? = nil) -> [Self] {
        if let leftover { return leftover == .idle ? [.stopLeftover] : [] }
        return switch phase {
        case .stopped, .faulted: [.start]
        case .running: activity == .idle ? [.drain, .restart] : [.drain]
        case .drainTimedOut: [.drain, .forceStop]
        case .waitingToRestart, .waitingForPower, .waitingForCapacity: [.cancelRestart]
        case .quarantined: [.releaseQuarantine]
        case .draining: [.cancelDrain]
        case .starting, .stopping: []
        }
    }

    var title: String.LocalizationValue {
        switch self {
        case .start: "Start runner"
        case .drain: "Stop after current job"
        case .cancelDrain: "Keep runner active"
        case .stopLeftover: "Stop left-over runner"
        case .restart: "Restart runner"
        case .forceStop: "Force stop"
        case .cancelRestart: "Cancel pending start"
        case .releaseQuarantine: "Release and start runner"
        }
    }

    var hint: String.LocalizationValue {
        switch self {
        case .start: "Starts the runner under OctoRunner’s supervision."
        case .drain: "Stops the runner after a recent check confirms it is idle."
        case .cancelDrain: "Cancels the planned stop."
        case .stopLeftover: "Ends the idle runner process of an earlier OctoRunner session."
        case .restart: "Restarts an idle runner."
        case .forceStop: "May cancel a running job. Requires confirmation."
        case .cancelRestart: "Keeps the runner stopped."
        case .releaseQuarantine: "Clears the failure count and starts the runner."
        }
    }
}

struct RunnerProcessControls: View {
    @Environment(\.locale) private var locale
    @Environment(\.modelContext) private var context
    @State private var snapshot: RunnerRuntimeSnapshot?
    @State private var leftover: RunnerActivity?
    @State private var operation: Task<Void, Never>?
    @State private var message: String.LocalizationValue?
    @State private var confirmForce = false
    @State private var forceGeneration: UUID?

    let configuration: ManagedRunnerConfiguration
    let supervisor: RunnerSupervisorActor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AppLocalization.string("Directly managed by OctoRunner", locale: locale))
                .font(.subheadline.weight(.semibold))
            if let snapshot, let pid = snapshot.pid, let startedAt = snapshot.startedAt {
                HStack {
                    Text(AppLocalization.string("Process group PID: \(String(pid))", locale: locale))
                    Spacer()
                    Text(AppLocalization.string("Uptime", locale: locale))
                    Text(startedAt, style: .timer).monospacedDigit()
                }
                .foregroundStyle(OctoTheme.secondaryText)
            }
            if let leftover {
                Text(AppLocalization.string(leftover == .busy
                    ? "An earlier OctoRunner session started this runner. It is processing a job and can be stopped after that."
                    : "An earlier OctoRunner session started this runner, and it is still active. Stop it, then start it again to control it here.",
                    locale: locale))
                    .foregroundStyle(OctoTheme.warningOrange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if snapshot?.phase == .draining {
                Text(AppLocalization.string("Waiting for the runner to become idle.", locale: locale))
                    .foregroundStyle(OctoTheme.secondaryText)
            } else if snapshot?.phase == .drainTimedOut {
                Text(AppLocalization.string("The wait ended. The runner is still active.", locale: locale))
                    .foregroundStyle(OctoTheme.warningOrange)
            } else if snapshot?.phase == .waitingToRestart {
                Text(AppLocalization.string("An automatic restart is scheduled.", locale: locale))
                    .foregroundStyle(OctoTheme.warningOrange)
            } else if snapshot?.phase == .waitingForPower {
                Text(AppLocalization.string("Start is deferred until Low Power Mode ends.", locale: locale))
                    .foregroundStyle(OctoTheme.warningOrange)
            } else if snapshot?.phase == .waitingForCapacity {
                Text(AppLocalization.string("Waiting for a free runner slot.", locale: locale))
                    .foregroundStyle(OctoTheme.warningOrange)
            } else if snapshot?.phase == .quarantined {
                Text(AppLocalization.string("Quarantined after repeated process failures.", locale: locale))
                    .foregroundStyle(OctoTheme.warningOrange)
            } else if snapshot?.phase == .faulted {
                Text(AppLocalization.string(snapshot?.lastExitStatus.map {
                    $0 == 0 ? "The runner ended unexpectedly." : "Runner exit status: \(String($0))"
                } ?? "The runner could not start.", locale: locale))
                .foregroundStyle(OctoTheme.warningOrange)
                .textSelection(.enabled)
            }
            HStack {
                ForEach(RunnerProcessControlAction.available(phase: snapshot?.phase ?? .stopped,
                    activity: snapshot?.activity ?? .unknown, leftover: leftover)) { action in
                    let title = AppLocalization.string(action.title, locale: locale)
                    Button(title, role: action == .forceStop ? .destructive : nil) {
                        if action == .forceStop {
                            forceGeneration = snapshot?.generation
                            confirmForce = forceGeneration != nil
                        }
                        else { perform(action) }
                    }
                    .accessibilityLabel(title)
                    .accessibilityHint(AppLocalization.string(action.hint, locale: locale))
                }
            }
            .buttonStyle(.bordered)
            .disabled(operation != nil)
            if let message {
                Text(AppLocalization.string(message, locale: locale))
                    .foregroundStyle(OctoTheme.warningOrange)
                    .textSelection(.enabled)
            }
        }
        .font(.callout)
        .confirmationDialog(AppLocalization.string("Force stop this runner?", locale: locale), isPresented: $confirmForce,
            titleVisibility: .visible) {
            Button(AppLocalization.string("Force stop", locale: locale), role: .destructive) { perform(.forceStop) }
            Button(AppLocalization.string("Cancel", locale: locale), role: .cancel) {}
        } message: {
            Text(AppLocalization.string("May cancel a running job. Requires confirmation.", locale: locale))
        }
        .task(id: configuration.runnerID) {
            while !Task.isCancelled {
                let next = await supervisor.snapshot(runnerID: configuration.runnerID)
                guard !Task.isCancelled else { return }
                snapshot = next
                leftover = next?.pid == nil ? try? await supervisor.leftoverActivity(of: configuration) : nil
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func perform(_ action: RunnerProcessControlAction) {
        guard operation == nil else { return }
        let id = configuration.runnerID
        let expectedGeneration = forceGeneration
        let pendingGeneration = snapshot?.generation
        message = nil
        // An accepted action finishes and is recorded even when this view closes meanwhile.
        operation = Task {
            defer { operation = nil }
            do {
                switch action {
                case .start, .releaseQuarantine:
                    try await supervisor.configure(configuration)
                    try await supervisor.start(runnerID: id)
                case .drain:
                    try await supervisor.requestDrain(runnerID: id)
                case .cancelDrain:
                    guard let pendingGeneration else { return }
                    try await supervisor.cancelDrain(runnerID: id, expectedGeneration: pendingGeneration)
                case .stopLeftover:
                    try await supervisor.stopLeftover(of: configuration)
                    leftover = nil
                case .restart:
                    try await supervisor.restart(runnerID: id)
                case .forceStop:
                    guard let expectedGeneration else { return }
                    try await supervisor.forceStop(runnerID: id, expectedGeneration: expectedGeneration)
                case .cancelRestart:
                    guard let pendingGeneration else { return }
                    try await supervisor.cancelPendingStart(runnerID: id, expectedGeneration: pendingGeneration)
                }
                let next = await supervisor.snapshot(runnerID: id)
                snapshot = next
                AuditLogRecorder.record(in: context, category: .runnerLifecycle,
                    title: "Runner Control",
                    summary: "\(configuration.name) (\(id.uuidString)): \(action.rawValue) → \(next?.phase.rawValue ?? "unknown")",
                    targetRunnerName: configuration.name)
            } catch is CancellationError {
                return
            } catch {
                message = switch error as? RunnerSupervisionError {
                case .runnerBusy: "The runner is processing a job."
                case .activityUnknown: "The runner status has not been confirmed. Try again shortly."
                case .operationInProgress: "Another runner action is in progress."
                case .alreadyRunning: "Another process already runs this runner."
                case .notManaged: "This runner could not be verified for direct control."
                default: "The runner action could not be completed."
                }
                AuditLogRecorder.record(in: context, category: .runnerLifecycle, severity: .warning,
                    title: "Runner Control Failed",
                    summary: "\(configuration.name) (\(id.uuidString)): \(action.rawValue)",
                    targetRunnerName: configuration.name)
            }
        }
    }
}
