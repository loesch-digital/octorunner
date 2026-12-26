import CoreModels
import DesignSystem
import GitHubAPI
import SwiftData
import SwiftUI

public struct OAuthDeviceFlowSheet: View {
    @Environment(\.locale) private var locale
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: OAuthDeviceFlowViewModel

    public init(viewModel: OAuthDeviceFlowViewModel = OAuthDeviceFlowViewModel()) {
        _viewModel = State(initialValue: viewModel)
    }

    public var body: some View {
        VStack(spacing: 0) {
            sheetHeaderBar
            Divider()
            mainContentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            sheetFooterBar
        }
        .frame(width: 580, height: 500)
        .background(OctoTheme.surface)
        .onDisappear {
            viewModel.cancelFlow()
        }
    }

    private var sheetHeaderBar: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "terminal.fill")
                    .foregroundStyle(OctoTheme.accentBlue)
                Text(AppLocalization.string("OctoRunner — GitHub Authentication", locale: locale))
                    .font(.system(size: 13, weight: .semibold))
            }
            Spacer()
            Button(AppLocalization.string("Close", locale: locale), systemImage: "xmark.circle.fill") {
                viewModel.cancelFlow()
                dismiss()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(OctoTheme.secondaryText)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(OctoTheme.surfaceHigh)
    }

    @ViewBuilder
    private var mainContentArea: some View {
        switch viewModel.state {
        case .initial, .requestingDeviceCode:
            initialStateView
        case .polling(let response):
            pollingStateView(response)
        case .authenticated(let session):
            successStateView(session)
        }
    }

    // MARK: - State A: Initial

    private var initialStateView: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "infinity.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 58, height: 58)
                    .foregroundStyle(OctoTheme.accentBlue)
                    .padding(8)
                    .background(OctoTheme.surfaceHighest, in: .rect(cornerRadius: 16))

                HStack(spacing: 4) {
                    Circle()
                        .fill(OctoTheme.onlineGreen)
                        .frame(width: 6, height: 6)
                    Text(AppLocalization.string("READY", locale: locale))
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(OctoTheme.surfaceHigh, in: .capsule)
                .offset(x: 8, y: 4)
            }

            VStack(spacing: 4) {
                Text("OctoRunner")
                    .font(.system(size: 21, weight: .bold))
                Text(AppLocalization.string("FOR GITHUB ACTIONS", locale: locale))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OctoTheme.accentBlue)
                Text(AppLocalization.string("Manage your local macOS runners securely with native background persistence.", locale: locale))
                    .font(.system(size: 12))
                    .foregroundStyle(OctoTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }

            if let errorMessage = viewModel.errorMessage {
                Label(errorMessage.localized(locale: locale), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(OctoTheme.errorRed)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(OctoTheme.errorRed.opacity(0.14), in: .rect(cornerRadius: 6))
            }

            Button {
                Task { await viewModel.startDeviceFlow(modelContext: modelContext) }
            } label: {
                HStack(spacing: 8) {
                    if viewModel.state == .requestingDeviceCode {
                        ProgressView()
                            .controlSize(.small)
                        Text(AppLocalization.string("Requesting Device Code & Opening Browser...", locale: locale))
                    } else {
                        Image(systemName: "person.badge.key.fill")
                        Text(AppLocalization.string("Sign in with GitHub (OAuth Device Flow)", locale: locale))
                        Image(systemName: "arrow.up.right.square")
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: 440, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .tint(OctoTheme.accentFill)
            .disabled(viewModel.state == .requestingDeviceCode)

            HStack {
                Rectangle().fill(OctoTheme.outlineVariant.opacity(0.4)).frame(height: 1)
                Text(AppLocalization.string("OR", locale: locale))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OctoTheme.secondaryText)
                Rectangle().fill(OctoTheme.outlineVariant.opacity(0.4)).frame(height: 1)
            }
            .frame(maxWidth: 440)

            patInputCard
                .frame(maxWidth: 440)

            HStack(spacing: 5) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(OctoTheme.onlineGreen)
                Text(AppLocalization.string("OAuth: repo and admin:org for runner management. Fine-grained PATs can limit access to selected repositories. Stored in macOS Keychain.", locale: locale))
                    .font(.system(size: 10))
                    .foregroundStyle(OctoTheme.secondaryText)
            }
        }
        .padding(24)
    }

    private var patInputCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(AppLocalization.string("Or enter a Personal Access Token (PAT) manually", locale: locale), systemImage: "key.fill")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Link(AppLocalization.string("Create Token ↗", locale: locale), destination: URL(string: "https://github.com/settings/tokens")!)
                    .font(.system(size: 10, design: .monospaced))
            }

            HStack(spacing: 8) {
                Group {
                    if viewModel.isPATVisible {
                        TextField("ghp_••••••••••••••••••••••••••••••••", text: $viewModel.patInput)
                    } else {
                        SecureField("ghp_••••••••••••••••••••••••••••••••", text: $viewModel.patInput)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))

                Button(
                    viewModel.isPATVisible ? AppLocalization.string("Hide Token", locale: locale) : AppLocalization.string("Show Token", locale: locale),
                    systemImage: viewModel.isPATVisible ? "eye.slash" : "eye"
                ) {
                    viewModel.isPATVisible.toggle()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)

                Button {
                    Task { await viewModel.validatePersonalAccessToken(modelContext: modelContext) }
                } label: {
                    HStack(spacing: 5) {
                        if viewModel.isValidatingPAT {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.seal.fill")
                        }
                        Text(AppLocalization.string("Validate & Connect", locale: locale))
                    }
                    .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.patInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isValidatingPAT)
            }
        }
        .padding(12)
        .background(OctoTheme.surfaceLow, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(OctoTheme.outlineVariant.opacity(0.45), lineWidth: 1)
        }
    }

    // MARK: - State B/C: Unified Device Code Display + Live Polling

    private func pollingStateView(_ response: GitHubDeviceCodeResponse) -> some View {
        VStack(spacing: 14) {
            Text(AppLocalization.string("GitHub Device Authorization", locale: locale))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(OctoTheme.accentBlue)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(OctoTheme.accentBlue.opacity(0.15), in: .capsule)

            Text(AppLocalization.string("Enter this code on GitHub", locale: locale))
                .font(.system(size: 20, weight: .bold))

            Text(AppLocalization.string("We opened github.com/login/device in your default browser and copied the code to your clipboard.", locale: locale))
                .font(.system(size: 12))
                .foregroundStyle(OctoTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)

            VStack(spacing: 10) {
                Text(AppLocalization.string("YOUR ONE-TIME DEVICE CODE", locale: locale))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OctoTheme.secondaryText)

                HStack(spacing: 14) {
                    Text(response.userCode)
                        .font(.system(size: 34, weight: .bold, design: .monospaced))
                        .foregroundStyle(OctoTheme.accentBlue)
                        .textSelection(.enabled)

                    Button {
                        viewModel.copyUserCode(response.userCode)
                    } label: {
                        Label(
                            viewModel.copiedToClipboard ? AppLocalization.string("Copied", locale: locale) : AppLocalization.string("Copy Code", locale: locale),
                            systemImage: viewModel.copiedToClipboard ? "checkmark" : "doc.on.doc"
                        )
                        .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                }

                if viewModel.copiedToClipboard {
                    Text(AppLocalization.string("✓ Code copied to clipboard — paste with ⌘V in your browser", locale: locale))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(OctoTheme.onlineGreen)
                }
            }
            .padding(16)
            .frame(maxWidth: 450)
            .background(OctoTheme.surfaceLowest, in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(OctoTheme.outlineVariant.opacity(0.6), lineWidth: 1)
            }

            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(AppLocalization.string("Waiting for browser confirmation • Checking every \(response.interval)s...", locale: locale))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(OctoTheme.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(OctoTheme.surfaceLow, in: .capsule)

            HStack(spacing: 10) {
                Button {
                    viewModel.openVerificationPage(response)
                } label: {
                    HStack(spacing: 6) {
                        Text(AppLocalization.string("Open github.com/login/device in Browser", locale: locale))
                        Image(systemName: "arrow.up.right.square")
                    }
                    .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(OctoTheme.accentFill)

                Button(AppLocalization.string("Cancel", locale: locale), role: .cancel, action: viewModel.cancelFlow)
                    .buttonStyle(.bordered)
            }
        }
        .padding(24)
    }

    // MARK: - State D: Authenticated

    private func successStateView(_ session: AuthenticatedGitHubSession) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 46))
                .foregroundStyle(OctoTheme.onlineGreen)

            Text(AppLocalization.string("Connected Successfully!", locale: locale))
                .font(.system(size: 20, weight: .bold))

            Text(AppLocalization.string("Authorized as @\(session.user.login)", locale: locale))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(OctoTheme.accentBlue)

            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(OctoTheme.onlineGreen)
                VStack(alignment: .leading, spacing: 2) {
                    Text("macOS Keychain Updated", bundle: .module)
                        .font(.system(size: 12, weight: .semibold))
                    Text("Credentials saved in macOS Keychain on this Mac.", bundle: .module)
                        .font(.system(size: 11))
                        .foregroundStyle(OctoTheme.secondaryText)
                }
                Spacer()
            }
            .padding(12)
            .frame(maxWidth: 430)
            .background(OctoTheme.surfaceLow, in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(OctoTheme.onlineGreen.opacity(0.35), lineWidth: 1)
            }

            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
                .font(.system(size: 13, weight: .semibold))
                .frame(minWidth: 240, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .tint(OctoTheme.accentFill)
            .accessibilityLabel(Text("Done", bundle: .module))
            .accessibilityHint(Text("Closes authentication and returns to the previous view.", bundle: .module))
        }
        .padding(24)
    }

    private var sheetFooterBar: some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(OctoTheme.onlineGreen)
                    .frame(width: 6, height: 6)
                Text(AppLocalization.string("Client ID: \(GitHubOAuthConfig.defaultClientID)", locale: locale))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(OctoTheme.secondaryText)
            }
            Spacer()
            Text(AppLocalization.string("Apple Silicon (arm64) native", locale: locale))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(OctoTheme.onlineGreen)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(OctoTheme.surfaceLowest)
    }
}

#Preview("OAuth Sheet — State A: Initial") {
    OAuthDeviceFlowSheet()
        .preferredColorScheme(.dark)
}

#Preview("OAuth Sheet — State B/C: Device Code + Polling") {
    OAuthDeviceFlowSheet(
        viewModel: OAuthDeviceFlowViewModel(
            initialState: .polling(
                GitHubDeviceCodeResponse(
                    deviceCode: "preview-device-code",
                    userCode: "WDX8-8222",
                    verificationUri: URL(string: "https://github.com/login/device")!,
                    expiresIn: 900,
                    interval: 5
                )
            ),
            copiedToClipboard: true
        )
    )
    .preferredColorScheme(.dark)
}

#Preview("OAuth Sheet — State D: Authenticated") {
    OAuthDeviceFlowSheet(
        viewModel: OAuthDeviceFlowViewModel(
            initialState: .authenticated(
                AuthenticatedGitHubSession(
                    user: GitHubUserProfileDTO(
                        id: 1001,
                        login: "loesch-digital",
                        name: "Frank",
                        avatarUrl: nil
                    ),
                    scopes: ["repo", "workflow", "admin:org"],
                    authMethod: "oauth_device"
                )
            )
        )
    )
    .preferredColorScheme(.dark)
}
