import CoreModels
import SwiftUI

public struct RunnerStatusBadge: View {
    @Environment(\.locale) private var locale
    private let status: RunnerStatus

    public init(status: RunnerStatus) {
        self.status = status
    }

    public var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(OctoTheme.statusColor(for: status))
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)

            Text(status.localizedBadgeTitle(locale: locale))
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(OctoTheme.statusColor(for: status))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            OctoTheme.statusColor(for: status).opacity(OctoTheme.badgeTintOpacity),
            in: .capsule
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Runner Status", bundle: .module))
        .accessibilityValue(status.localizedBadgeTitle(locale: locale))
    }
}
