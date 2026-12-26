import Darwin
import Foundation

/// Reads process metadata only; never opens a runner directory or log file.
/// libproc answers in the kernel, so no helper process can hang or fail to start on an overloaded Mac.
public actor RunnerProcessSampler: RunnerProcessSampling {
    public init() {}

    public func sample() throws -> [String: RunnerProcessPresence] {
        try Task.checkCancellation()
        return Self.presence(of: try Self.executablePaths().flatMap { process in
            // The kernel resolves links in the path. Runner folders are known under the path that the user chose,
            // so a runner below a linked folder counts under both.
            guard Self.isRunnerProcess(process.path), let launched = Self.launchPath(process.pid),
                  launched != process.path else { return [process] }
            return [process, (process.pid, launched)]
        })
    }

    private static func executablePaths() throws -> [(pid: Int32, path: String)] {
        let bytes = proc_listallpids(nil, 0)
        guard bytes > 0 else { throw CocoaError(.fileReadUnknown) }
        // Leaves room for processes that start between the two calls.
        var pids = [Int32](repeating: 0, count: Int(bytes) + 512)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride))
        guard count > 0 else { throw CocoaError(.fileReadUnknown) }
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(count)).compactMap { pid in
            guard pid > 0 else { return nil }
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { return nil }
            return (pid, String(decoding: buffer.prefix(Int(length)), as: UTF8.self))
        }
    }

    private static func isRunnerProcess(_ path: String) -> Bool {
        path.hasSuffix("/Runner.Listener") || path.hasSuffix("/Runner.Worker")
    }

    /// The path the process was started with. Arguments and environment, which follow in the same buffer, are not read.
    private static func launchPath(_ pid: Int32) -> String? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let path = buffer[MemoryLayout<Int32>.size..<size].prefix { $0 != 0 }
        return String(decoding: path, as: UTF8.self)
    }

    static func presence(of processes: [(pid: Int32, path: String)]) -> [String: RunnerProcessPresence] {
        var result: [String: RunnerProcessPresence] = [:]
        for (pid, executable) in processes {
            guard executable.hasPrefix("/"), isRunnerProcess(executable) else { continue }
            let listener = executable.hasSuffix("/Runner.Listener")
            let binaryDirectory = URL(fileURLWithPath: executable).deletingLastPathComponent()
            // Runner self-updates can leave a Worker executing from bin.X.Y.Z
            // while its Listener is reached through bin. Both share one root.
            let directoryName = binaryDirectory.lastPathComponent
            guard directoryName == "bin" || directoryName.wholeMatch(of: /bin\.[0-9]+\.[0-9]+\.[0-9]+/) != nil else { continue }
            let root = LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: binaryDirectory.deletingLastPathComponent())
            var presence = result[root] ?? RunnerProcessPresence()
            if listener { presence.listenerPID = pid } else { presence.workerPID = pid }
            result[root] = presence
        }
        return result
    }
}
