import Foundation

public enum ServiceRestartResult: String, Sendable {
    case sent, restarted, busy, changed, cancelled, failed, unverified, auditFailed
}

public enum ServiceRestart {
    public static func request(_ expected: ProcessIdentity) async -> ServiceRestartResult {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27,
              !Task.isCancelled, let source = script(for: expected) else { return .failed }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard SystemMacHealthSampler.serviceIdentity() == expected else {
                    continuation.resume(returning: .changed)
                    return
                }
                continuation.resume(returning: run(source))
            }
        }
    }

    // Only positive kernel integers and a compile-time system path enter the script.
    // The checks inside the privileged command run after the password dialog.
    static func script(for service: ProcessIdentity) -> String? {
        guard service.pid > 1, service.startSeconds > 0, service.startSeconds <= Int64.max else { return nil }
        let pid = service.pid
        let command = """
        export LC_ALL=C TZ=UTC0
        set -ef
        start=$(/bin/date -u -r \(service.startSeconds) '+%a %b %e %T %Y')
        current=$(/bin/ps -p \(pid) -ww -o lstart=,uid=,comm=)
        set -- $start
        expected="$*"
        set -- $current
        [ "$*" = "$expected 0 \(SystemMacHealthSampler.servicePath)" ] || { echo changed; exit 0; }
        /usr/bin/pgrep -x 'Runner[.]Worker|xcodebuild' >/dev/null && { echo busy; exit 0; }
        [ "$?" = 1 ] || exit 1
        /bin/kill -TERM \(pid)
        echo sent
        """
        let literal = command.replacingOccurrences(of: "\n", with: "; ").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        try
            return do shell script "\(literal)" with administrator privileges
        on error number -128
            return "cancelled"
        end try
        """
    }

    private static func run(_ source: String) -> ServiceRestartResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
            let data = try pipe.fileHandleForReading.readToEnd()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let data else { return .failed }
            switch String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
            case "sent": return .sent
            case "cancelled": return .cancelled
            case "busy": return .busy
            case "changed": return .changed
            default: return .failed
            }
        } catch { return .failed }
    }
}
