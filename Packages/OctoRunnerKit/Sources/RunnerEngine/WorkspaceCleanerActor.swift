import CoreModels
import Foundation
import Darwin
import SyncKit

public actor WorkspaceCleanerActor {
    private let base: URL
    private let workspaceBase: URL
    public nonisolated let baseRunnersDirectory: URL
    private var isCleaning = false
    private typealias FileMetadata = (directory: Bool, bytes: Int64, modified: Date, inode: UInt64, device: Int32)

    public nonisolated static var managedBaseDirectory: URL { AppIdentity.managedRunnersDirectory }

    /// Applies to each item in a work or log folder, so one huge checkout cannot stop the rest.
    private let maximumEntries: Int
    /// Counts measured files and folders for tests.
    private(set) var measuredEntries = 0

    public init(baseRunnersDirectory: URL? = nil, baseWorkspacesDirectory: URL? = nil, maximumEntries: Int = 5_000_000) {
        base = baseRunnersDirectory ?? Self.managedBaseDirectory
        workspaceBase = baseWorkspacesDirectory ?? RunnerWorkspaceDirectory.base
        self.baseRunnersDirectory = base
        self.maximumEntries = maximumEntries
    }

    private struct Ages {
        let workspace: Int
        let log: Int
        let now: Date
    }

    public func inspect(runners: [ManagedStorageRunner], workspaceAgeDays: Int, logRetentionDays: Int, now: Date = .now) throws -> StorageUsageSnapshot {
        let ages = Ages(workspace: workspaceAgeDays, log: logRetentionDays, now: now)
        var totals: [String: Int64] = [:]
        var candidates: [StorageCleanupCandidate] = []
        var incomplete: Set<UUID> = []
        for runner in runners {
            for folder in ["_work", "_diag"] {
                do {
                    let complete = try inspect(folder, of: runner, ages: ages, totals: &totals, candidates: &candidates)
                    if !complete { incomplete.insert(runner.id) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    incomplete.insert(runner.id)
                }
            }
        }
        return StorageUsageSnapshot(logicalBytesByCategory: totals, candidates: candidates.sorted { $0.modifiedAt < $1.modifiedAt },
            observedAt: now, incompleteRunnerIDs: incomplete)
    }

    /// Returns false when an item could not be measured. Such an item is never a candidate.
    private func inspect(_ folder: String, of runner: ManagedStorageRunner, ages: Ages, totals: inout [String: Int64],
                         candidates: inout [StorageCleanupCandidate]) throws -> Bool {
        try Task.checkCancellation()
        let parent = try directory(folder, in: validatedRoot(runner))
        let directory = RunnerDirectoryFiles.openDirectory(parent)
        guard directory >= 0 else { return true }
        defer { close(directory) }
        let children = try RunnerDirectoryFiles.names(in: directory)
        let newestLog = folder == "_diag" ? newestLog(children, in: directory) : nil
        var complete = true
        for name in children {
            var caches: [(path: [String], info: FileMetadata)] = []
            let cachePath = folder == "_work" && !name.hasPrefix("_") && isWorkspace(name) ? [name] : nil
            var eligible: [(path: [String], info: FileMetadata)] = []
            do {
                var budget = maximumEntries
                guard let info = try measure(name, in: directory, budget: &budget, depth: 0,
                    cachePath: cachePath, caches: &caches) else { continue }
                let category = category(folder, name)
                let sum = (totals[category] ?? 0).addingReportingOverflow(info.bytes)
                guard !sum.overflow else { throw CocoaError(.fileReadTooLarge) }
                totals[category] = sum.partialValue
                if mayExpire(name, in: folder, isDirectory: info.directory, newestLog: newestLog),
                   info.modified < expiration(folder, ages) { eligible = [([name], info)] }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                complete = false
            }
            // A stale workspace covers its caches. Otherwise, each old cache can expire independently.
            if eligible.isEmpty { eligible = caches.filter { $0.info.modified < expiration(folder, ages) } }
            candidates += eligible.map { candidate($0.path, info: $0.info, folder: folder, parent: parent, runner: runner) }
        }
        return complete
    }

    public func clean(_ candidates: [StorageCleanupCandidate], runners: [ManagedStorageRunner], checker: any StorageRunnerStateChecking,
                      workspaceAgeDays: Int, logRetentionDays: Int, now: Date = .now, stopWhenAvailableBytes: Int64? = nil) async throws -> StorageCleanupReport {
        guard !isCleaning else { return StorageCleanupReport(removedCount: 0, removedLogicalBytes: 0, skippedCount: candidates.count) }
        isCleaning = true
        defer { isCleaning = false }
        let ages = Ages(workspace: workspaceAgeDays, log: logRetentionDays, now: now)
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
            do {
                // The preview is not authority: recompute identity, age and protected
                // paths after suspension, immediately before each mutation.
                guard let matches = groups[candidate.runnerID], matches.count == 1, let runner = matches.first,
                      try await checker.isStopped(runner), try isUnchanged(candidate, runner: runner, ages: ages),
                      try await checker.isStopped(runner), try isUnchanged(candidate, runner: runner, ages: ages),
                      try remove(candidate, runner: runner) else {
                    try Task.checkCancellation()
                    skipped += 1
                    continue
                }
                removed += 1
                bytes += candidate.logicalBytes
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // One item that cannot be removed must not protect all later ones.
                try Task.checkCancellation()
                skipped += 1
            }
        }
        return StorageCleanupReport(removedCount: removed, removedLogicalBytes: bytes, skippedCount: skipped)
    }

    /// Measures only the candidate itself again.
    private func isUnchanged(_ candidate: StorageCleanupCandidate, runner: ManagedStorageRunner, ages: Ages) throws -> Bool {
        try Task.checkCancellation()
        let components = candidate.relativePath.split(separator: "/").map(String.init)
        guard let folder = components.first, let name = components.last, components.count > 1 else { return false }
        let path = Array(components.dropFirst())
        let parent = try directory(folder, in: validatedRoot(runner))
        let container = RunnerDirectoryFiles.openDirectory(path.dropLast().reduce(parent) { $0.appending(path: $1) })
        guard container >= 0 else { return false }
        defer { close(container) }
        var caches: [(path: [String], info: FileMetadata)] = []
        var budget = maximumEntries
        guard let info = try measure(name, in: container, budget: &budget, depth: 0, cachePath: nil, caches: &caches) else { return false }
        if path.count == 1 {
            let newestLog = folder == "_diag" ? newestLog(try RunnerDirectoryFiles.names(in: container), in: container) : nil
            guard mayExpire(name, in: folder, isDirectory: info.directory, newestLog: newestLog) else { return false }
        } else {
            guard folder == "_work", info.directory, isBuildCache(path) else { return false }
        }
        return info.modified < expiration(folder, ages) && info.modified == candidate.modifiedAt
            && info.bytes == candidate.logicalBytes && info.inode == candidate.inode && info.device == candidate.device
    }

    private func remove(_ candidate: StorageCleanupCandidate, runner: ManagedStorageRunner) throws -> Bool {
        let components = candidate.relativePath.split(separator: "/").map(String.init)
        guard let folder = components.first, let name = components.last else { return false }
        let parent = try directory(folder, in: validatedRoot(runner))
        let container = RunnerDirectoryFiles.openDirectory(components.dropFirst().dropLast().reduce(parent) { $0.appending(path: $1) })
        guard container >= 0 else { return false }
        defer { close(container) }
        guard let final = RunnerDirectoryFiles.info(name, in: container),
              final.st_ino == candidate.inode, final.st_dev == candidate.device else { return false }
        return try RunnerDirectoryFiles.remove(name, in: container, expected: final)
    }

    private func candidate(_ path: [String], info: FileMetadata, folder: String, parent: URL,
                           runner: ManagedStorageRunner) -> StorageCleanupCandidate {
        StorageCleanupCandidate(runnerID: runner.id, relativePath: ([folder] + path).joined(separator: "/"),
            absolutePath: path.reduce(parent) { $0.appending(path: $1) }.path(percentEncoded: false),
            category: category(folder, path[0]), logicalBytes: info.bytes, modifiedAt: info.modified,
            inode: info.inode, device: info.device)
    }

    private func directory(_ folder: String, in root: URL) -> URL {
        folder == "_work" ? workspaceDirectory(for: root) : root.appending(path: "_diag")
    }

    private func category(_ folder: String, _ name: String) -> String {
        folder == "_diag" ? "logs" : name == "_actions" ? "actions" : name == "_temp" ? "temporary" : "workspaces"
    }

    private func mayExpire(_ name: String, in folder: String, isDirectory: Bool, newestLog: String?) -> Bool {
        folder == "_diag" ? !isDirectory && isDiagnosticLog(name) && name != newestLog : isDirectory && isWorkspace(name)
    }

    private func expiration(_ folder: String, _ ages: Ages) -> Date {
        cutoff(days: folder == "_diag" ? ages.log : ages.workspace, now: ages.now)
    }

    private func newestLog(_ names: [String], in directory: Int32) -> String? {
        names.filter(isDiagnosticLog).compactMap { name -> (String, Date)? in
            guard let info = metadata(RunnerDirectoryFiles.info(name, in: directory)), !info.directory else { return nil }
            return (name, info.modified)
        }.max { $0.1 < $1.1 }?.0
    }

    private func isBuildCache(_ path: [String]) -> Bool {
        guard let workspace = path.first, !workspace.hasPrefix("_"), isWorkspace(workspace) else { return false }
        return (path.count == 2 && path[1] == "SPMCache") || (path.count == 3 && path[1] == "DerivedData")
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
        measuredEntries += 1
        guard budget >= 0, depth <= 64 else { throw CocoaError(.fileReadTooLarge) }
        guard let attributes = RunnerDirectoryFiles.info(name, in: directory),
              var info = metadata(attributes) else { return nil }
        // A mounted volume can hold files that no runner created. Leave the item that contains it alone.
        guard attributes.st_dev == RunnerDirectoryFiles.info(of: directory)?.st_dev else { throw POSIXError(.EXDEV) }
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
        if let cachePath, info.directory, isBuildCache(cachePath) {
            caches.append((cachePath, info))
        }
        return info
    }
}
