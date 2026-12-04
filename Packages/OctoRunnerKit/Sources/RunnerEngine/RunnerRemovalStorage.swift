import Darwin
import Foundation
import SyncKit

/// Issues a snapshot of the exact app-owned directories reviewed in the dialog.
public actor RunnerRemovalStorage {
    public struct Installation: Sendable {
        fileprivate let root: URL
        fileprivate let source: RunnerMigrationSource
        fileprivate let rootIdentity: stat
    }

    public struct Paths: Sendable {
        public let root: URL
        public let work: URL
        fileprivate let source: RunnerMigrationSource
        fileprivate let rootIdentity: stat
        fileprivate let workspaceIdentity: stat?
    }

    private let managedRoot: URL
    private let workspaceBase: URL
    private let trash: @Sendable (URL) throws -> Void

    public init() {
        self.init(managedRoot: WorkspaceCleanerActor.managedBaseDirectory,
            workspaceBase: RunnerWorkspaceDirectory.base, trash: {
                try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
            })
    }

    init(managedRoot: URL, workspaceBase: URL, trash: @escaping @Sendable (URL) throws -> Void) {
        self.managedRoot = managedRoot
        self.workspaceBase = workspaceBase
        self.trash = trash
    }

    public func inspectInstallation(root: URL, registration: LocalDotRunnerConfig) throws -> Installation {
        try RunnerProvisionerActor.validateRunnerName(registration.agentName)
        let expected = managedRoot.appending(path: registration.agentName)
        guard root.isFileURL,
              root.pathComponents == expected.pathComponents,
              let rootIdentity = try identity(at: expected) else { throw RunnerSupervisionError.notManaged }
        let source = try RunnerMigrationSource.inspect(expected)
        guard source.configuration.agentId == registration.agentId,
              source.configuration.agentName == registration.agentName,
              RunnerMigrationPreflight.matchesScope(registration.gitHubUrl, actual: source.configuration.gitHubUrl) else {
            throw RunnerSupervisionError.notManaged
        }

        return Installation(root: expected, source: source, rootIdentity: rootIdentity)
    }

    public func revalidateInstallation(_ installation: Installation) throws {
        guard RunnerDirectoryFiles.sameFile(try identity(at: installation.root), as: installation.rootIdentity) else {
            throw RunnerSupervisionError.notManaged
        }
        try installation.source.revalidate()
    }

    public func inspect(root: URL, registration: LocalDotRunnerConfig) throws -> Paths {
        try inspect(installation: inspectInstallation(root: root, registration: registration))
    }

    public func inspect(installation: Installation) throws -> Paths {
        try revalidateInstallation(installation)
        let expected = installation.root
        let source = installation.source
        let rootIdentity = installation.rootIdentity
        let external = RunnerWorkspaceDirectory.location(for: expected, in: workspaceBase)
        switch source.configuration.workFolder {
        case "_work":
            return Paths(root: expected, work: expected.appending(path: "_work"),
                source: source, rootIdentity: rootIdentity, workspaceIdentity: nil)
        case LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: external):
            let base = RunnerDirectoryFiles.openDirectory(workspaceBase)
            guard base >= 0 else { throw RunnerSupervisionError.notManaged }
            defer { close(base) }
            let workspace = try identity(at: external)
            guard RunnerWorkspaceDirectory.isPrivate(RunnerDirectoryFiles.info(of: base)),
                  workspace == nil || RunnerWorkspaceDirectory.isPrivate(workspace) else {
                throw RunnerSupervisionError.notManaged
            }
            return Paths(root: expected, work: external, source: source, rootIdentity: rootIdentity, workspaceIdentity: workspace)
        default:
            throw RunnerSupervisionError.notManaged
        }
    }

    public func moveToTrash(_ paths: Paths) throws {
        if try identity(at: paths.root) == nil {
            if paths.work.deletingLastPathComponent().pathComponents == workspaceBase.pathComponents,
               try identity(at: paths.work) != nil { throw RunnerSupervisionError.notManaged }
            return
        }
        try paths.source.revalidate()
        if paths.work.deletingLastPathComponent().pathComponents == workspaceBase.pathComponents {
            if let workspaceIdentity = paths.workspaceIdentity {
                try stageAndTrash(paths.work, expected: workspaceIdentity)
            } else if try identity(at: paths.work) != nil {
                throw RunnerSupervisionError.notManaged
            }
        }
        try stageAndTrash(paths.root, expected: paths.rootIdentity)
    }

    private func identity(at path: URL) throws -> stat? {
        let parent = RunnerDirectoryFiles.openDirectory(path.deletingLastPathComponent())
        guard parent >= 0 else { throw RunnerSupervisionError.notManaged }
        defer { close(parent) }
        guard let info = RunnerDirectoryFiles.info(path.lastPathComponent, in: parent) else {
            if errno == ENOENT { return nil }
            throw RunnerSupervisionError.notManaged
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              info.st_mode & (S_IWGRP | S_IWOTH) == 0 else { throw RunnerSupervisionError.notManaged }
        return info
    }

    private func stageAndTrash(_ path: URL, expected: stat) throws {
        let parentURL = path.deletingLastPathComponent()
        let parent = RunnerDirectoryFiles.openDirectory(parentURL)
        guard parent >= 0 else { throw RunnerSupervisionError.notManaged }
        defer { close(parent) }
        let name = path.lastPathComponent
        guard let current = RunnerDirectoryFiles.info(name, in: parent) else {
            if errno == ENOENT { return }
            throw RunnerSupervisionError.notManaged
        }
        guard RunnerDirectoryFiles.sameFile(current, as: expected) else { throw RunnerSupervisionError.notManaged }

        // Move via the verified directory descriptors. Keep the original name
        // inside a private staging directory so Finder displays it in the Trash.
        let stagingName = ".octorunner-trash-" + UUID().uuidString
        guard mkdirat(parent, stagingName, 0o700) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { _ = unlinkat(parent, stagingName, AT_REMOVEDIR) }
        let staging = RunnerDirectoryFiles.openChild(stagingName, in: parent)
        guard staging >= 0 else { throw RunnerSupervisionError.notManaged }
        defer { close(staging) }
        guard renameatx_np(parent, name, staging, name, UInt32(RENAME_EXCL)) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            guard RunnerDirectoryFiles.sameFile(RunnerDirectoryFiles.info(name, in: staging), as: expected) else {
                throw RunnerSupervisionError.notManaged
            }
            try trash(parentURL.appending(path: stagingName).appending(path: name))
        } catch {
            // A failed Trash operation should leave the data at the original path.
            if renameatx_np(staging, name, parent, name, UInt32(RENAME_EXCL)) != 0 {
                throw RunnerRemovalStorageError.restoreFailed(parentURL.appending(path: stagingName).appending(path: name))
            }
            throw error
        }
    }
}

public enum RunnerRemovalStorageError: Error {
    case restoreFailed(URL)
}
