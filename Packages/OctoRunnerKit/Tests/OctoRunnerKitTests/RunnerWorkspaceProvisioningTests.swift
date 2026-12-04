import CoreModels
import CryptoKit
import Darwin
import Foundation
import GitHubAPI
@testable import RunnerEngine
import SyncKit
import Testing

struct RunnerWorkspaceProvisioningTests {
    @Test("New runners execute default Bash steps outside Application Support")
    func provisionAndRunScript() async throws {
        let files = FileManager.default
        let temporaryPath = try #require(realpath(files.temporaryDirectory.path(percentEncoded: false), nil))
        defer { free(temporaryPath) }
        let fixture = URL(filePath: String(cString: temporaryPath), directoryHint: .isDirectory)
            .appending(path: "runner-workspace-fixture-\(UUID())", directoryHint: .isDirectory)
        let archiveSource = fixture.appending(path: "archive-source")
        try files.createDirectory(at: archiveSource, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: fixture) }
        let workspaceBase = fixture.appending(path: "workspaces")
        let config = #"""
        set -eu
        while (( $# )); do
            case "$1" in
                --name) name="$2" ;;
                --url) scope="$2" ;;
                --work) work="$2" ;;
            esac
            shift
        done
        [[ "$work" == /* && -d "$work" ]]
        mkdir "$work/_temp"
        printf 'exit 0\n' > "$work/_temp/step.sh"
        /bin/bash -c "/bin/bash -e $work/_temp/step.sh"
        printf '{"agentId":1,"agentName":"%s","gitHubUrl":"%s","workFolder":"%s"}' "$name" "$scope" "$work" > .runner
        """#
        try config.write(to: archiveSource.appending(path: "config.sh"), atomically: true, encoding: .utf8)
        let archive = fixture.appending(path: "actions-runner-osx-arm64-fixture.tar.gz")
        let tar = Process()
        tar.executableURL = URL(filePath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path(percentEncoded: false), "-C", archiveSource.path(percentEncoded: false), "config.sh"]
        let tarStatus = try await ConfigurationProcessRunner.run(tar)
        try #require(tarStatus == 0)
        let digest = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        let package = GitHubRunnerDownloadDTO(os: "osx", architecture: "arm64", downloadUrl: URL(string: "https://example.com/archive")!, filename: archive.lastPathComponent)
        let transport = try ProvisioningFixtureTransport(package: package)
        let cache = RunnerBinaryCacheActor(cacheDirectory: fixture, checksumResolver: ArchiveChecksum(hex: digest))
        let provisioner = RunnerProvisionerActor(
            provisioningClient: GitHubRunnerProvisioningClient(transport: transport),
            binaryCache: cache, baseRunnersDirectory: fixture.appending(path: "Application Support/runners"),
            baseWorkspacesDirectory: workspaceBase
        )
        let summaries = try await provisioner.provisionRunners(
            instanceNames: ["Runner with spaces"], scopeType: .repository,
            scopeURL: URL(string: "https://github.com/example/repo")!, labels: [],
            registerLaunchAgent: false, accessToken: "fixture-token", onStatusUpdate: { _ in }
        )
        let summary = try #require(summaries.first)
        #expect(summary.rootDirectory.lastPathComponent == "Runner with spaces")
        #expect(summary.workDirectory.deletingLastPathComponent().pathComponents == workspaceBase.pathComponents)
        #expect(files.fileExists(atPath: summary.workDirectory.appending(path: "_temp/step.sh").path(percentEncoded: false)))
        let discovery = LocalRunnerDiscoveryActor()
        let reloaded = await discovery.inspectRunnerDirectory(at: summary.rootDirectory, activeProcesses: [:])
        let reloadedPath = reloaded.map { LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: $0.workDirectory) }
        #expect(reloadedPath == LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: summary.workDirectory))
    }
}

private struct ProvisioningFixtureTransport: GitHubActionsTransport {
    let downloads: Data
    let token: Data

    init(package: GitHubRunnerDownloadDTO) throws {
        downloads = try JSONEncoder().encode([package])
        token = Data(#"{"token":"fixture-registration","expires_at":"fixture"}"#.utf8)
    }

    func send(_ request: URLRequest) async throws -> GitHubActionsHTTPResponse {
        let payload = request.httpMethod == "POST" ? token : downloads
        return GitHubActionsHTTPResponse(statusCode: 200, headers: [:], data: payload)
    }
}

private struct ArchiveChecksum: GitHubRunnerChecksumResolving {
    let hex: String

    func checksum(for package: GitHubRunnerDownloadDTO) throws -> SHA256Checksum {
        try #require(SHA256Checksum(hex))
    }
}
