import CoreModels
import Foundation

public actor LocalRunnerDiscoveryActor {
    private let homeDirectory: URL
    private let sampler: any RunnerProcessSampling

    public init(
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        sampler: any RunnerProcessSampling = RunnerProcessSampler()
    ) {
        self.homeDirectory = homeDirectory
        self.sampler = sampler
    }

    public static func normalizedDirectoryPath(for url: URL) -> String {
        let raw = url.standardizedFileURL.path(percentEncoded: false)
        guard raw.count > 1, raw.hasSuffix("/") else { return raw }
        return String(raw.dropLast())
    }

    public func inspectRunnerDirectory(
        at directoryURL: URL,
        activeProcesses: [String: RunnerProcessPresence]
    ) -> DiscoveredLocalRunner? {
        let standardizedDir = directoryURL.standardizedFileURL
        let dotRunnerURL = standardizedDir.appending(path: ".runner")
        guard let rawData = try? Data(contentsOf: dotRunnerURL),
              let config = try? LocalDotRunnerConfig.decode(from: rawData)
        else {
            return nil
        }

        let workDir = URL(filePath: config.workFolder, directoryHint: .isDirectory, relativeTo: standardizedDir)
            .standardizedFileURL
        let version = Self.detectRunnerVersion(in: standardizedDir)
        let rootPath = Self.normalizedDirectoryPath(for: standardizedDir)
        let procState = activeProcesses[rootPath]

        return DiscoveredLocalRunner(
            rootDirectory: standardizedDir,
            config: config,
            workDirectory: workDir,
            runnerVersion: version,
            listenerPID: procState?.listenerPID,
            isWorkerActive: procState?.isWorkerActive ?? false,
            workerPID: procState?.workerPID
        )
    }

    public func discoverAllLocalRunners(additionalDirectories: [URL] = []) async throws -> [DiscoveredLocalRunner] {
        let activeProcesses = try await sampler.sample()
        try Task.checkCancellation()
        let home = homeDirectory

        // External folders are read only after explicit selection in NSOpenPanel.
        // A process-table entry is metadata, not consent to read its directory.
        var candidateDirs: [URL] = [home.appending(path: "actions-runner", directoryHint: .isDirectory)]

        // Also scan ~/.octorunner/runners/* if present
        for relativePath in [".octorunner/runners", "Library/Application Support/io.octorunner.macos/runners"] {
            let managedRunnersDir = home.appending(path: relativePath, directoryHint: .isDirectory)
            guard RunnerDirectoryAccessPolicy.allowsAutomaticRead(at: managedRunnersDir, homeDirectory: home) else { continue }
            if let children = try? FileManager.default.contentsOfDirectory(
                at: managedRunnersDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                candidateDirs.append(contentsOf: children)
            }
        }
        candidateDirs = candidateDirs.filter {
            RunnerDirectoryAccessPolicy.allowsAutomaticRead(at: $0.appending(path: ".runner"), homeDirectory: home)
        }
        // Explicit user selections may point outside standard roots.
        candidateDirs.append(contentsOf: additionalDirectories)

        var seenPaths: Set<String> = []
        var discovered: [DiscoveredLocalRunner] = []

        for dir in candidateDirs {
            let normPath = Self.normalizedDirectoryPath(for: dir)
            guard !seenPaths.contains(normPath) else { continue }
            seenPaths.insert(normPath)

            if let runner = inspectRunnerDirectory(at: dir, activeProcesses: activeProcesses) {
                discovered.append(runner)
            }
        }

        return discovered
    }

    private static func detectRunnerVersion(in directoryURL: URL) -> String? {
        let binSymlink = directoryURL.appending(path: "bin")
        if let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: binSymlink.path()) {
            let lastComponent = URL(fileURLWithPath: destination).lastPathComponent
            if lastComponent.hasPrefix("bin.") {
                return String(lastComponent.dropFirst(4))
            }
        }
        return nil
    }
}
