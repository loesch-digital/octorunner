import Darwin
import Foundation

public actor LeftoverProcessMonitor {
    private struct Observation {
        let process: RunnerProcessMetadata
        let target: LeftoverTarget
        let since: Double
        let firstSample: Date
        let lastUptime: Double
        let lastSample: Date
    }

    private let backend: any LeftoverProcessBackend
    private let userID: UInt32
    private let exitTimeout: Duration
    private var observed: [ProcessIdentity: Observation] = [:]

    public init() {
        self.init(backend: SystemRunnerProcessBackend(), userID: geteuid())
    }

    init(backend: any LeftoverProcessBackend, userID: UInt32, exitTimeout: Duration = .seconds(2)) {
        self.backend = backend
        self.userID = userID
        self.exitTimeout = exitTimeout
    }

    public func snapshot(targets: [LeftoverTarget]) throws -> [InspectedRunnerProcess] {
        let previous = observed
        // Every missing or failed observation breaks continuity, including a failed confirmation.
        observed.removeAll()
        try Task.checkCancellation()
        guard targets.contains(where: \.managed) else { return [] }
        let folders = targets.compactMap(resolved)
        guard folders.count == targets.count, Set(folders.map(\.runner.id)).count == folders.count else { return [] }

        let sample = try backend.leftoverSample()
        let table = Dictionary(grouping: sample.processes, by: \.identity.pid)
        var busy = Set<String>()
        for process in sample.processes where process.executablePath.hasSuffix("/Runner.Worker") {
            // A linked executable can hide the installation it was launched from.
            guard let root = RunnerProcessTree.runnerRoot(process.executablePath),
                  folders.contains(where: { $0.runner.rootPath == root }) else { return [] }
            busy.insert(root)
        }
        let idle = folders.filter { target in
            target.managed && !busy.contains(target.runner.rootPath) && !target.overlapsAnotherRunner(in: folders)
        }
        guard !idle.isEmpty else { return [] }
        var result: [InspectedRunnerProcess] = []
        var next: [ProcessIdentity: Observation] = [:]
        for process in sample.processes {
            try Task.checkCancellation()
            guard hasDetachedAncestry(process, table: table),
                  let cwd = backend.workingDirectory(of: process), cwd.hasPrefix("/"),
                  let target = idle.first(where: { $0.contains(process.executablePath, cwd) }),
                  folders.count(where: { $0.contains(process.executablePath, cwd) }) == 1 else { continue }
            let prior = previous[process.identity]
            var since = sample.uptime
            var firstSample = sample.sampledAt
            if let prior, prior.target == target, prior.process.hasSameIdentityAndLocation(as: process),
               (0...120).contains(sample.uptime - prior.lastUptime),
               (0...120).contains(sample.sampledAt.timeIntervalSince(prior.lastSample)) {
                since = prior.since
                firstSample = prior.firstSample
            }
            next[process.identity] = Observation(process: process, target: target, since: since, firstSample: firstSample,
                                                 lastUptime: sample.uptime, lastSample: sample.sampledAt)
            if sample.uptime - since >= 600 {
                result.append(InspectedRunnerProcess(runner: target.runner, metadata: process,
                                                     cpuPercent: nil, sampledAt: sample.sampledAt))
            }
        }
        observed = next
        return result.sorted { $0.id.pid < $1.id.pid }
    }

    private func resolved(_ target: LeftoverTarget) -> LeftoverTarget? {
        guard let work = backend.canonicalPath(target.workPath), work != "/",
              let root = backend.canonicalPath(target.runner.rootPath), root != "/",
              !root.hasPrefix(work + "/"), root != work else { return nil }
        // A replaced workspace link must never turn a shared directory into a managed workspace.
        if target.managed {
            guard target.workPath == work || target.workPath == work + "/", target.runner.rootPath == root else { return nil }
        }
        let runner = RunnerProcessTarget(id: target.runner.id, name: target.runner.name, rootPath: root)
        return LeftoverTarget(runner: runner, workPath: work, managed: target.managed)
    }

    private func hasDetachedAncestry(_ process: RunnerProcessMetadata, table: [Int32: [RunnerProcessMetadata]]) -> Bool {
        var current = process
        var visited = Set<Int32>()
        while true {
            let id = current.identity
            guard id.pid > 1, id.pid != getpid(), visited.insert(id.pid).inserted,
                  table[id.pid]?.count == 1, id.startSeconds > 0, id.startMicroseconds < 1_000_000,
                  current.userID == userID, current.executablePath.hasPrefix("/"),
                  !current.executablePath.hasSuffix("/Runner.Listener"),
                  !current.executablePath.hasSuffix("/Runner.Worker") else { return false }
            if current.parentPID == 1 { return true }
            guard let parent = table[current.parentPID]?.first, parent.identity.startedAt <= id.startedAt else { return false }
            current = parent
        }
    }

    public func terminate(_ process: InspectedRunnerProcess, targets: [LeftoverTarget]) async throws -> Bool {
        let fresh = try snapshot(targets: targets)
        let folders = targets.compactMap(resolved)
        guard let match = fresh.first(where: { $0.id == process.id }), match.runner == process.runner,
              match.metadata.hasSameIdentityAndLocation(as: process.metadata),
              let evidence = observed[process.id], process.sampledAt >= evidence.firstSample,
              folders.count == targets.count, folders.contains(evidence.target),
              !evidence.target.overlapsAnotherRunner(in: folders),
              let cwd = backend.workingDirectory(of: match.metadata), cwd.hasPrefix("/"),
              evidence.target.contains(match.metadata.executablePath, cwd),
              folders.count(where: { $0.contains(match.metadata.executablePath, cwd) }) == 1 else {
            observed.removeValue(forKey: process.id)
            throw RunnerProcessError.changedOrUnattributed
        }
        try Task.checkCancellation()
        try backend.requestTermination(of: match.metadata)
        observed.removeValue(forKey: process.id)
        let deadline = ContinuousClock.now + exitTimeout
        while !backend.hasExited(process.id) {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
}

private extension LeftoverTarget {
    func overlapsAnotherRunner(in folders: [LeftoverTarget]) -> Bool {
        folders.contains { other in
            guard other.runner.id != runner.id else { return false }
            return other.runner.rootPath == runner.rootPath || overlaps(other.runner.rootPath) || overlaps(other.workPath)
        }
    }

    private func overlaps(_ path: String) -> Bool {
        path == workPath || path.hasPrefix(workPath + "/") || workPath.hasPrefix(path + "/")
    }

    func contains(_ executable: String, _ directory: String) -> Bool {
        executable.hasPrefix(workPath + "/") || directory == workPath || directory.hasPrefix(workPath + "/")
    }
}
