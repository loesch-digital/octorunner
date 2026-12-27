import DesignSystem
import SwiftUI

/// Shown before runners are created for repositories where strangers may open pull requests.
struct PublicRepositoryWarning: View {
    @Environment(\.locale) private var locale
    let publicNames: [String]
    let unknownNames: [String]

    var body: some View {
        if !publicNames.isEmpty || !unknownNames.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(OctoTheme.warningOrange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.summary(publicNames: publicNames, unknownNames: unknownNames, locale: locale))
                        .fontWeight(.semibold)
                        .foregroundStyle(OctoTheme.warningOrange)
                    Text("Anyone can open a pull request for a public repository. Its workflow can then run code on this Mac with your user account and read your files. GitHub advises against self-hosted runners for public repositories.", bundle: .module)
                    Link(destination: URL(string: "https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners")!) {
                        Text("Security advice from GitHub", bundle: .module)
                    }
                    .foregroundStyle(OctoTheme.accentBlue)
                    .accessibilityHint(Text("Opens the official documentation in your browser", bundle: .module))
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OctoTheme.surfaceLowest, in: .rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(OctoTheme.warningOrange, lineWidth: 1) }
            .accessibilityElement(children: .contain)
        }
    }

    static func summary(publicNames: [String], unknownNames: [String], locale: Locale) -> String {
        var lines: [String] = []
        if !publicNames.isEmpty { lines.append(AppLocalization.string("Public: \(shortened(publicNames))", locale: locale)) }
        if !unknownNames.isEmpty {
            lines.append(AppLocalization.string("Not in your list, so possibly public: \(shortened(unknownNames))", locale: locale))
        }
        return lines.joined(separator: "\n")
    }

    private static func shortened(_ names: [String]) -> String {
        names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " +\(names.count - 3)" : "")
    }
}
