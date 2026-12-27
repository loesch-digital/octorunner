import DesignSystem
import SwiftUI

struct RunnerRemovalPaths {
    let root: String
    let work: String
    var rootBytes: Int64?
    var workBytes: Int64?
}

struct RunnerRemovalDialog: View {
    @Environment(\.locale) private var locale

    let name: String
    let scope: String
    let paths: RunnerRemovalPaths?
    let available: Set<RunnerRemovalAction>
    let selection: Set<RunnerRemovalAction>
    let activity: RunnerRemovalActivity
    let loading: Bool
    let applying: Bool
    let completed: Set<RunnerRemovalAction>
    let failure: String?
    let toggle: (RunnerRemovalAction, Bool) -> Void
    let cancel: () -> Void
    let confirm: () -> Void
    var checkAgain: () -> Void = {}

    private var pending: Set<RunnerRemovalAction> { selection.subtracting(completed) }
    private var warnsAboutActivity: Bool { !pending.isEmpty && activity.requiresConfirmation }
    /// The service and the registration are never removed while a job cannot be ruled out, so do not offer it.
    private var needsNewCheck: Bool { Self.needsNewCheck(activity: activity, pending: pending) }

    static func needsNewCheck(activity: RunnerRemovalActivity, pending: Set<RunnerRemovalAction>) -> Bool {
        activity == .unknown && !pending.isDisjoint(with: [.service, .github])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                ForEach(RunnerRemovalAction.allCases, id: \.self) { action in
                    if available.contains(action) {
                        Toggle(isOn: Binding(get: { selection.contains(action) }, set: { toggle(action, $0) })) {
                            Text(text(label(action)))
                        }
                        .toggleStyle(.checkbox)
                        .disabled(applying || completed.contains(action))
                    }
                }
                if let paths {
                    path("Runner installation", value: paths.root, bytes: paths.rootBytes)
                    path("Job working directory", value: paths.work, bytes: paths.workBytes)
                }
                if pending.isEmpty && completed.isEmpty {
                    Text(text("Only the OctoRunner list entry will be removed."))
                        .font(.callout)
                        .foregroundStyle(OctoTheme.secondaryText)
                }
            }
            if warnsAboutActivity { activityWarning }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(OctoTheme.errorRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            footer
        }
        .announces(failure)
        .padding(20)
        .frame(width: 520, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "trash")
                .font(.title2)
                .foregroundStyle(OctoTheme.secondaryText)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(text("Remove Runner")).font(.headline).accessibilityAddTraits(.isHeader)
                Text(name).font(.body.weight(.medium)).textSelection(.enabled)
                Text(scope).font(.caption).foregroundStyle(OctoTheme.secondaryText).textSelection(.enabled)
            }
        }
    }

    private func path(_ title: String.LocalizationValue, value: String, bytes: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(text(title)).foregroundStyle(OctoTheme.secondaryText)
                if let bytes {
                    Text(bytes.formatted(.byteCount(style: .file).locale(locale))).monospacedDigit()
                }
            }
            Text(value)
                .font(.caption.monospaced())
                .lineLimit(2)
                .truncationMode(.middle)
                .help(value)
                .textSelection(.enabled)
        }
        .font(.caption)
        .padding(.leading, 19)
    }

    private var activityWarning: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(text(activity == .unknown ? "Runner activity could not be verified" : "Jobs are still running on this runner"),
                systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Text(text(activity == .unknown
                ? "OctoRunner could not check whether a job is running. Check again before you remove the service or the registration."
                : "Continuing may interrupt the jobs assigned to this runner."))
                .font(.callout)
            if case .busy(let jobs, _) = activity, !jobs.isEmpty {
                if jobs.count <= 3 {
                    jobRows(jobs)
                } else {
                    ScrollView { jobRows(jobs) }.frame(height: 110)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.orange.opacity(0.25)) }
    }

    private func jobRows(_ jobs: [RunnerRemovalJob]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(jobs) { job in
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.name).font(.callout.weight(.medium))
                    Text([job.repository, job.workflow].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(OctoTheme.secondaryText)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var footer: some View {
        HStack {
            if loading || applying {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(text(loading ? "Checking runner activity…" : "Removing runner…"))
            }
            Spacer()
            Button(text(warnsAboutActivity ? "Back" : "Cancel"), role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
                .disabled(applying)
            if needsNewCheck {
                Button(text("Check Again"), action: checkAgain)
                    .buttonStyle(.borderedProminent)
                    .disabled(applying || loading)
            } else {
                Button(text(confirmTitle), role: .destructive, action: confirm)
                    .buttonStyle(.borderedProminent)
                    .tint(warnsAboutActivity ? .red : .accentColor)
                    .disabled(applying || (loading && !pending.isEmpty))
            }
        }
    }

    private var confirmTitle: String.LocalizationValue {
        guard warnsAboutActivity else { return "Remove Runner" }
        return activity == .unknown ? "Remove Anyway" : "Interrupt Jobs and Remove Runner"
    }

    private func label(_ action: RunnerRemovalAction) -> String.LocalizationValue {
        let done = completed.contains(action)
        switch action {
        case .service: return done ? "Local service removed" : "Stop and remove the local service"
        case .github: return done ? "GitHub registration removed" : "Remove the registration on GitHub"
        case .files: return done ? "Local folders moved to Trash" : "Move local folders to Trash"
        }
    }

    private func text(_ key: String.LocalizationValue) -> String {
        AppLocalization.string(key, locale: locale)
    }
}
