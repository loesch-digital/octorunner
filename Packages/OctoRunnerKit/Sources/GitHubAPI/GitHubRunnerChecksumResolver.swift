import CoreModels
import Foundation

/// Resolves missing runner-download checksums from public release metadata.
/// No account credential, cookies or additional OAuth scopes are required.
public actor GitHubRunnerChecksumResolver: GitHubRunnerChecksumResolving {
    private let transport: any GitHubActionsTransport
    private var cached: [String: SHA256Checksum] = [:]

    public init(transport: any GitHubActionsTransport = GitHubActionsURLSessionTransport()) {
        self.transport = transport
    }

    public func checksum(for package: GitHubRunnerDownloadDTO) async throws -> SHA256Checksum {
        try Task.checkCancellation()
        let version = try GitHubRunnerRelease.version(of: package)
        if let raw = package.sha256Checksum, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let checksum = SHA256Checksum(raw) else { throw GitHubRunnerChecksumError.invalidMetadata }
            return checksum
        }
        if let checksum = cached[package.filename] { return checksum }
        let release = try await GitHubRunnerRelease.fetch(resource: "tags/v\(version)", transport: transport)
        try Task.checkCancellation()
        guard release.tagName == "v\(version)" else { throw GitHubRunnerChecksumError.checksumUnavailable }
        let checksum = try release.checksum(filename: package.filename, downloadURL: package.downloadUrl)
        if cached.count >= 64, let victim = cached.keys.first { cached.removeValue(forKey: victim) }
        cached[package.filename] = checksum
        return checksum
    }
}
