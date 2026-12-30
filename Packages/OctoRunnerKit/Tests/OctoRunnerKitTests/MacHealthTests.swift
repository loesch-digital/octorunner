import Foundation
import Testing
@testable import TelemetryKit

struct MacHealthTests {
    private let service = ProcessIdentity(pid: 42, startSeconds: 100, startMicroseconds: 1)
    private let replacement = ProcessIdentity(pid: 42, startSeconds: 100, startMicroseconds: 2)

    @Test func privilegedRequestHasOneFixedTargetAndRechecksAfterAuthorization() throws {
        for pid: Int32 in [-1, 0, 1] {
            #expect(ServiceRestart.script(for: .init(pid: pid, startSeconds: 100, startMicroseconds: 1)) == nil)
        }
        let script = try #require(ServiceRestart.script(for: service))
        #expect(script.contains("with administrator privileges"))
        #expect(script.contains("/bin/kill -TERM 42"))
        #expect(script.contains("/bin/ps -p 42"))
        #expect(script.contains("Runner"))
        #expect(script.contains("xcodebuild"))
        #expect(script.contains(SystemMacHealthSampler.servicePath))
    }

    @Test func authorizationScriptParsesAndRechecksIdleStateWithoutPrivileges() throws {
        let source = try #require(ServiceRestart.script(for: service))
        // Compile only. Exercise the guard separately with fixture data and no signal command.
        let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appendingPathExtension("scpt")
        defer { try? FileManager.default.removeItem(at: temp) }
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        compiler.arguments = ["-o", temp.path, "-e", source]
        try compiler.run()
        compiler.waitUntilExit()
        #expect(compiler.terminationStatus == 0)
        let command = try #require(source.components(separatedBy: "do shell script \"").last?
            .components(separatedBy: "\" with administrator privileges").first)
            .replacingOccurrences(of: "\\\"", with: "\"")
        let path = SystemMacHealthSampler.servicePath
        for (uid, workers, expected) in [(0, 0, "busy"), (501, 1, "changed"), (0, 1, "sent")] {
            let mock = command.components(separatedBy: "; ").map { part in
                if part.hasPrefix("start=") { return "start='Thu Jan  1 00:01:40 1970'" }
                if part.hasPrefix("current=") { return "current='Thu Jan  1 00:01:40 1970    \(uid) \(path)'" }
                if part.hasPrefix("/usr/bin/pgrep") { return "(exit \(workers)) && { echo busy" }
                if part.hasPrefix("/bin/kill") { return ":" }
                return part
            }.joined(separator: "; ")
            try #require(!mock.contains("/bin/kill") && !mock.contains("osascript"))
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", mock]
            let output = Pipe()
            shell.standardOutput = output
            try shell.run()
            shell.waitUntilExit()
            #expect(shell.terminationStatus == 0)
            let data = output.fileHandleForReading.readDataToEndOfFile()
            #expect(String(decoding: data, as: UTF8.self) == expected + "\n")
        }
    }

    @Test("top MEM uses binary units and a PID-specific row")
    func topUnits() {
        for (value, bytes): (String, UInt64) in [
            ("0B", 0), ("5376K", 5_505_024), ("11M", 11_534_336),
            ("60G", 64_424_509_440), ("1T", 1_099_511_627_776)
        ] {
            let output = "PhysMem: 23G used\n\nPID  MEM  \n42  \(value)\n"
            #expect(SystemMacHealthSampler.footprint(in: output, pid: 42) == bytes)
        }
    }

    @Test("Unrecognized top output never becomes a reading")
    func malformedTop() {
        for output in ["", "42 11M", "PID MEM\n41 11M", "PID MEM\n42", "PID MEM\n42 -1M",
                       "PID MEM\n42 12MB", "PID MEM\n42 18446744073709551615T",
                       "PID MEM\n42 1M extra", "PID MEM\n42 1M\n42 2M"] {
            #expect(SystemMacHealthSampler.footprint(in: output, pid: 42) == nil)
        }
    }

    @Test("PID reuse or disappearance during top invalidates the measurement")
    func changedDuringTop() {
        for after in [service, replacement, nil] {
            var current: ProcessIdentity? = service
            let result = SystemMacHealthSampler.readFootprint(identity: { current }, top: { pid in
                current = after
                return "PID MEM\n\(pid) 11M"
            })
            #expect(result.bytes == (after == service ? 11_534_336 : nil))
            #expect(result.identity == (after == service ? service : nil))
        }
    }

    @Test("Three consecutive high samples warn once until recovery")
    func warningEpisode() {
        var warning = FootprintWarning()
        let readings: [UInt64?] = [11, 11, 10, 11, 11, nil, 11, 11, 11, 11, nil, 11, 11, 11, 10, 11, 11, 11]
        var alerts: [Int] = []
        for (index, bytes) in readings.enumerated() {
            if warning.observe(sample(service, bytes), threshold: 10) { alerts.append(index) }
            #expect(warning.isActive == ((8...13).contains(index) || index == 17))
        }
        #expect(alerts == [8, 17])
    }

    @Test("Changing the threshold starts a fresh streak without repeating an active alert")
    func thresholdChanges() {
        var warning = FootprintWarning()
        var alerts: [Int] = []
        for (index, threshold) in [10, 10, 5, 5, 9, 9, 9, 8, 8, 8].enumerated() {
            if warning.observe(sample(service, 11), threshold: UInt64(threshold)) { alerts.append(index) }
        }
        #expect(alerts == [6])
        #expect(warning.isActive)
    }

    @Test("Unknown identity preserves the episode, a new process starts its own streak")
    func changedIdentity() {
        var warning = FootprintWarning()
        let identities = [service, service, nil, service, service, service, nil, replacement, replacement, replacement]
        var alerts: [Int] = []
        for (index, identity) in identities.enumerated() {
            if warning.observe(sample(identity, 11), threshold: 10) { alerts.append(index) }
            #expect(warning.isActive == ([5, 6, 9].contains(index)))
        }
        #expect(alerts == [5, 9])
    }

    private func sample(_ identity: ProcessIdentity?, _ bytes: UInt64?) -> MacHealthSample {
        MacHealthSample(sampledAt: .now, identity: identity, footprintBytes: bytes,
                        swapUsedBytes: nil, swapTotalBytes: nil)
    }
}
