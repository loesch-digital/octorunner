import CoreModels
import Darwin
import Foundation

/// Stops a directly managed runner that outlived the app session that started it.
/// Every identity is read again right before the signal, without a suspension in between.
public enum LeftoverRunnerProcess {
    public static func stop(_ configuration: ManagedRunnerConfiguration, listenerPID: Int32,
                     timeout: Duration = .seconds(35)) async throws {
        guard try await LaunchAgentServiceStateReader().isUnloaded(
            label: RunnerServiceLabel.forRunner(named: configuration.name)) else { throw RunnerSupervisionError.notManaged }
        let group = try orphanedGroup(of: listenerPID, in: configuration.rootDirectory)
        guard kill(-group, SIGTERM) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
        let deadline = ContinuousClock.now + timeout
        while kill(-group, 0) == 0 {
            guard ContinuousClock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
            // The signal is already sent, so its result matters even to a cancelled caller.
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { throw CancellationError() }
        }
    }

    /// The process group that OctoRunner created for this folder. A runner started in a terminal
    /// still has its shell as parent and is refused, as is every process of another user or folder.
    static func orphanedGroup(of listenerPID: Int32, in rootDirectory: URL) throws -> pid_t {
        guard let root = realPath(rootDirectory.path), listenerPID > 1,
              let executable = executablePath(listenerPID),
              executable.hasPrefix(root + "/bin"), executable.hasSuffix("/Runner.Listener") else {
            throw RunnerSupervisionError.notManaged
        }
        let group = getpgid(listenerPID)
        guard group > 1, group != getpgrp() else { throw RunnerSupervisionError.notManaged }
        var pid = listenerPID
        for _ in 0..<8 {
            guard let info = info(pid), info.pbi_uid == getuid() else { throw RunnerSupervisionError.notManaged }
            let parent = pid_t(info.pbi_ppid)
            if parent == 1 {
                guard workingDirectory(pid) == root else { throw RunnerSupervisionError.notManaged }
                return group
            }
            guard getpgid(parent) == group else { throw RunnerSupervisionError.notManaged }
            pid = parent
        }
        throw RunnerSupervisionError.notManaged
    }

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        return length > 0 ? String(decoding: path.prefix(Int(length)), as: UTF8.self) : nil
    }

    private static func workingDirectory(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
