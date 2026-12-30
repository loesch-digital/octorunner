import CoreModels
import CryptoKit
import Darwin
import Foundation
import SyncKit

public enum RunnerWorkspaceDirectory {
    /// Only the two layouts provisioned by this app can establish process ownership.
    public static func isManaged(rootPath: String, workPath: String) -> Bool {
        let root = URL(filePath: rootPath, directoryHint: .isDirectory)
        guard root.standardizedFileURL.path == rootPath,
              root.deletingLastPathComponent().path == AppIdentity.managedRunnersDirectory.path else { return false }
        return workPath == root.appending(path: "_work").path || workPath == location(for: root, in: base).path
    }

    struct Reservation: Sendable {
        let url: URL
        let identity: stat

        var isCurrent: Bool {
            let folder = RunnerDirectoryFiles.openDirectory(url)
            guard folder >= 0 else { return false }
            defer { close(folder) }
            let info = RunnerDirectoryFiles.info(of: folder)
            return matches(info)
        }

        private func matches(_ info: stat?) -> Bool {
            guard let info, RunnerWorkspaceDirectory.isPrivate(info) else { return false }
            return RunnerMigrationRecovery.Artifact.fingerprint(of: info) == .fingerprint(of: identity)
        }

        func publish(to destination: URL) throws -> Self {
            let parent = url.deletingLastPathComponent()
            let base = RunnerDirectoryFiles.openDirectory(parent)
            guard base >= 0 else { throw RunnerEngineError.invalidWorkspacePath }
            defer { close(base) }
            guard parent.path == destination.deletingLastPathComponent().path,
                  RunnerWorkspaceDirectory.isPrivate(RunnerDirectoryFiles.info(of: base)),
                  matches(RunnerDirectoryFiles.info(url.lastPathComponent, in: base)) else {
                throw RunnerEngineError.invalidWorkspacePath
            }
            guard renameatx_np(base, url.lastPathComponent, base, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw RunnerEngineError.runnerDirectoryAlreadyExists }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return Reservation(url: destination, identity: identity)
        }

        @discardableResult
        func discardIfEmpty() -> Bool {
            let base = RunnerDirectoryFiles.openDirectory(url.deletingLastPathComponent())
            guard base >= 0 else { return false }
            defer { close(base) }
            let name = url.lastPathComponent
            guard matches(RunnerDirectoryFiles.info(name, in: base)) else { return false }
            return unlinkat(base, name, AT_REMOVEDIR) == 0
        }
    }

    static var base: URL {
        URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
            .appending(path: "Library/\(AppIdentity.workspacesDirectoryName)", directoryHint: .isDirectory)
    }

    static func location(for instanceRoot: URL, in base: URL) -> URL {
        // Runner names may contain spaces and punctuation. The complete installation
        // path identifies a runner without carrying those characters into Bash arguments.
        let path = LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: instanceRoot)
            .precomposedStringWithCanonicalMapping
        let key = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return base.appending(path: key, directoryHint: .isDirectory)
    }

    private static func stagingLocation(_ id: UUID, in base: URL) -> URL {
        base.appending(path: ".migration-\(id.uuidString)", directoryHint: .isDirectory)
    }

    static func reserve(for instanceRoot: URL, in base: URL, stagingID: UUID? = nil) throws -> Reservation {
        let path = base.path(percentEncoded: false)
        guard base.isFileURL, path.hasPrefix("/"), !path.contains(where: \.isWhitespace) else {
            throw RunnerEngineError.invalidWorkspacePath
        }
        let parent = RunnerDirectoryFiles.openDirectory(base.deletingLastPathComponent())
        guard parent >= 0 else { throw RunnerEngineError.invalidWorkspacePath }
        defer { close(parent) }
        if mkdirat(parent, base.lastPathComponent, 0o700) != 0, errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let baseFD = RunnerDirectoryFiles.openChild(base.lastPathComponent, in: parent)
        guard baseFD >= 0 else { throw RunnerEngineError.invalidWorkspacePath }
        defer { close(baseFD) }
        guard isPrivate(RunnerDirectoryFiles.info(of: baseFD)) else { throw RunnerEngineError.invalidWorkspacePath }
        let workspace = stagingID.map { stagingLocation($0, in: base) } ?? location(for: instanceRoot, in: base)
        let name = workspace.lastPathComponent
        guard mkdirat(baseFD, name, 0o700) == 0 else {
            if errno == EEXIST { throw RunnerEngineError.runnerDirectoryAlreadyExists }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard let info = RunnerDirectoryFiles.info(name, in: baseFD), isPrivate(info) else {
            throw RunnerEngineError.invalidWorkspacePath
        }
        return Reservation(url: workspace, identity: info)
    }

    static func recover(for instanceRoot: URL, in base: URL,
                        matching artifact: RunnerMigrationRecovery.Artifact?, stagingID: UUID? = nil) throws -> Reservation? {
        let workspace = stagingID.map { stagingLocation($0, in: base) } ?? location(for: instanceRoot, in: base)
        let baseFD = RunnerDirectoryFiles.openDirectory(base)
        guard baseFD >= 0 else {
            if errno == ENOENT { return nil }
            throw RunnerMigrationError.recoveryRequired
        }
        defer { close(baseFD) }
        guard isPrivate(RunnerDirectoryFiles.info(of: baseFD)) else { throw RunnerMigrationError.recoveryRequired }
        guard let info = RunnerDirectoryFiles.info(workspace.lastPathComponent, in: baseFD) else {
            if errno == ENOENT { return nil }
            throw RunnerMigrationError.recoveryRequired
        }
        guard isPrivate(info), artifact.map({ RunnerMigrationRecovery.Artifact.fingerprint(of: info) == $0 }) ?? (stagingID != nil) else {
            throw RunnerMigrationError.recoveryRequired
        }
        return Reservation(url: workspace, identity: info)
    }

    static func isPrivate(_ info: stat?) -> Bool {
        guard let info else { return false }
        return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
            && info.st_mode & (S_IRWXG | S_IRWXO) == 0
    }
}
