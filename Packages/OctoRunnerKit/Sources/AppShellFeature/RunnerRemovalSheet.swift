import RunnerEngine
import SwiftUI
import TelemetryKit

struct RunnerRemovalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var operations: RunnerRemovalOperations
    @State private var workflow: RunnerRemovalWorkflow
    @State private var selection: Set<RunnerRemovalAction>
    @State private var available: Set<RunnerRemovalAction>
    @State private var paths: RunnerRemovalPaths?
    @State private var activity = RunnerRemovalActivity.unknown
    @State private var loading = true
    @State private var applying = false
    @State private var failure: String?
    @State private var submitTask: Task<Void, Never>?

    init(operations: RunnerRemovalOperations) {
        _operations = State(initialValue: operations)
        let defaults: Set<RunnerRemovalAction> = Set([
            operations.serviceAvailable ? .service : nil,
            operations.githubAvailable ? .github : nil
        ].compactMap { $0 })
        _selection = State(initialValue: defaults)
        _available = State(initialValue: defaults)
        _workflow = State(initialValue: RunnerRemovalWorkflow(
            activity: { try await operations.activity() },
            validate: { try await operations.validate($0) },
            perform: { try await operations.perform($0, reviewed: $1) },
            removeEntry: { try await operations.removeEntry() }
        ))
    }

    var body: some View {
        RunnerRemovalDialog(name: operations.name, scope: displayScope, paths: paths, available: available,
            selection: selection, activity: activity, loading: loading, applying: applying,
            completed: workflow.completed, failure: failure, toggle: setSelected, cancel: { dismiss() }, confirm: submit, checkAgain: checkAgain)
        .interactiveDismissDisabled(applying)
        .task {
            async let reviewedActivity = try? operations.activity()
            let verified = await inspectPaths()
            activity = await reviewedActivity ?? .unknown
            loading = false
            if let verified { await measurePaths(verified) }
        }
    }

    private var displayScope: String {
        operations.scope.hasPrefix("https://github.com/")
            ? String(operations.scope.dropFirst("https://github.com/".count))
            : operations.scope
    }

    private func setSelected(_ action: RunnerRemovalAction, selected: Bool) {
        guard !applying, !workflow.completed.contains(action) else { return }
        if selected { selection.insert(action) }
        else { selection.remove(action) }
    }

    private func checkAgain() {
        guard !loading, !applying else { return }
        loading = true
        failure = nil
        Task {
            activity = await (try? operations.activity()) ?? .unknown
            loading = false
        }
    }

    private func inspectPaths() async -> RunnerRemovalStorage.Paths? {
        if let root = operations.root, !operations.workPath.isEmpty {
            paths = .init(root: root.path(percentEncoded: false), work: operations.workPath)
        }
        guard let reviewed = await operations.inspectStorage(), !Task.isCancelled else { return nil }
        available.insert(.files)
        return reviewed
    }

    private func measurePaths(_ reviewed: RunnerRemovalStorage.Paths) async {
        let root = reviewed.root.path(percentEncoded: false)
        let work = reviewed.work.path(percentEncoded: false)
        let measurer = RunnerWorkFolderMeasurer()
        async let workBytes = try? measurer.measure(path: work)
        async let rootBytes = try? measurer.measure(path: root, excluding: work)
        let result = await RunnerRemovalPaths(root: root, work: work, rootBytes: rootBytes, workBytes: workBytes)
        guard !Task.isCancelled else { return }
        paths = result
    }

    private func submit() {
        guard submitTask == nil else { return }
        applying = true
        failure = nil
        submitTask = Task { @MainActor in
            defer { applying = false; submitTask = nil }
            do {
                switch try await workflow.execute(selection, confirmed: activity) {
                case .complete: dismiss()
                case .review(let fresh): activity = fresh
                }
            } catch {
                failure = message(for: error)
            }
            await operations.releaseReservation()
        }
    }

    private func message(for error: any Error) -> String {
        let key: String.LocalizationValue
        switch error {
        case RunnerRemovalError.targetChanged, RunnerMigrationError.sourceChanged:
            key = "This runner has changed. Close the dialog and review it again."
        case RunnerRemovalError.githubAccountChanged:
            key = "The active GitHub account has changed. Review the runner with that account before removing it."
        case RunnerRemovalError.githubStatusUnavailable:
            key = "GitHub could not verify this runner. Check the account and runner permissions and try again."
        case RunnerSupervisionError.activityUnknown:
            key = "OctoRunner could not check whether a job is running. Try again shortly."
        case RunnerRemovalError.jobIdentityUnavailable:
            key = "The running job could not be verified. Wait for it to finish and try again."
        case RunnerRemovalError.directServiceRunning:
            key = "Select the local service option or stop this runner before removing it."
        case RunnerRemovalError.serviceStillInstalled:
            key = "Stop and remove the local service before moving its folders to Trash."
        case RunnerSupervisionError.alreadyRunning:
            key = "This runner is still active from an earlier OctoRunner session. Stop it in the runner settings, then try again."
        case RunnerSupervisionError.notManaged:
            key = "OctoRunner could not verify ownership of this runner’s service or folders."
        case RunnerSupervisionError.operationInProgress:
            key = "This runner is still starting or running. Stop it and try again."
        case RunnerRemovalStorageError.restoreFailed(let url):
            key = "The folders could not be moved to Trash. A folder is still at \(url.path(percentEncoded: false))."
        default:
            return AppErrorMessage.failure(error).localized(locale: locale)
        }
        return AppLocalization.string(key, locale: locale)
    }
}
