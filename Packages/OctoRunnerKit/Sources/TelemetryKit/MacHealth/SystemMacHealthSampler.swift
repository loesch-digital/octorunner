import Darwin
import Foundation

public struct SystemMacHealthSampler: Sendable {
    public init() {}

    public func sample() async -> MacHealthSample {
        // Waiting for top is blocking. Keep it off both the main actor and the cooperative pool.
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let service = Self.readFootprint(identity: Self.serviceIdentity, top: Self.topOutput)
                let swap = Self.swapUsage()
                continuation.resume(returning: MacHealthSample(
                    sampledAt: .now, identity: service.identity, footprintBytes: service.bytes,
                    swapUsedBytes: swap?.xsu_used, swapTotalBytes: swap?.xsu_total
                ))
            }
        }
    }

    static func readFootprint(identity: () -> ProcessIdentity?, top: (Int32) -> String?)
        -> (identity: ProcessIdentity?, bytes: UInt64?) {
        guard let before = identity() else { return (nil, nil) }
        let output = top(before.pid)
        guard identity() == before else { return (nil, nil) }
        return (before, output.flatMap { footprint(in: $0, pid: before.pid) })
    }

    static func footprint(in output: String, pid: Int32) -> UInt64? {
        let lines = output.split(whereSeparator: \.isNewline).suffix(2)
        guard lines.count == 2, lines.first?.split(whereSeparator: \.isWhitespace) == ["PID", "MEM"],
              let fields = lines.last?.split(whereSeparator: \.isWhitespace), fields.count == 2,
              fields[0] == String(pid), let unit = fields[1].last else { return nil }
        let digits = fields[1].dropLast()
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let value = UInt64(digits) else { return nil }
        let factor: UInt64
        switch unit {
        case "B": factor = 1
        case "K": factor = 1 << 10
        case "M": factor = 1 << 20
        case "G": factor = 1 << 30
        case "T": factor = 1 << 40
        default: return nil
        }
        let (bytes, overflow) = value.multipliedReportingOverflow(by: factor)
        return overflow ? nil : bytes
    }

    private static func topOutput(pid: Int32) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        process.arguments = ["-l", "1", "-pid", String(pid), "-stats", "pid,mem"]
        process.environment = ["LC_ALL": "C"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = try output.fileHandleForReading.readToEnd()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let data else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    static let servicePath = "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/FSEvents.framework/Versions/A/Support/fseventsd"

    static func serviceIdentity() -> ProcessIdentity? {
        let size = proc_listpids(UInt32(PROC_UID_ONLY), 0, nil, 0)
        guard size > 0 else { return nil }
        var pids = [Int32](repeating: 0, count: Int(size) / MemoryLayout<Int32>.stride + 256)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(UInt32(PROC_UID_ONLY), 0, buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return nil }
        let executable = Self.servicePath
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(Int(count) / MemoryLayout<Int32>.stride) where pid > 1 {
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            guard length > 0, path.prefix(Int(length)).elementsEqual(executable.utf8) else { continue }
            // PROC_PIDTBSDINFO can be denied for root-owned processes.
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size,
                  info.kp_proc.p_pid == pid, info.kp_eproc.e_ucred.cr_uid == 0 else { return nil }
            let start = info.kp_proc.p_un.__p_starttime
            guard start.tv_sec > 0, start.tv_usec >= 0 else { return nil }
            return ProcessIdentity(pid: pid, startSeconds: UInt64(start.tv_sec), startMicroseconds: UInt64(start.tv_usec))
        }
        return nil
    }

    private static func swapUsage() -> xsw_usage? {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0,
              size == MemoryLayout<xsw_usage>.size else { return nil }
        return swap
    }
}
