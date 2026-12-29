import Darwin
import Foundation

protocol LeftoverProcessBackend: RunnerProcessBackend {
    func leftoverSample() throws -> RunnerProcessSample
    func workingDirectory(of process: RunnerProcessMetadata) -> String?
    func hasExited(_ identity: ProcessIdentity) -> Bool
    func canonicalPath(_ path: String) -> String?
}

extension SystemRunnerProcessBackend: LeftoverProcessBackend {
    func leftoverSample() throws -> RunnerProcessSample {
        try sample(checkWorkers: true)
    }

    func workingDirectory(of process: RunnerProcessMetadata) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let pid = process.identity.pid
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size,
              let current = bsdInfo(pid), matches(current, process.identity),
              current.pbi_uid == process.userID, current.pbi_ppid == process.parentPID else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            guard let end = bytes.firstIndex(of: 0) else { return nil }
            return String(validating: bytes[..<end], as: UTF8.self)
        }
    }

    func hasExited(_ identity: ProcessIdentity) -> Bool {
        if let current = bsdInfo(identity.pid) { return !matches(current, identity) }
        return kill(identity.pid, 0) == -1 && errno == ESRCH
    }

    private func matches(_ info: proc_bsdinfo, _ identity: ProcessIdentity) -> Bool {
        info.pbi_pid == identity.pid && info.pbi_start_tvsec == identity.startSeconds
            && info.pbi_start_tvusec == identity.startMicroseconds
    }

    func canonicalPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingCString: resolved)
    }
}
