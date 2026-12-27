import CoreModels
import CryptoKit
import Foundation
import GitHubAPI

public enum RunnerEngineError: LocalizedError, Sendable {
    case sha256Mismatch(expected: String, actual: String)
    case downloadFailed(String)
    case extractionFailed(Int32)
    case configurationFailed(Int32, String)
    case launchAgentRegistrationFailed(Int32, String)
    case invalidRunnerName
    case runnerDirectoryAlreadyExists
    case invalidWorkspacePath

    public var errorDescription: String? {
        switch self {
        case .sha256Mismatch(let expected, let actual):
            return "Runner binary SHA256 checksum mismatch (expected \(expected), got \(actual))."
        case .downloadFailed(let detail):
            return "Failed to download runner binary: \(detail)"
        case .extractionFailed(let code):
            return "Failed to extract runner archive (/usr/bin/tar exited with code \(code))."
        case .configurationFailed(let code, let log):
            return "config.sh exited with code \(code): \(log)"
        case .launchAgentRegistrationFailed(let code, let log):
            return "launchctl exited with code \(code): \(log)"
        case .invalidRunnerName:
            return "Runner names must be a single non-empty directory name without path separators or control characters."
        case .runnerDirectoryAlreadyExists:
            return "A managed runner directory already exists. Choose another name to preserve the existing runner."
        case .invalidWorkspacePath:
            return "The runner workspace requires a private folder without spaces at ~/Library/OctoRunnerWorkspaces."
        }
    }
}

public actor RunnerBinaryCacheActor {
    static let shared = RunnerBinaryCacheActor()

    private struct Download {
        let checksum: SHA256Checksum
        var waiters: [UUID: CheckedContinuation<Result<URL, any Error>, Never>]
    }

    private let cacheDirectory: URL
    private let urlSession: URLSession
    private let checksumResolver: any GitHubRunnerChecksumResolving
    private var downloads: [URL: Download] = [:]

    public init(
        cacheDirectory: URL? = nil,
        urlSession: URLSession = RunnerBinaryCacheActor.makeSession(),
        checksumResolver: any GitHubRunnerChecksumResolving = GitHubRunnerChecksumResolver()
    ) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Caches")
            self.cacheDirectory = caches.appending(path: "\(AppIdentity.identifier)/binaries", directoryHint: .isDirectory)
        }
        self.urlSession = urlSession
        self.checksumResolver = checksumResolver
    }

    /// The default allows a transfer of a few bytes per second to go on for seven days.
    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 3_600
        return URLSession(configuration: configuration)
    }

    public static func verifySHA256(of fileURL: URL, expectedHex: String) throws -> Bool {
        guard let expected = SHA256Checksum(expectedHex) else { return false }

        return try sha256(of: fileURL) == expected.hex
    }

    private static func sha256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try autoreleasepool { try handle.read(upToCount: 65_536) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func ensureBinaryDownloadedAndVerified(
        package: GitHubRunnerDownloadDTO
    ) async throws -> URL {
        try Task.checkCancellation()
        let expected = try await checksumResolver.checksum(for: package)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let destinationURL = cacheDirectory.appending(path: package.filename)

        if FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)),
           let isValid = try? Self.verifySHA256(of: destinationURL, expectedHex: expected.hex),
           isValid {
            return destinationURL
        }

        let waiterID = UUID()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (completion: CheckedContinuation<Result<URL, any Error>, Never>) in
                // This closure still runs when the caller was already cancelled.
                guard !Task.isCancelled else {
                    completion.resume(returning: .failure(CancellationError()))
                    return
                }
                enqueueDownload(from: package.downloadUrl, to: destinationURL, checksum: expected,
                                waiterID: waiterID, completion: completion)
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID, for: destinationURL) }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    private func enqueueDownload(
        from source: URL, to destination: URL, checksum: SHA256Checksum,
        waiterID: UUID, completion: CheckedContinuation<Result<URL, any Error>, Never>
    ) {
        if let pending = downloads[destination] {
            guard pending.checksum == checksum else {
                completion.resume(returning: .failure(RunnerEngineError.downloadFailed("Conflicting checksums for the same archive.")))
                return
            }
            downloads[destination]?.waiters[waiterID] = completion
            return
        }
        downloads[destination] = Download(checksum: checksum, waiters: [waiterID: completion])
        // The cache owns the transfer. Any caller can leave while the others wait for it.
        Task {
            let result: Result<URL, any Error>
            do { result = .success(try await downloadAndVerify(from: source, to: destination, expected: checksum)) }
            catch { result = .failure(error) }
            if let finished = downloads.removeValue(forKey: destination) {
                for waiter in finished.waiters.values { waiter.resume(returning: result) }
            }
        }
    }

    private func cancelWaiter(_ id: UUID, for destination: URL) {
        downloads[destination]?.waiters.removeValue(forKey: id)?.resume(returning: .failure(CancellationError()))
    }

    private func downloadAndVerify(from source: URL, to destinationURL: URL, expected: SHA256Checksum) async throws -> URL {
        let tempURL: URL
        let response: URLResponse
        do { (tempURL, response) = try await urlSession.download(from: source) }
        catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            // A redirected asset URL or transport diagnostic can contain temporary
            // credentials. Keep the displayed error independent of that content.
            throw RunnerEngineError.downloadFailed("The archive download failed. Try again later.")
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw RunnerEngineError.downloadFailed("The archive server did not return a successful HTTP response.")
        }

        let actual = try Self.sha256(of: tempURL)
        guard actual == expected.hex else {
            throw RunnerEngineError.sha256Mismatch(expected: expected.hex, actual: actual)
        }

        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        removeOtherArchives(keeping: destinationURL)
        return destinationURL
    }

    /// New runners always use the newest version, and each archive takes about 180 MB.
    private func removeOtherArchives(keeping current: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix("actions-runner-") && name != current.lastPathComponent {
            let archive = cacheDirectory.appending(path: name)
            if downloads[archive] == nil { try? FileManager.default.removeItem(at: archive) }
        }
    }
}
