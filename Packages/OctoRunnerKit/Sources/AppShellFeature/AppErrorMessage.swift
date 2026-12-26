import Foundation
import GitHubAPI
import RunnerEngine
import SecurityKit

public enum AppErrorMessage {
    case key(String.LocalizationValue, reason: (any Error)? = nil)
    case failure(any Error)

    func localized(locale: Locale) -> String {
        switch self {
        case .key(let key, let reason):
            let text = AppLocalization.string(key, locale: locale)
            guard let reason else { return text }
            return text + " " + Self.failure(reason).localized(locale: locale)
        case .failure(let error):
            let key: String.LocalizationValue
            switch error {
            case let error as GitHubAuthError:
                switch error {
                case .invalidHTTPStatus(let code): key = "GitHub returned HTTP status \(code)."
                case .expiredDeviceCode: key = "The device authorization code has expired. Please request a new code."
                case .accessDenied: key = "Authorization was cancelled or denied in the browser."
                case .invalidTokenOrUnauthorized: key = "The provided GitHub token is invalid or expired."
                case .missingRequiredScopes(let scopes): key = "Missing required token scopes: \(scopes.joined(separator: ", "))."
                case .unexpectedResponse(let detail): key = "Unexpected response from GitHub: \(detail)"
                }
            case let error as GitHubProvisioningError:
                switch error {
                case .missingAuthToken, .httpError(401, _):
                    key = "Sign in to GitHub again to set up runners."
                case .invalidScopeURL:
                    key = "Enter a valid GitHub organization or repository."
                case .httpError(403, _):
                    key = "GitHub rejected the request (HTTP 403). Check permissions for this runner target and the GitHub rate limit."
                case .httpError(404, _):
                    key = "GitHub could not find this runner target or it is not visible to this account (HTTP 404)."
                case .httpError(429, _):
                    key = "GitHub rate limit reached. Try again later."
                case .httpError(let code, _):
                    key = "GitHub returned HTTP status \(code)."
                case .noArm64RunnerPackageFound:
                    key = "GitHub did not offer a runner download for Apple Silicon."
                }
            case let error as RunnerEngineError:
                switch error {
                case .sha256Mismatch(let expected, let actual): key = "Runner binary SHA256 checksum mismatch (expected \(expected), got \(actual))."
                case .downloadFailed(let detail): key = "Failed to download runner binary: \(detail)"
                case .extractionFailed(let code): key = "Failed to extract runner archive (exit code \(Int(code)))."
                case .configurationFailed(let code, _):
                    key = "GitHub's setup script failed (exit code \(Int(code))). Check on GitHub whether a runner with this name already exists, then choose another name or try again."
                case .launchAgentRegistrationFailed(let code, let log): key = "launchctl exited with code \(Int(code)): \(log)"
                case .invalidRunnerName: key = "Runner names must be a single non-empty directory name without path separators or control characters."
                case .runnerDirectoryAlreadyExists: key = "A runner folder with this name already exists on this Mac. Choose another name."
                case .invalidWorkspacePath: key = "The runner workspace requires a private folder without spaces at ~/Library/OctoRunnerWorkspaces."
                }
            case is GitHubRunnerChecksumError:
                key = "The runner download from GitHub could not be verified, so it was not used. Try again later."
            case let error as KeychainError:
                switch error {
                case .interactionNotAllowed: key = "The macOS Keychain is locked. Unlock your Mac and try again."
                case .invalidDataEncoding: key = "The saved GitHub credentials cannot be read. Sign in to GitHub again."
                case .unexpectedStatus(let status): key = "The macOS Keychain could not be used (error \(Int(status)))."
                }
            case let error as AppUpdateError:
                key = switch error {
                case .invalidReleaseResponse: "GitHub did not return the latest release. Try again later."
                case .missingDownloadAsset: "The latest release on GitHub has no download for this Mac."
                default: "The update could not be installed."
                }
            default:
                return error.localizedDescription
            }
            return AppLocalization.string(key, locale: locale)
        }
    }
}
