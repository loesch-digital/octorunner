import CoreModels
import DesignSystem
import SwiftUI

struct JobFailureNotice: View {
    @Environment(AppPreferencesStore.self) private var preferences: AppPreferencesStore?
    @Environment(\.locale) private var locale
    @State private var isShowingReview = false
    let results: LocalJobResults

    var body: some View {
        Group {
            if isShowingReview || !results.unreviewedFailures.isEmpty {
                notice
            }
        }
        .sheet(isPresented: $isShowingReview) {
            JobFailureReviewSheet(failures: results.unreviewedFailures) { entry in
                preferences?.reviewedJobFailures.insert(LocalJobResults.reviewKey(entry))
            }
        }
    }

    private var notice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Job results", bundle: .module).font(.caption.bold())
            Label(Self.title(results.unreviewedFailures.count, locale: locale), systemImage: "xmark.circle.fill")
                .foregroundStyle(OctoTheme.errorRed).font(.caption)
            Text("From loaded GitHub history; runner availability is separate.", bundle: .module)
                .font(.caption).foregroundStyle(OctoTheme.secondaryText)
            Button {
                isShowingReview = true
            } label: {
                Text("Review failed jobs", bundle: .module)
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(OctoTheme.surface, in: .rect(cornerRadius: 8))
    }

    static func title(_ count: Int, locale: Locale) -> String {
        if count == 1 { return AppLocalization.string("1 unreviewed failed job", locale: locale) }
        return String(format: AppLocalization.string("%lld unreviewed failed jobs", locale: locale), locale: locale, Int64(count))
    }
}
