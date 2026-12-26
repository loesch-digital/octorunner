import CoreModels
import DesignSystem
import SwiftUI

struct JobFailureReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    let failures: [WorkflowHistoryEntry]
    let review: (WorkflowHistoryEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Failed jobs", bundle: .module).font(.title2.bold())
                Text(JobFailureNotice.title(failures.count, locale: locale)).foregroundStyle(OctoTheme.secondaryText)
            }
            .accessibilityAddTraits(.isHeader)

            Divider()

            if failures.isEmpty {
                ContentUnavailableView {
                    Label { Text("All job failures reviewed", bundle: .module) } icon: { Image(systemName: "checkmark.circle") }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 320)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(failures) { entry in
                            failureRow(entry)
                            Divider()
                        }
                    }
                }
                .frame(height: 320)
                .accessibilityIdentifier("JobFailureReviewList")
            }

            Divider()

            HStack {
                Spacer()
                Button { dismiss() } label: { Text("Close", bundle: .module) }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 580)
    }

    private func failureRow(_ entry: WorkflowHistoryEntry) -> some View {
        let title = entry.jobName ?? entry.workflowName
        let presentation = WorkflowHistoryPresentation(entry: entry, locale: locale)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: presentation.symbol)
                .foregroundStyle(OctoTheme.errorRed)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text("\(entry.workflowName) · \(entry.repository)")
                    .font(.subheadline)
                    .foregroundStyle(OctoTheme.secondaryText)
                if let step = entry.steps?.first(where: { WorkflowStepPresentation(step: $0, locale: locale).symbol == "xmark.circle.fill" }) {
                    Text("Failed step: \(step.name)", bundle: .module).font(.caption)
                } else {
                    Text(presentation.status).font(.caption)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let runner = entry.runnerName { Text(runner) }
                    if let completed = entry.completedAt {
                        Text(completed, format: .dateTime.day().month().hour().minute())
                    }
                }
                .font(.caption)
                .foregroundStyle(OctoTheme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            Button { review(entry) } label: { Text("Mark as reviewed", bundle: .module) }
                .buttonStyle(.bordered)
                .accessibilityLabel(Text("Mark \(title) as reviewed", bundle: .module))
                .accessibilityIdentifier("ReviewJobFailure-\(entry.githubJobID ?? 0)")
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
    }
}
