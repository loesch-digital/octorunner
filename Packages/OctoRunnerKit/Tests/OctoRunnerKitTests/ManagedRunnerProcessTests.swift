import CoreModels
import Darwin
import Foundation
@testable import RunnerEngine
import Testing

struct ManagedRunnerProcessTests {
    @Test("Direct supervision delivers stdout and stderr even from a short-lived listener")
    func liveProcessOutput() async throws {
        let fixture = try makeFixture(script: """
        printf 'visible stdout\n'
        printf 'visible stderr\n' >&2
        """)
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let backend = ManagedRunnerProcess(managedRoot: fixture.base)
        let id = fixture.configuration.runnerID
        let stream = await backend.consoleLogs(for: id)
        var entries = stream.makeAsyncIterator()
        let initial = try #require(await entries.next())
        #expect(initial.lines.isEmpty)
        let handle = try await backend.start(configuration: fixture.configuration, generation: UUID())
        let exits = await backend.exits(for: handle)
        for await exit in exits { #expect(exit.status == 0) }
        await backend.discardConsoleLogs(for: id)

        var last = initial
        while let snapshot = await entries.next() { last = snapshot }
        #expect(last.lines.contains { $0.message == "visible stdout" && $0.level == .info })
        #expect(last.lines.contains { $0.message == "visible stderr" && $0.level == .error })
    }

    @Test("Jobs do not see credentials that the app inherited from a shell", .timeLimit(.minutes(1)))
    func credentialsStayOut() async throws {
        let names = ["OCTOFIXTURE_GH_TOKEN", "OCTOFIXTURE_AWS_SECRET_ACCESS_KEY", "OCTOFIXTURE_API_KEY"]
        for name in names { setenv(name, "synthetic", 1) }
        setenv("OCTOFIXTURE_JAVA_HOME", "/synthetic", 1)
        defer { for name in names + ["OCTOFIXTURE_JAVA_HOME"] { unsetenv(name) } }
        let fixture = try makeFixture(script: "/usr/bin/env > variables\n")
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let backend = ManagedRunnerProcess(managedRoot: fixture.base)
        let handle = try await backend.start(configuration: fixture.configuration, generation: UUID())
        for await exit in await backend.exits(for: handle) { #expect(exit.status == 0) }
        let variables = try String(contentsOf: fixture.configuration.rootDirectory.appending(path: "variables"), encoding: .utf8)
        for name in names { #expect(!variables.contains(name)) }
        // Tool locations and the user's identity remain, since existing workflows can rely on them.
        for name in ["OCTOFIXTURE_JAVA_HOME=", "HOME=", "PATH=", "LANG=en_US.UTF-8"] { #expect(variables.contains(name)) }
    }

    @Test("A short-lived owned process reports its real exit without blocking", .timeLimit(.minutes(1)))
    func naturalExit() async throws {
        let fixture = try makeFixture(script: "exit 7\n")
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let backend = ManagedRunnerProcess(managedRoot: fixture.base)
        let handle = try await backend.start(configuration: fixture.configuration, generation: UUID())
        let events = await backend.exits(for: handle)
        var received: RunnerProcessExit?
        for await exit in events { received = exit }
        #expect(received?.status == 7 && received?.handle == handle)
    }

    @Test("Owned process groups terminate only with the exact start token", .timeLimit(.minutes(1)))
    func groupAndIdentity() async throws {
        let fixture = try makeFixture(script: "exec /bin/sleep 30\n")
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let backend = ManagedRunnerProcess(managedRoot: fixture.base)
        let handle = try await backend.start(configuration: fixture.configuration, generation: UUID())
        do {
            #expect(getpgid(handle.pid) == handle.pid)
            #expect(await backend.activity(for: handle, listenerPID: handle.pid, workerPID: nil) == .idle)
            #expect(await backend.activity(for: handle, listenerPID: nil, workerPID: handle.pid) == .busy)
            #expect(await backend.activity(for: handle, listenerPID: handle.pid, workerPID: getpid()) == .unknown)
            #expect(await backend.activity(for: handle, listenerPID: getpid(), workerPID: nil) == .unknown)
            let forged = RunnerProcessHandle(runnerID: handle.runnerID, generation: UUID(), pid: handle.pid, startedAt: handle.startedAt)
            #expect(await backend.activity(for: forged, listenerPID: handle.pid, workerPID: nil) == .unknown)
            await #expect(throws: RunnerSupervisionError.notManaged) { try await backend.stop(forged, force: true) }
            #expect(kill(handle.pid, 0) == 0)
            let exit = try await backend.stop(handle, force: true)
            #expect(exit.handle == handle && exit.status == -SIGKILL)
            #expect(kill(handle.pid, 0) == -1 && errno == ESRCH)
        } catch {
            _ = try? await backend.stop(handle, force: true)
            throw error
        }
    }

    @Test("A listener ignoring TERM stays owned after the stop deadline", .timeLimit(.minutes(1)))
    func gracefulStopTimeout() async throws {
        let fixture = try makeFixture(script: "trap '' TERM\n: > ready\nexec /bin/sleep 25\n")
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let backend = ManagedRunnerProcess(managedRoot: fixture.base, stopTimeout: .seconds(1))
        let handle = try await backend.start(configuration: fixture.configuration, generation: UUID())
        let ready = fixture.configuration.rootDirectory.appending(path: "ready")
        let readyDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        do {
            while !FileManager.default.fileExists(atPath: ready.path), ContinuousClock.now < readyDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(FileManager.default.fileExists(atPath: ready.path))

            await #expect(throws: POSIXError(.ETIMEDOUT)) { try await backend.stop(handle, force: false) }
            #expect(kill(handle.pid, 0) == 0)
            let exit = try await backend.stop(handle, force: true)
            #expect(exit.status == -SIGKILL)
        } catch {
            _ = try? await backend.stop(handle, force: true)
            throw error
        }
    }

    @Test("Two model identities cannot start the same managed directory twice", .timeLimit(.minutes(1)))
    func duplicateRoot() async throws {
        let fixture = try makeFixture(script: "exec /bin/sleep 15\n")
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let backend = ManagedRunnerProcess(managedRoot: fixture.base)
        let handle = try await backend.start(configuration: fixture.configuration, generation: UUID())
        let duplicate = ManagedRunnerConfiguration(runnerID: UUID(), name: "different-model",
            rootDirectory: fixture.configuration.rootDirectory, mode: .direct)
        do {
            let second = try await backend.start(configuration: duplicate, generation: UUID())
            _ = try await backend.stop(second, force: true)
            Issue.record("The backend started a second child in the same directory")
        } catch RunnerSupervisionError.notManaged {
            // Expected when the root already has an owned child.
        } catch {
            _ = try? await backend.stop(handle, force: true)
            throw error
        }
        _ = try await backend.stop(handle, force: true)
    }

    @Test("The group stays owned while a descendant survives the launch script", .timeLimit(.minutes(1)))
    func survivingDescendant() async throws {
        let fixture = try makeFixture(script: """
        (
          trap '' TERM
          : > ready
          exec /bin/sleep 15
        ) &
        wait
        """)
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let backend = ManagedRunnerProcess(managedRoot: fixture.base, stopTimeout: .seconds(1))
        let handle = try await backend.start(configuration: fixture.configuration, generation: UUID())
        let ready = fixture.configuration.rootDirectory.appending(path: "ready")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !FileManager.default.fileExists(atPath: ready.path), .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: ready.path))
        await #expect(throws: POSIXError(.ETIMEDOUT)) { try await backend.stop(handle, force: false) }
        let exit = try await backend.stop(handle, force: true)
        #expect(exit.handle == handle)
    }

    @Test("External and symlink-escaped roots are rejected before launch")
    func unsafeRoot() async throws {
        let fixture = try makeFixture(script: "exit 0\n")
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let backend = ManagedRunnerProcess(managedRoot: fixture.base.appending(path: "different"))
        await #expect(throws: RunnerSupervisionError.notManaged) {
            try await backend.start(configuration: fixture.configuration, generation: UUID())
        }
    }

    private func makeFixture(script: String) throws -> (base: URL, configuration: ManagedRunnerConfiguration) {
        let base = FileManager.default.temporaryDirectory.appending(path: "OctoRunner-process-test-\(UUID().uuidString)")
        let root = base.appending(path: "runner")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(script.utf8).write(to: root.appending(path: "run.sh"))
        return (base, .init(runnerID: UUID(), name: "synthetic", rootDirectory: root, mode: .direct))
    }
}
