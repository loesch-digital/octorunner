import CoreModels
@testable import RunnerEngine
import Testing

struct RunnerRestartPolicyTests {
    @Test("A crash is announced once until a stable run")
    func announcesFirstCrash() {
        var history = RunnerRestartHistory()
        let settings = RunnerRuntimePolicy()
        _ = history.record(settings: settings, uptime: .seconds(1), intentional: false)
        _ = history.record(settings: settings, uptime: .seconds(1), intentional: false)
        let firstCrash = history.markFirstCrash()
        #expect(firstCrash)
        _ = history.record(settings: settings, uptime: .seconds(1), intentional: false)
        let repeatedCrash = history.markFirstCrash()
        #expect(!repeatedCrash)
        _ = history.record(settings: settings, uptime: .seconds(60), intentional: false)
        let crashAfterStableRun = history.markFirstCrash()
        #expect(crashAfterStableRun)
    }

    @Test("Every exit that nobody asked for restarts the runner unless the policy is manual",
          arguments: [RunnerRestartPolicy.always, .onNonZeroExit, .manual])
    func exitPolicy(policy: RunnerRestartPolicy) {
        var settings = RunnerRuntimePolicy()
        settings.restartPolicy = policy
        var history = RunnerRestartHistory()
        #expect(history.record(settings: settings, uptime: .seconds(5), intentional: false)
            == (policy == .manual ? .stop : .retry(after: .seconds(10))))
        #expect(history.record(settings: settings, uptime: .seconds(5), intentional: true) == .stop)
    }

    @Test("The Nth failed attempt quarantines and a stable run resets the failure count")
    func quarantineThreshold() {
        var settings = RunnerRuntimePolicy()
        settings.quarantineThreshold = 3
        settings.restartDelaySeconds = 4
        var history = RunnerRestartHistory()
        #expect(history.record(settings: settings, uptime: .seconds(1), intentional: false) == .retry(after: .seconds(4)))
        #expect(history.record(settings: settings, uptime: .zero, intentional: false) == .retry(after: .seconds(4)))
        #expect(history.record(settings: settings, uptime: .seconds(60), intentional: false) == .retry(after: .seconds(4)))
        #expect(history.record(settings: settings, uptime: .seconds(1), intentional: false) == .retry(after: .seconds(4)))
        #expect(history.record(settings: settings, uptime: .zero, intentional: false) == .quarantine)
    }

    @Test("The Always policy cannot loop indefinitely if the runner exits immediately")
    func repeatedSuccessfulEarlyExits() {
        var settings = RunnerRuntimePolicy()
        settings.quarantineThreshold = 2
        var history = RunnerRestartHistory()
        #expect(history.record(settings: settings, uptime: .zero, intentional: false) == .retry(after: .seconds(10)))
        #expect(history.record(settings: settings, uptime: .zero, intentional: false) == .quarantine)
    }
}
