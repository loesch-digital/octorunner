import CryptoKit
import Darwin
import Foundation
import SyncKit

enum RunnerWorkspaceDirectory {
    struct Reservation: Sendable {
        let url: URL
        let identity: stat

        var isCurrent: Bool {
            let folder = RunnerDirectoryFiles.openDirectory(url)
            guard folder >= 0 else { return false }
            defer { close(folder) }
            let info = RunnerDirectoryFiles.info(of: folder)
            return RunnerDirectoryFiles.sameFile(info, as: identity) && RunnerWorkspaceDirectory.isPrivate(info)
        }

        func discardIfEmpty() {
            let base = RunnerDirectoryFiles.openDirectory(url.deletingLastPathComponent())
            guard base >= 0 else { return }
            defer { close(base) }
            let name = url.lastPathComponent
            guard RunnerDirectoryFiles.sameFile(RunnerDirectoryFiles.info(name, in: base), as: identity) else { return }
            _ = unlinkat(base, name, AT_REMOVEDIR)
        }
    }

    static var base: URL {
        URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
            .appending(path: "Library/OctoRunnerWorkspaces", directoryHint: .isDirectory)
    }

    static func location(for instanceRoot: URL, in base: URL) -> URL {
        // Runner names may contain spaces and punctuation. The complete installation
        // path identifies a runner without carrying those characters into Bash arguments.
        let path = LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: instanceRoot)
            .precomposedStringWithCanonicalMapping
        let key = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return base.appending(path: key, directoryHint: .isDirectory)
    }

    static func reserve(for instanceRoot: URL, in base: URL) throws -> Reservation {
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
        let workspace = location(for: instanceRoot, in: base)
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

    static func isPrivate(_ info: stat?) -> Bool {
        guard let info else { return false }
        return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
            && info.st_mode & (S_IRWXG | S_IRWXO) == 0
    }
}
