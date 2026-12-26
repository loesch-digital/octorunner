import DesignSystem
import SwiftUI

struct DashboardStatusBanner: View {
    @Environment(\.locale) private var locale
    let message: String
    let isError: Bool
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                .foregroundStyle(isError ? OctoTheme.errorRed : OctoTheme.onlineGreen)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                // Not `fixedSize`: the split view also measures its smallest width, and the height of a text that is
                // one letter wide would push the content out of the window.
                .lineLimit(3)
                .help(message)
            Spacer()
            Button(AppLocalization.string("Dismiss", locale: locale), systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(10)
        .background(OctoTheme.surface, in: .rect(cornerRadius: 8))
    }
}
