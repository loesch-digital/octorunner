import CoreModels
import Foundation

struct GitHubRunnerRelease: Decodable {
    let tagName: String
    private let draft: Bool
    private let prerelease: Bool
    private let assets: [Asset]

    private static let archivePrefix = "actions-runner-osx-arm64-"
    private static let archiveSuffix = ".tar.gz"

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft, prerelease, assets
    }

    static func latestArm64Download(transport: any GitHubActionsTransport) async throws -> GitHubRunnerDownloadDTO {
        let release = try await fetch(resource: "latest", transport: transport)
        guard release.tagName.hasPrefix("v") else { throw GitHubRunnerChecksumError.invalidMetadata }
        let version = String(release.tagName.dropFirst())
        let filename = "\(archivePrefix)\(version)\(archiveSuffix)"
        guard filename.utf8.count <= 100, isRunnerVersion(version),
              let url = URL(string: archiveURL(version: version, filename: filename)) else {
            throw GitHubRunnerChecksumError.invalidMetadata
        }
        let checksum = try release.checksum(filename: filename, downloadURL: url)
        return GitHubRunnerDownloadDTO(os: "osx", architecture: "arm64",
            downloadUrl: url, filename: filename, sha256Checksum: checksum.hex)
    }

    static func fetch(resource: String, transport: any GitHubActionsTransport) async throws -> Self {
        try Task.checkCancellation()
        guard let url = URL(string: "https://api.github.com/repos/actions/runner/releases/\(resource)") else {
            throw GitHubRunnerChecksumError.invalidMetadata
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        let response: GitHubActionsHTTPResponse
        do { response = try await transport.send(request) }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            throw GitHubRunnerChecksumError.unavailable
        }
        try Task.checkCancellation()
        guard response.statusCode == 200 else { throw GitHubRunnerChecksumError.unavailable }
        guard let release = try? JSONDecoder().decode(Self.self, from: response.data),
              !release.draft, !release.prerelease else {
            throw GitHubRunnerChecksumError.checksumUnavailable
        }
        return release
    }

    func checksum(filename: String, downloadURL: URL) throws -> SHA256Checksum {
        let matches = assets.filter {
            $0.name == filename && $0.browserDownloadURL == downloadURL.absoluteString && $0.state == "uploaded"
        }
        guard matches.count == 1, let digest = matches.first?.digest, digest.hasPrefix("sha256:"),
              let checksum = SHA256Checksum(String(digest.dropFirst(7))) else {
            throw GitHubRunnerChecksumError.checksumUnavailable
        }
        return checksum
    }

    static func version(of package: GitHubRunnerDownloadDTO) throws -> String {
        guard package.os == "osx", package.architecture == "arm64", package.filename.hasPrefix(archivePrefix),
              package.filename.hasSuffix(archiveSuffix), package.filename.utf8.count <= 100 else {
            throw GitHubRunnerChecksumError.invalidMetadata
        }
        let version = String(package.filename.dropFirst(archivePrefix.count).dropLast(archiveSuffix.count))
        guard isRunnerVersion(version),
              package.downloadUrl.absoluteString == archiveURL(version: version, filename: package.filename) else {
            throw GitHubRunnerChecksumError.invalidMetadata
        }
        return version
    }

    private static func isRunnerVersion(_ version: String) -> Bool {
        version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil
    }

    private static func archiveURL(version: String, filename: String) -> String {
        "https://github.com/actions/runner/releases/download/v\(version)/\(filename)"
    }

    private struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        let state: String
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name, state, digest
            case browserDownloadURL = "browser_download_url"
        }
    }
}
