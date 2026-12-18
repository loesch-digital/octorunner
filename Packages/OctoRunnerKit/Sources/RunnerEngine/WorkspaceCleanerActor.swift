import Foundation
import Darwin
import SyncKit

public actor WorkspaceCleanerActor {
    private let base: URL
    private let workspaceBase: URL
    public nonisolated let baseRunnersDirectory: URL
    private var isCleaning = false
    private typealias FileMetadata = (directory: Bool, bytes: Int64, modified: Date, inode: UInt64, device: Int32)

    public nonisolated static var managedBaseDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "io.octorunner.macos/runners", directoryHint: .isDirectory)
    }

    public init(baseRunnersDirectory: URL? = nil, baseWorkspacesDirectory: URL? = nil) {
        base = baseRunnersDirectory ?? Self.managedBaseDirectory
        workspaceBase = baseWorkspacesDirectory ?? RunnerWorkspaceDirectory.base
        self.baseRunnersDirectory = base
    }

    public func inspect(runners: [ManagedStorageRunner], workspaceAgeDays: Int, logRetentionDays: Int, now: Date = .now) throws -> StorageUsageSnapshot {
        var totals: [String: Int64] = [:]
        var candidates: [StorageCleanupCandidate] = []
        for runner in runners {
            try Task.checkCancellation()
            var budget = 100_000
            let root = try validatedRoot(runner)
            let directories = [("_work", workspaceDirectory(for: root)), ("_diag", root.appending(path: "_diag"))]
            for (folder, parent) in directories {
                let directory = RunnerDirectoryFiles.openDirectory(parent)
                guard directory >= 0 else { continue }
                defer { close(directory) }
                let children = try RunnerDirectoryFiles.names(in: directory)
                let newestLog = folder == "_diag" ? children.filter(isDiagnosticLog)
                    .compactMap { name -> (String, Date)? in
                        guard let info = metadata(RunnerDirectoryFiles.info(name, in: directory)), !info.directory else { return nil }
                        return (name, info.modified)
                    }.max(by: { $0.1 < $1.1 })?.0 : nil
                for name in children {
                    var caches: [(path: [String], info: FileMetadata)] = []
                    let cachePath = folder == "_work" && !name.hasPrefix("_") && isWorkspace(name) ? [name] : nil
                    guard let info = try measure(name, in: directory, budget: &budget, depth: 0,
                        cachePath: cachePath, caches: &caches) else { continue }
                    let category = folder == "_diag" ? "logs" : name == "_actions" ? "actions" : name == "_temp" ? "temporary" : "workspaces"
                    let sum = (totals[category] ?? 0).addingReportingOverflow(info.bytes)
                    guard !sum.overflow else { throw CocoaError(.fileReadTooLarge) }
                    totals[category] = sum.partialValue
                    let age = folder == "_diag" ? logRetentionDays : workspaceAgeDays
                    let allowed = folder == "_diag"
                        ? !info.directory && isDiagnosticLog(name) && name != newestLog
                        : info.directory && isWorkspace(name)
                    let expiration = cutoff(days: age, now: now)
                    // A stale workspace covers its caches. Otherwise, each old cache can expire independently.
                    let eligible = allowed && info.modified < expiration ? [(path: [name], info: info)]
                        : caches.filter { $0.info.modified < expiration }
                    for item in eligible {
                        let path = item.path.reduce(parent) { $0.appending(path: $1) }
                        candidates.append(StorageCleanupCandidate(runnerID: runner.id,
                            relativePath: ([folder] + item.path).joined(separator: "/"),
                            absolutePath: path.path(percentEncoded: false), category: category,
                            logicalBytes: item.info.bytes, modifiedAt: item.info.modified,
                            inode: item.info.inode, device: item.info.device))
                    }
                }
            }
        }
        return StorageUsageSnapshot(logicalBytesByCategory: totals, candidates: candidates.sorted { $0.modifiedAt < $1.modifiedAt }, observedAt: now)
    }

    public func clean(_ candidates: [StorageCleanupCandidate], runners: [ManagedStorageRunner], checker: any StorageRunnerStateChecking,
                      workspaceAgeDays: Int, logRetentionDays: Int, now: Date = .now, stopWhenAvailableBytes: Int64? = nil) async throws -> StorageCleanupReport {
        guard !isCleaning else { return StorageCleanupReport(removedCount: 0, removedLogicalBytes: 0, skippedCount: candidates.count) }
        isCleaning = true
        defer { isCleaning = false }
        var removed = 0, skipped = 0
        var bytes: Int64 = 0
        let groups = Dictionary(grouping: runners, by: \.id)
        for (index, candidate) in candidates.enumerated() {
            try Task.checkCancellation()
            if let threshold = stopWhenAvailableBytes {
                let freshURL = URL(fileURLWithPath: base.path(percentEncoded: false))
                guard let available = try freshURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage else { throw CocoaError(.fileReadUnknown) }
                if available >= threshold { skipped += candidates.count - index; break }
            }
            guard let matches = groups[candidate.runnerID], matches.count == 1, let runner = matches.first,
                  (try? await checker.isStopped(runner)) == true else {
                try Task.checkCancellation()
                skipped += 1; continue
            }
            try Task.checkCancellation()
            // The preview is not authority: recompute identity, age and protected
            // paths after suspension, immediately before each mutation.
            let fresh = try inspect(runners: [runner], workspaceAgeDays: workspaceAgeDays, logRetentionDays: logRetentionDays, now: now)
            guard let current = fresh.candidates.first(where: { $0.id == candidate.id }),
                  current.modifiedAt == candidate.modifiedAt, current.logicalBytes == candidate.logicalBytes else { skipped += 1; continue }
            guard (try? await checker.isStopped(runner)) == true else {
                try Task.checkCancellation()
                skipped += 1; continue
            }
            let finalSnapshot = try inspect(runners: [runner], workspaceAgeDays: workspaceAgeDays, logRetentionDays: logRetentionDays, now: now)
            guard let unchanged = finalSnapshot.candidates.first(where: { $0.id == current.id }),
                  unchanged.modifiedAt == current.modifiedAt, unchanged.logicalBytes == current.logicalBytes else { skipped += 1; continue }
            let root = try validatedRoot(runner)
            let components = current.relativePath.split(separator: "/").map(String.init)
            guard let name = components.last else { skipped += 1; continue }
            let parent = components.first == "_work" ? workspaceDirectory(for: root) : root.appending(path: "_diag")
            let container = components.dropFirst().dropLast().reduce(parent) { $0.appending(path: $1) }
            let directory = RunnerDirectoryFiles.openDirectory(container)
            guard directory >= 0 else { skipped += 1; continue }
            defer { close(directory) }
            try Task.checkCancellation()
            guard let final = RunnerDirectoryFiles.info(name, in: directory),
                  final.st_ino == current.inode, final.st_dev == current.device,
                  try RunnerDirectoryFiles.remove(name, in: directory, expected: final) else { skipped += 1; continue }
            removed += 1
            bytes += current.logicalBytes
        }
        return StorageCleanupReport(removedCount: removed, removedLogicalBytes: bytes, skippedCount: skipped)
    }

    private func validatedRoot(_ runner: ManagedStorageRunner) throws -> URL {
        let root = runner.root.standardizedFileURL
        // Validate the original spelling: standardizedFileURL can resolve links
        // and would hide precisely the ancestors we must reject.
        var ancestor = runner.root
        while ancestor.path != "/" {
            guard metadata(ancestor)?.directory == true else { throw CocoaError(.fileReadNoPermission) }
            ancestor.deleteLastPathComponent()
        }
        guard runner.root.isFileURL, root.deletingLastPathComponent().pathComponents == base.standardizedFileURL.pathComponents,
              metadata(base.deletingLastPathComponent())?.directory == true,
              metadata(base)?.directory == true, metadata(root)?.directory == true else { throw CocoaError(.fileReadNoPermission) }
        return runner.root
    }

    private func workspaceDirectory(for root: URL) -> URL {
        let external = RunnerWorkspaceDirectory.location(for: root, in: workspaceBase)
        let base = RunnerDirectoryFiles.openDirectory(workspaceBase)
        if base >= 0 {
            defer { close(base) }
            if RunnerWorkspaceDirectory.isPrivate(RunnerDirectoryFiles.info(of: base)),
               RunnerWorkspaceDirectory.isPrivate(RunnerDirectoryFiles.info(external.lastPathComponent, in: base)),
               let config = try? RunnerMigrationSource.inspect(root).configuration,
               config.workFolder == LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: external) {
                return external
            }
        }
        return root.appending(path: "_work")
    }

    private func isDiagnosticLog(_ name: String) -> Bool {
        name.hasSuffix(".log") && (name.hasPrefix("Runner_") || name.hasPrefix("Worker_"))
    }

    private func isWorkspace(_ name: String) -> Bool {
        name == "_actions" || name == "_temp" || (!name.hasPrefix("_") && !name.hasPrefix("."))
    }

    private func cutoff(days: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(min(max(days, 1), 365)) * 86_400)
    }

    private func metadata(_ url: URL) -> FileMetadata? {
        var value = stat()
        // POSIX lstat("link/") follows the directory link. Strip URL directory
        // hints before checking each component so links remain observable.
        var path = url.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard path.withCString({ lstat($0, &value) }) == 0 else { return nil }
        return metadata(value)
    }

    private func metadata(_ value: stat?) -> FileMetadata? {
        guard let value else { return nil }
        let kind = value.st_mode & S_IFMT
        guard kind == S_IFDIR || kind == S_IFREG else { return nil }
        return (kind == S_IFDIR, kind == S_IFREG ? max(0, value.st_size) : 0,
            Date(timeIntervalSince1970: Double(value.st_mtimespec.tv_sec) + Double(value.st_mtimespec.tv_nsec) / 1_000_000_000),
            value.st_ino, value.st_dev)
    }

    private func measure(_ name: String, in directory: Int32, budget: inout Int, depth: Int,
                         cachePath: [String]?, caches: inout [(path: [String], info: FileMetadata)]) throws -> FileMetadata? {
        try Task.checkCancellation()
        budget -= 1
        guard budget >= 0, depth <= 64 else { throw CocoaError(.fileReadTooLarge) }
        guard let attributes = RunnerDirectoryFiles.info(name, in: directory),
              var info = metadata(attributes) else { return nil }
        if info.directory {
            let childDirectory = RunnerDirectoryFiles.openChild(name, in: directory)
            guard childDirectory >= 0 else { return nil }
            defer { close(childDirectory) }
            guard RunnerDirectoryFiles.sameFile(RunnerDirectoryFiles.info(of: childDirectory), as: attributes) else { return nil }
            for child in try RunnerDirectoryFiles.names(in: childDirectory) {
                let childPath = depth < 2 ? cachePath.map { $0 + [child] } : nil
                if let nested = try measure(child, in: childDirectory, budget: &budget, depth: depth + 1,
                    cachePath: childPath, caches: &caches) {
                    let sum = info.bytes.addingReportingOverflow(nested.bytes)
                    guard !sum.overflow else { throw CocoaError(.fileReadTooLarge) }
                    info.bytes = sum.partialValue
                    info.modified = max(info.modified, nested.modified)
                }
            }
        }
        if let cachePath, info.directory,
           (cachePath.count == 2 && cachePath[1] == "SPMCache") ||
           (cachePath.count == 3 && cachePath[1] == "DerivedData") {
            caches.append((cachePath, info))
        }
        return info
    }
}
